//! Read-only, exact-host credential operations for macOS Password AutoFill.
//!
//! This module deliberately exposes no vault-opening or unlock operation. The app
//! endpoint must call it with an already-open database and an opaque entry ID.

use keepass::db::Database;
use serde::Serialize;
use url::Url;
use uuid::Uuid;

use crate::{is_in_recycle_bin, AnahtarError, Result};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AutoFillServiceKind {
    Domain,
    Url,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct AutoFillCandidate {
    pub identity_record_id: String,
    pub service_identifier: String,
    pub title: Option<String>,
    pub username: String,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct AutoFillCredential {
    pub username: String,
    pub password: String,
}

/// Canonicalize an AuthenticationServices domain/URL identifier to a host.
///
/// Matching intentionally ignores URL paths and schemes but never broadens a
/// host match to a parent domain. Ports, credentials, queries, and fragments
/// are rejected rather than guessed.
pub fn canonicalize_service_host(kind: AutoFillServiceKind, identifier: &str) -> Result<String> {
    let value = identifier.trim();
    if value.is_empty() || value.chars().any(char::is_whitespace) {
        return Err(invalid_service_identifier());
    }

    let parsed = match kind {
        AutoFillServiceKind::Domain => {
            if value.contains("//")
                || value.contains('/')
                || value.contains('?')
                || value.contains('#')
                || value.contains(':')
                || value.contains('@')
            {
                return Err(invalid_service_identifier());
            }
            Url::parse(&format!("https://{value}/")).map_err(|_| invalid_service_identifier())?
        }
        AutoFillServiceKind::Url => Url::parse(value).map_err(|_| invalid_service_identifier())?,
    };

    if !matches!(parsed.scheme(), "http" | "https")
        || !parsed.username().is_empty()
        || parsed.password().is_some()
        || parsed.port().is_some()
        || parsed.query().is_some()
        || parsed.fragment().is_some()
    {
        return Err(invalid_service_identifier());
    }

    let host = parsed
        .host_str()
        .map(str::trim)
        .filter(|host| !host.is_empty())
        .ok_or_else(invalid_service_identifier)?;

    Ok(host.trim_end_matches('.').to_ascii_lowercase())
}

/// Return only fillable entries whose stored URL has the exact requested host.
/// Passwords are intentionally absent from this response.
pub fn list_autofill_candidates(
    db: &Database,
    kind: AutoFillServiceKind,
    identifiers: &[String],
) -> Result<Vec<AutoFillCandidate>> {
    let hosts = identifiers
        .iter()
        .map(|identifier| canonicalize_service_host(kind, identifier))
        .collect::<Result<Vec<_>>>()?;

    if hosts.is_empty() {
        return Ok(Vec::new());
    }

    let mut candidates = db
        .iter_all_entries()
        .filter(|entry| !is_in_recycle_bin(db, entry))
        .filter_map(|entry| {
            let host = entry_url_host(Some(entry.get_url()?))?;
            if !hosts.iter().any(|requested| requested == &host) {
                return None;
            }
            let username = entry.get_username()?.to_owned();
            let password = entry.get_password()?;
            if username.is_empty() || password.is_empty() {
                return None;
            }
            Some(AutoFillCandidate {
                identity_record_id: entry.id().uuid().to_string(),
                service_identifier: host,
                title: entry.get_title().map(ToOwned::to_owned),
                username,
            })
        })
        .collect::<Vec<_>>();

    candidates.sort_by(|left, right| {
        left.service_identifier
            .cmp(&right.service_identifier)
            .then_with(|| left.username.cmp(&right.username))
            .then_with(|| left.identity_record_id.cmp(&right.identity_record_id))
    });
    Ok(candidates)
}

/// Return one credential only after the app has selected an opaque entry ID.
/// The selected entry is revalidated against the exact service host.
pub fn provide_autofill_credential(
    db: &Database,
    kind: AutoFillServiceKind,
    identifier: &str,
    identity_record_id: &str,
) -> Result<AutoFillCredential> {
    let requested_host = canonicalize_service_host(kind, identifier)?;
    let entry_id = Uuid::parse_str(identity_record_id)
        .map_err(|_| AnahtarError::EntryNotFound("autofill identity".to_string()))?;
    let entry = db
        .iter_all_entries()
        .find(|entry| entry.id().uuid() == entry_id && !is_in_recycle_bin(db, entry))
        .ok_or_else(|| AnahtarError::EntryNotFound("autofill identity".to_string()))?;

    let actual_host = entry_url_host(entry.get_url())
        .ok_or_else(|| AnahtarError::EntryNotFound("autofill identity".to_string()))?;
    if actual_host != requested_host {
        return Err(AnahtarError::EntryNotFound("autofill identity".to_string()));
    }

    let username = entry
        .get_username()
        .filter(|value| !value.is_empty())
        .map(ToOwned::to_owned)
        .ok_or_else(|| {
            AnahtarError::VerificationFailed("autofill credential unavailable".to_string())
        })?;
    let password = entry
        .get_password()
        .filter(|value| !value.is_empty())
        .map(ToOwned::to_owned)
        .ok_or_else(|| {
            AnahtarError::VerificationFailed("autofill credential unavailable".to_string())
        })?;

    Ok(AutoFillCredential { username, password })
}

fn entry_url_host(url: Option<&str>) -> Option<String> {
    let parsed = Url::parse(url?.trim()).ok()?;
    if !matches!(parsed.scheme(), "http" | "https")
        || !parsed.username().is_empty()
        || parsed.password().is_some()
        || parsed.port().is_some()
    {
        return None;
    }
    parsed
        .host_str()
        .map(str::trim)
        .filter(|host| !host.is_empty())
        .map(|host| host.trim_end_matches('.').to_ascii_lowercase())
}

fn invalid_service_identifier() -> AnahtarError {
    AnahtarError::VerificationFailed("invalid autofill service identifier".to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use keepass::Database;

    fn database_with_entries() -> (Database, String) {
        let mut db = Database::new();
        let mut root = db.root_mut();
        let mut first = root.add_entry();
        first.edit(|entry| {
            entry.set_unprotected("Title", "Primary");
            entry.set_protected("UserName", "alice@example.com");
            entry.set_protected("Password", "correct horse battery staple");
            entry.set_unprotected("URL", "https://Example.com/login");
        });
        let first_id = first.id().uuid().to_string();

        root.add_entry().edit(|entry| {
            entry.set_unprotected("Title", "Other host");
            entry.set_protected("UserName", "bob@example.net");
            entry.set_protected("Password", "not returned in list");
            entry.set_unprotected("URL", "https://other.example/");
        });
        (db, first_id)
    }

    #[test]
    fn canonicalizes_domain_and_url_to_exact_host() {
        assert_eq!(
            canonicalize_service_host(AutoFillServiceKind::Domain, "Example.COM.").unwrap(),
            "example.com"
        );
        assert_eq!(
            canonicalize_service_host(AutoFillServiceKind::Url, "https://Example.COM/login")
                .unwrap(),
            "example.com"
        );
        assert!(canonicalize_service_host(AutoFillServiceKind::Domain, "example.com:443").is_err());
        assert!(canonicalize_service_host(
            AutoFillServiceKind::Url,
            "https://user:pass@example.com"
        )
        .is_err());
    }

    #[test]
    fn lists_exact_host_candidates_without_passwords() {
        let (db, id) = database_with_entries();
        let candidates = list_autofill_candidates(
            &db,
            AutoFillServiceKind::Url,
            &[
                "https://example.com/login".to_string(),
                "https://example.com".to_string(),
            ],
        )
        .expect("candidate listing");
        assert_eq!(candidates.len(), 1);
        assert_eq!(candidates[0].identity_record_id, id);
        assert_eq!(candidates[0].username, "alice@example.com");
        let encoded = serde_json::to_string(&candidates).expect("candidate JSON");
        assert!(!encoded.contains("correct horse battery staple"));
        assert!(!encoded.contains("password"));
    }

    #[test]
    fn provides_only_selected_exact_host_credential() {
        let (db, id) = database_with_entries();
        let credential =
            provide_autofill_credential(&db, AutoFillServiceKind::Domain, "example.com", &id)
                .expect("selected credential");
        assert_eq!(credential.username, "alice@example.com");
        assert_eq!(credential.password, "correct horse battery staple");
        assert!(provide_autofill_credential(
            &db,
            AutoFillServiceKind::Domain,
            "other.example",
            &id,
        )
        .is_err());
    }

    #[test]
    fn recycle_bin_entries_are_not_autofill_candidates() {
        let (mut db, id) = database_with_entries();
        let bin = {
            let mut root = db.root_mut();
            let mut bin = root.add_group();
            bin.edit(|group| group.name = "Recycle Bin".to_string());
            bin.id()
        };
        db.meta.recyclebin_uuid = Some(bin.uuid());
        let entry = keepass::db::EntryId::from_uuid(uuid::Uuid::parse_str(&id).unwrap());
        db.entry_mut(entry).unwrap().move_to(bin).unwrap();

        let candidates = list_autofill_candidates(
            &db,
            AutoFillServiceKind::Domain,
            &["example.com".to_string()],
        )
        .unwrap();
        assert!(candidates.is_empty());
        assert!(
            provide_autofill_credential(&db, AutoFillServiceKind::Domain, "example.com", &id)
                .is_err()
        );
    }
}
