//! GUI/CLI reusable application facade for Anahtar.
//!
//! This crate intentionally remains stateless: callers provide vault paths and
//! credentials per operation so master passwords are not stored in long-lived
//! service state.

use anahtar_core::{
    add_entry_save_as_with_credentials, add_group_save_as_with_credentials,
    assert_passkey_save_as_with_credentials, audit_database,
    create_passkey_entry_save_as_with_credentials, create_password_vault,
    delete_entry_save_as_with_credentials, delete_group_save_as_with_credentials,
    edit_entry_save_as_with_credentials, inspect_header, list_entries, list_entry_details,
    list_groups, list_passkeys, move_entry_save_as_with_credentials,
    open_database_with_credentials, rename_group_save_as_with_credentials,
    safe_in_place_write_with_credentials, safe_in_place_write_without_backup_with_credentials,
    search_entries, show_entry_by_selector, totp_code_by_selector, AddEntryRequest, AuditReport,
    CreatedVaultSummary, EditEntryRequest, EntryDetail, EntrySelector, EntrySummary, GroupSummary,
    InPlaceOptions, PasskeyAssertionRequest, PasskeyAssertionResponse, PasskeyCreateRequest,
    PasskeyMetadata, Result, SaveAsOptions, TotpCode, VaultCredentials, VaultInfo, WriteReport,
};
use anahtar_core::{
    empty_recycle_bin_save_as_with_credentials, recycle_bin_group_id,
    trash_entry_save_as_with_credentials,
};
use serde::Serialize;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Serialize)]
pub struct VaultSnapshot {
    pub entries: Vec<EntrySummary>,
    /// Non-secret details so the GUI can show a selected entry without reopening the vault.
    pub details: Vec<EntryDetail>,
    pub groups: Vec<GroupSummary>,
    pub passkeys: Vec<PasskeyMetadata>,
    /// KDBX recycle bin group id; GUIs hide its entries from normal lists.
    pub recycle_bin_group_id: Option<String>,
}

#[derive(Debug, Clone)]
pub enum WriteMode {
    SaveAs { output_path: PathBuf, force: bool },
    InPlace { backup_dir: Option<PathBuf> },
    InPlaceNoBackup,
    DryRun,
}

#[derive(Debug, Clone, Copy, Default)]
pub struct AnahtarService;

impl AnahtarService {
    pub fn inspect(path: impl AsRef<Path>) -> Result<VaultInfo> {
        inspect_header(path)
    }

    pub fn create_vault(path: impl AsRef<Path>, password: &str) -> Result<VaultSnapshot> {
        let created: CreatedVaultSummary = create_password_vault(path, password)?;
        Ok(VaultSnapshot {
            entries: created.entries,
            details: created.details,
            groups: created.groups,
            passkeys: created.passkeys,
            recycle_bin_group_id: None,
        })
    }

    pub fn list(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
    ) -> Result<Vec<EntrySummary>> {
        let db = open_database_with_credentials(path, credentials)?;
        Ok(list_entries(&db))
    }

    pub fn unlock_snapshot(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
    ) -> Result<VaultSnapshot> {
        let db = open_database_with_credentials(path, credentials)?;
        Ok(VaultSnapshot {
            entries: list_entries(&db),
            details: list_entry_details(&db),
            groups: list_groups(&db),
            passkeys: list_passkeys(&db),
            recycle_bin_group_id: recycle_bin_group_id(&db),
        })
    }

    pub fn search(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
        query: &str,
    ) -> Result<Vec<EntrySummary>> {
        let db = open_database_with_credentials(path, credentials)?;
        Ok(search_entries(&db, query))
    }

    pub fn show(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
        selector: &EntrySelector,
        reveal_password: bool,
    ) -> Result<EntryDetail> {
        let db = open_database_with_credentials(path, credentials)?;
        show_entry_by_selector(&db, selector, reveal_password)
    }

    pub fn groups(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
    ) -> Result<Vec<GroupSummary>> {
        let db = open_database_with_credentials(path, credentials)?;
        Ok(list_groups(&db))
    }

    pub fn audit(path: impl AsRef<Path>, credentials: &VaultCredentials) -> Result<AuditReport> {
        let db = open_database_with_credentials(path, credentials)?;
        Ok(audit_database(&db))
    }

    pub fn list_passkeys(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
    ) -> Result<Vec<PasskeyMetadata>> {
        let db = open_database_with_credentials(path, credentials)?;
        Ok(list_passkeys(&db))
    }

    pub fn create_passkey(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
        request: PasskeyCreateRequest,
        mode: WriteMode,
    ) -> Result<Option<WriteReport>> {
        let input_path = path.as_ref();
        match mode {
            WriteMode::DryRun => Ok(None),
            WriteMode::SaveAs { output_path, force } => {
                create_passkey_entry_save_as_with_credentials(
                    input_path,
                    credentials,
                    SaveAsOptions { output_path, force },
                    request,
                )
                .map(Some)
            }
            mode @ (WriteMode::InPlace { .. } | WriteMode::InPlaceNoBackup) => {
                write_in_place(credentials, input_path, mode, |input, output| {
                    create_passkey_entry_save_as_with_credentials(
                        input,
                        credentials,
                        SaveAsOptions {
                            output_path: output.to_path_buf(),
                            force: false,
                        },
                        request,
                    )
                })
                .map(Some)
            }
        }
    }

    pub fn assert_passkey_persisted(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
        request: PasskeyAssertionRequest,
        mode: WriteMode,
    ) -> Result<Option<PasskeyAssertionResponse>> {
        let input_path = path.as_ref();
        match mode {
            WriteMode::DryRun => Ok(None),
            WriteMode::SaveAs { output_path, force } => assert_passkey_save_as_with_credentials(
                input_path,
                credentials,
                SaveAsOptions { output_path, force },
                request,
            )
            .map(|(response, _report)| Some(response)),
            mode @ (WriteMode::InPlace { .. } | WriteMode::InPlaceNoBackup) => {
                let mut response_out = None;
                write_in_place(credentials, input_path, mode, |input, output| {
                    let (response, report) = assert_passkey_save_as_with_credentials(
                        input,
                        credentials,
                        SaveAsOptions {
                            output_path: output.to_path_buf(),
                            force: false,
                        },
                        request,
                    )?;
                    response_out = Some(response);
                    Ok(report)
                })?;
                Ok(response_out)
            }
        }
    }

    pub fn totp(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
        selector: &EntrySelector,
    ) -> Result<TotpCode> {
        let db = open_database_with_credentials(path, credentials)?;
        totp_code_by_selector(&db, selector)
    }

    pub fn add_entry(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
        request: AddEntryRequest,
        mode: WriteMode,
    ) -> Result<Option<WriteReport>> {
        let input_path = path.as_ref();
        match mode {
            WriteMode::DryRun => Ok(None),
            WriteMode::SaveAs { output_path, force } => add_entry_save_as_with_credentials(
                input_path,
                credentials,
                SaveAsOptions { output_path, force },
                request,
            )
            .map(Some),
            mode @ (WriteMode::InPlace { .. } | WriteMode::InPlaceNoBackup) => {
                write_in_place(credentials, input_path, mode, |input, output| {
                    add_entry_save_as_with_credentials(
                        input,
                        credentials,
                        SaveAsOptions {
                            output_path: output.to_path_buf(),
                            force: false,
                        },
                        request,
                    )
                })
                .map(Some)
            }
        }
    }

    pub fn edit_entry(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
        selector_id: &str,
        request: EditEntryRequest,
        mode: WriteMode,
    ) -> Result<Option<WriteReport>> {
        let input_path = path.as_ref();
        match mode {
            WriteMode::DryRun => Ok(None),
            WriteMode::SaveAs { output_path, force } => edit_entry_save_as_with_credentials(
                input_path,
                selector_id,
                credentials,
                SaveAsOptions { output_path, force },
                request,
            )
            .map(Some),
            mode @ (WriteMode::InPlace { .. } | WriteMode::InPlaceNoBackup) => {
                write_in_place(credentials, input_path, mode, |input, output| {
                    edit_entry_save_as_with_credentials(
                        input,
                        selector_id,
                        credentials,
                        SaveAsOptions {
                            output_path: output.to_path_buf(),
                            force: false,
                        },
                        request,
                    )
                })
                .map(Some)
            }
        }
    }

    pub fn delete_entry(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
        entry_id: &str,
        mode: WriteMode,
    ) -> Result<Option<WriteReport>> {
        let input_path = path.as_ref();
        match mode {
            WriteMode::DryRun => Ok(None),
            WriteMode::SaveAs { output_path, force } => delete_entry_save_as_with_credentials(
                input_path,
                entry_id,
                credentials,
                SaveAsOptions { output_path, force },
            )
            .map(Some),
            mode @ (WriteMode::InPlace { .. } | WriteMode::InPlaceNoBackup) => {
                write_in_place(credentials, input_path, mode, |input, output| {
                    delete_entry_save_as_with_credentials(
                        input,
                        entry_id,
                        credentials,
                        SaveAsOptions {
                            output_path: output.to_path_buf(),
                            force: false,
                        },
                    )
                })
                .map(Some)
            }
        }
    }

    pub fn add_group(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
        group_path: &str,
        mode: WriteMode,
    ) -> Result<Option<WriteReport>> {
        let input_path = path.as_ref();
        match mode {
            WriteMode::DryRun => Ok(None),
            WriteMode::SaveAs { output_path, force } => add_group_save_as_with_credentials(
                input_path,
                credentials,
                SaveAsOptions { output_path, force },
                group_path,
            )
            .map(Some),
            mode @ (WriteMode::InPlace { .. } | WriteMode::InPlaceNoBackup) => {
                write_in_place(credentials, input_path, mode, |input, output| {
                    add_group_save_as_with_credentials(
                        input,
                        credentials,
                        SaveAsOptions {
                            output_path: output.to_path_buf(),
                            force: false,
                        },
                        group_path,
                    )
                })
                .map(Some)
            }
        }
    }

    pub fn rename_group(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
        group_path: &str,
        new_name: &str,
        mode: WriteMode,
    ) -> Result<Option<WriteReport>> {
        let input_path = path.as_ref();
        match mode {
            WriteMode::DryRun => Ok(None),
            WriteMode::SaveAs { output_path, force } => rename_group_save_as_with_credentials(
                input_path,
                credentials,
                SaveAsOptions { output_path, force },
                group_path,
                new_name,
            )
            .map(Some),
            mode @ (WriteMode::InPlace { .. } | WriteMode::InPlaceNoBackup) => {
                write_in_place(credentials, input_path, mode, |input, output| {
                    rename_group_save_as_with_credentials(
                        input,
                        credentials,
                        SaveAsOptions {
                            output_path: output.to_path_buf(),
                            force: false,
                        },
                        group_path,
                        new_name,
                    )
                })
                .map(Some)
            }
        }
    }

    pub fn delete_group(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
        group_path: &str,
        mode: WriteMode,
    ) -> Result<Option<WriteReport>> {
        let input_path = path.as_ref();
        match mode {
            WriteMode::DryRun => Ok(None),
            WriteMode::SaveAs { output_path, force } => delete_group_save_as_with_credentials(
                input_path,
                credentials,
                SaveAsOptions { output_path, force },
                group_path,
            )
            .map(Some),
            mode @ (WriteMode::InPlace { .. } | WriteMode::InPlaceNoBackup) => {
                write_in_place(credentials, input_path, mode, |input, output| {
                    delete_group_save_as_with_credentials(
                        input,
                        credentials,
                        SaveAsOptions {
                            output_path: output.to_path_buf(),
                            force: false,
                        },
                        group_path,
                    )
                })
                .map(Some)
            }
        }
    }

    pub fn trash_entry(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
        entry_id: &str,
        mode: WriteMode,
    ) -> Result<Option<WriteReport>> {
        let input_path = path.as_ref();
        match mode {
            WriteMode::DryRun => Ok(None),
            WriteMode::SaveAs { output_path, force } => trash_entry_save_as_with_credentials(
                input_path,
                credentials,
                SaveAsOptions { output_path, force },
                entry_id,
            )
            .map(Some),
            mode @ (WriteMode::InPlace { .. } | WriteMode::InPlaceNoBackup) => {
                write_in_place(credentials, input_path, mode, |input, output| {
                    trash_entry_save_as_with_credentials(
                        input,
                        credentials,
                        SaveAsOptions {
                            output_path: output.to_path_buf(),
                            force: false,
                        },
                        entry_id,
                    )
                })
                .map(Some)
            }
        }
    }

    pub fn empty_recycle_bin(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
        mode: WriteMode,
    ) -> Result<Option<WriteReport>> {
        let input_path = path.as_ref();
        match mode {
            WriteMode::DryRun => Ok(None),
            WriteMode::SaveAs { output_path, force } => empty_recycle_bin_save_as_with_credentials(
                input_path,
                credentials,
                SaveAsOptions { output_path, force },
            )
            .map(Some),
            mode @ (WriteMode::InPlace { .. } | WriteMode::InPlaceNoBackup) => {
                write_in_place(credentials, input_path, mode, |input, output| {
                    empty_recycle_bin_save_as_with_credentials(
                        input,
                        credentials,
                        SaveAsOptions {
                            output_path: output.to_path_buf(),
                            force: false,
                        },
                    )
                })
                .map(Some)
            }
        }
    }

    pub fn move_entry(
        path: impl AsRef<Path>,
        credentials: &VaultCredentials,
        selector: &EntrySelector,
        group_path: &str,
        mode: WriteMode,
    ) -> Result<Option<WriteReport>> {
        let input_path = path.as_ref();
        match mode {
            WriteMode::DryRun => Ok(None),
            WriteMode::SaveAs { output_path, force } => move_entry_save_as_with_credentials(
                input_path,
                credentials,
                SaveAsOptions { output_path, force },
                selector,
                group_path,
            )
            .map(Some),
            mode @ (WriteMode::InPlace { .. } | WriteMode::InPlaceNoBackup) => {
                write_in_place(credentials, input_path, mode, |input, output| {
                    move_entry_save_as_with_credentials(
                        input,
                        credentials,
                        SaveAsOptions {
                            output_path: output.to_path_buf(),
                            force: false,
                        },
                        selector,
                        group_path,
                    )
                })
                .map(Some)
            }
        }
    }
}

/// Rolling backup count for GUI writes. The CLI writes through core directly and keeps every backup.
pub const KEPT_BACKUPS: usize = 10;

/// Deletes all but the newest `keep` backups of `target` in the directory that holds `latest_backup`.
/// Only files named like core's `backup_path_for` output (`<stem>.<secs>[.<n>].kdbx`) are touched.
pub fn prune_backups(target: &Path, latest_backup: &Path, keep: usize) -> std::io::Result<usize> {
    let Some(dir) = latest_backup.parent() else {
        return Ok(0);
    };
    let Some(stem) = target.file_stem().and_then(|stem| stem.to_str()) else {
        return Ok(0);
    };
    let mut backups = Vec::new();
    for item in std::fs::read_dir(dir)? {
        let item = item?;
        let name = item.file_name();
        let Some(name) = name.to_str() else { continue };
        if !is_backup_name(name, stem) || !item.file_type()?.is_file() {
            continue;
        }
        let modified = item.metadata()?.modified()?;
        backups.push((modified, name.to_string(), item.path()));
    }
    // Newest first; the name tiebreak keeps same-second suffixes in creation order.
    backups.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| b.1.cmp(&a.1)));
    let mut removed = 0;
    for (_, _, path) in backups.into_iter().skip(keep) {
        if path != latest_backup {
            std::fs::remove_file(path)?;
            removed += 1;
        }
    }
    Ok(removed)
}

fn is_backup_name(name: &str, stem: &str) -> bool {
    let Some(rest) = name
        .strip_prefix(stem)
        .and_then(|rest| rest.strip_prefix('.'))
        .and_then(|rest| rest.strip_suffix(".kdbx"))
    else {
        return false;
    };
    let parts: Vec<&str> = rest.split('.').collect();
    (1..=2).contains(&parts.len())
        && parts
            .iter()
            .all(|part| !part.is_empty() && part.bytes().all(|byte| byte.is_ascii_digit()))
}

fn write_in_place<F>(
    credentials: &VaultCredentials,
    input_path: &Path,
    mode: WriteMode,
    save_as: F,
) -> Result<WriteReport>
where
    F: FnOnce(&Path, &Path) -> Result<WriteReport>,
{
    match mode {
        WriteMode::InPlace { backup_dir } => {
            let report = safe_in_place_write_with_credentials(
                credentials,
                InPlaceOptions {
                    target_path: input_path.to_path_buf(),
                    backup_dir,
                },
                save_as,
            )?;
            if let Some(backup) = report.backup_path.as_deref() {
                // Pruning is housekeeping; a failure must not turn a verified write into an error.
                let _ = prune_backups(input_path, backup, KEPT_BACKUPS);
            }
            Ok(report)
        }
        WriteMode::InPlaceNoBackup => safe_in_place_write_without_backup_with_credentials(
            credentials,
            InPlaceOptions {
                target_path: input_path.to_path_buf(),
                backup_dir: None,
            },
            save_as,
        ),
        WriteMode::SaveAs { .. } | WriteMode::DryRun => {
            unreachable!("write_in_place only accepts in-place modes")
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn generated_vault() -> PathBuf {
        PathBuf::from("../../test-vaults/generated/phase3-base.kdbx")
    }

    #[test]
    fn service_creates_new_vault_snapshot() {
        let directory = tempfile::tempdir().unwrap();
        let output = directory.path().join("new-vault.kdbx");
        let snapshot = AnahtarService::create_vault(&output, "new-vault-password").unwrap();
        assert!(snapshot.entries.is_empty());
        assert!(snapshot.passkeys.is_empty());
        assert!(snapshot
            .groups
            .iter()
            .any(|group| group.path.ends_with("General/Web")));
        assert!(output.exists());
    }

    #[test]
    fn service_lists_generated_vault_entries() {
        let vault = generated_vault();
        if !vault.exists() {
            return;
        }
        let credentials = VaultCredentials::password_only("testpass");
        let entries = AnahtarService::list(vault, &credentials).unwrap();
        assert!(!entries.is_empty());
    }

    #[test]
    fn service_unlock_snapshot_returns_all_safe_collections_from_one_open() {
        let vault = generated_vault();
        if !vault.exists() {
            return;
        }
        let credentials = VaultCredentials::password_only("testpass");
        let snapshot = AnahtarService::unlock_snapshot(&vault, &credentials).unwrap();
        assert!(!snapshot.entries.is_empty());
        assert!(!snapshot.groups.is_empty());
        assert!(snapshot.passkeys.is_empty());
        assert!(AnahtarService::unlock_snapshot(
            &vault,
            &VaultCredentials::password_only("wrong-password")
        )
        .is_err());
    }

    #[test]
    fn service_passkey_create_list_assert_flow() {
        let vault = generated_vault();
        if !vault.exists() {
            return;
        }

        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("source.kdbx");
        let output = dir.path().join("passkeys.kdbx");
        std::fs::copy(&vault, &source).unwrap();
        let credentials = VaultCredentials::password_only("testpass");

        let service_credential_id = "c2VydmljZS1jcmVkZW50aWFs".to_string();
        let _report = AnahtarService::create_passkey(
            &source,
            &credentials,
            PasskeyCreateRequest {
                group_path: "General/Web".to_string(),
                title: "Service Passkey".to_string(),
                rp_id: "github.com".to_string(),
                user_name: "app-user".to_string(),
                user_display_name: Some("App User".to_string()),
                user_handle: None,
                credential_id: Some(service_credential_id.clone()),
                discoverable: true,
            },
            WriteMode::SaveAs {
                output_path: output.clone(),
                force: false,
            },
        )
        .unwrap()
        .unwrap();

        let passkeys = AnahtarService::list_passkeys(&output, &credentials).unwrap();
        let created = passkeys
            .into_iter()
            .find(|passkey| passkey.title.as_deref() == Some("Service Passkey"))
            .expect("created passkey should appear in listing");
        assert!(created.supported);
        assert_eq!(created.rp_id, "github.com");

        let assertion = AnahtarService::assert_passkey_persisted(
            &output,
            &credentials,
            PasskeyAssertionRequest {
                rp_id: "github.com".to_string(),
                origin: "https://github.com".to_string(),
                challenge: "local-challenge".to_string(),
                credential_id: Some(created.credential_id.clone()),
                client_data_json: None,
            },
            WriteMode::InPlaceNoBackup,
        )
        .unwrap()
        .unwrap();
        assert!(!assertion.signature.is_empty());
        assert!(!assertion.authenticator_data.is_empty());
        assert!(assertion.signature_counter >= 1);

        let passkeys_after = AnahtarService::list_passkeys(&output, &credentials).unwrap();
        let updated = passkeys_after
            .into_iter()
            .find(|passkey| passkey.credential_id == created.credential_id)
            .unwrap();
        assert_eq!(updated.signature_counter, assertion.signature_counter);
    }

    #[test]
    fn service_save_as_add_entry_flow() {
        let vault = generated_vault();
        if !vault.exists() {
            return;
        }
        let dir = tempfile::tempdir().unwrap();
        let output = dir.path().join("app-add.kdbx");
        let credentials = VaultCredentials::password_only("testpass");
        let report = AnahtarService::add_entry(
            &vault,
            &credentials,
            AddEntryRequest {
                group_path: "General/Web".to_string(),
                title: "App Service Example".to_string(),
                username: Some("app@example.com".to_string()),
                password: Some("app-service-password".to_string()),
                url: Some("https://example.com".to_string()),
                notes: None,
                password_generator_options: None,
            },
            WriteMode::SaveAs {
                output_path: output.clone(),
                force: false,
            },
        )
        .unwrap()
        .unwrap();
        assert_eq!(report.output_path, output);
        assert!(report.changed_entry_id.is_some());
    }
    #[test]
    fn service_in_place_no_backup_add_entry_flow() {
        let vault = generated_vault();
        if !vault.exists() {
            return;
        }
        let dir = tempfile::tempdir().unwrap();
        let target = dir.path().join("app-no-backup.kdbx");
        std::fs::copy(vault, &target).unwrap();
        let credentials = VaultCredentials::password_only("testpass");
        let report = AnahtarService::add_entry(
            &target,
            &credentials,
            AddEntryRequest {
                group_path: "General/Web".to_string(),
                title: "No Backup Example".to_string(),
                username: Some("nobackup@example.com".to_string()),
                password: Some("no-backup-password".to_string()),
                url: None,
                notes: None,
                password_generator_options: None,
            },
            WriteMode::InPlaceNoBackup,
        )
        .unwrap()
        .unwrap();
        assert_eq!(report.output_path, target);
        assert_eq!(
            report.final_target_path.as_deref(),
            Some(report.output_path.as_path())
        );
        assert!(report.backup_path.is_none());
        assert!(!dir.path().join("anahtar-backups").exists());
    }

    #[test]
    fn prune_backups_keeps_newest_and_ignores_other_vaults() {
        let dir = tempfile::tempdir().unwrap();
        let target = dir.path().join("work.kdbx");
        let backups = dir.path().join("anahtar-backups");
        std::fs::create_dir(&backups).unwrap();
        let names: Vec<String> = (0..12).map(|i| format!("work.{}.kdbx", 1000 + i)).collect();
        for (i, name) in names.iter().enumerate() {
            let path = backups.join(name);
            std::fs::write(&path, b"x").unwrap();
            let time =
                std::time::SystemTime::UNIX_EPOCH + std::time::Duration::from_secs(1000 + i as u64);
            std::fs::File::options()
                .write(true)
                .open(&path)
                .unwrap()
                .set_modified(time)
                .unwrap();
        }
        for other in ["work.personal.1.kdbx", "work.1.2.3.kdbx", "notes.txt"] {
            std::fs::write(backups.join(other), b"x").unwrap();
        }

        let latest = backups.join(names.last().unwrap());
        assert_eq!(prune_backups(&target, &latest, 10).unwrap(), 2);
        assert!(!backups.join(&names[0]).exists());
        assert!(!backups.join(&names[1]).exists());
        assert!(backups.join(&names[2]).exists());
        assert!(latest.exists());
        for other in ["work.personal.1.kdbx", "work.1.2.3.kdbx", "notes.txt"] {
            assert!(backups.join(other).exists());
        }
    }
}
