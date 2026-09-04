use anahtar_core::{
    assert_passkey_save_as_with_credentials, create_passkey_entry_save_as, list_passkeys,
    open_database, PasskeyAssertionRequest, PasskeyCreateRequest, SaveAsOptions, VaultCredentials,
};
use keepass::{
    db::{fields, Database},
    DatabaseKey,
};
use std::{fs::File, path::Path};

const PASSWORD: &str = "testpass";
const GROUP: &str = "Passkey Corpus";

fn create_base(path: &Path, include_large_entry: bool) {
    let mut database = Database::new();
    database
        .root_mut()
        .edit(|root| root.name = "Root".to_string());
    let group_id = database
        .root_mut()
        .add_group()
        .edit(|group| group.name = GROUP.to_string())
        .id();
    if include_large_entry {
        database
            .group_mut(group_id)
            .unwrap()
            .add_entry()
            .edit(|entry| {
                entry.set_unprotected(fields::TITLE, "Large preserved entry");
                entry.set_unprotected(fields::NOTES, "n".repeat(128 * 1024));
                entry.set_unprotected("Corpus.Custom.Large", "v".repeat(64 * 1024));
            });
    }
    database
        .save(
            &mut File::create(path).unwrap(),
            DatabaseKey::new().with_password(PASSWORD),
        )
        .unwrap();
}

fn create_passkey(input: &Path, output: &Path, title: &str, credential_id: &str) {
    create_passkey_entry_save_as(
        input,
        PASSWORD,
        SaveAsOptions {
            output_path: output.to_path_buf(),
            force: false,
        },
        PasskeyCreateRequest {
            group_path: GROUP.to_string(),
            title: title.to_string(),
            rp_id: "passkey.test".to_string(),
            user_name: "fixture-user".to_string(),
            user_display_name: None,
            user_handle: Some("Zml4dHVyZS11c2Vy".to_string()),
            credential_id: Some(credential_id.to_string()),
            discoverable: false,
        },
    )
    .unwrap();
}

fn request(
    credential_id: Option<&str>,
    challenge: &str,
    client_challenge: &str,
) -> PasskeyAssertionRequest {
    PasskeyAssertionRequest {
        rp_id: "passkey.test".to_string(),
        origin: "https://passkey.test:8443".to_string(),
        challenge: challenge.to_string(),
        credential_id: credential_id.map(ToOwned::to_owned),
        client_data_json: Some(
            serde_json::json!({
                "type": "webauthn.get",
                "challenge": client_challenge,
                "origin": "https://passkey.test:8443",
                "crossOrigin": false
            })
            .to_string(),
        ),
    }
}

#[test]
fn counter_persists_and_failed_assertion_does_not_mutate_input() {
    let directory = tempfile::tempdir().unwrap();
    let base = directory.path().join("base.kdbx");
    let passkey_vault = directory.path().join("passkey.kdbx");
    let failed_output = directory.path().join("failed.kdbx");
    let asserted_output = directory.path().join("asserted.kdbx");
    let credential_id = "Y29ycHVzLWNyZWRlbnRpYWwtMQ";
    create_base(&base, true);
    create_passkey(&base, &passkey_vault, "Corpus passkey", credential_id);

    let before = open_database(&passkey_vault, PASSWORD).unwrap();
    assert_eq!(list_passkeys(&before)[0].signature_counter, 0);

    let failure = assert_passkey_save_as_with_credentials(
        &passkey_vault,
        &VaultCredentials::password_only(PASSWORD),
        SaveAsOptions {
            output_path: failed_output.clone(),
            force: false,
        },
        request(Some(credential_id), "expected", "different"),
    );
    assert!(failure.is_err());
    assert!(!failed_output.exists());
    let after_failure = open_database(&passkey_vault, PASSWORD).unwrap();
    assert_eq!(list_passkeys(&after_failure)[0].signature_counter, 0);

    let (assertion, _) = assert_passkey_save_as_with_credentials(
        &passkey_vault,
        &VaultCredentials::password_only(PASSWORD),
        SaveAsOptions {
            output_path: asserted_output.clone(),
            force: false,
        },
        request(Some(credential_id), "persisted", "persisted"),
    )
    .unwrap();
    assert_eq!(assertion.signature_counter, 1);

    let reopened = open_database(&asserted_output, PASSWORD).unwrap();
    assert_eq!(list_passkeys(&reopened)[0].signature_counter, 1);
    let large = reopened
        .iter_all_entries()
        .find(|entry| entry.get(fields::TITLE) == Some("Large preserved entry"))
        .unwrap();
    assert_eq!(large.get(fields::NOTES).unwrap().len(), 128 * 1024);
    assert_eq!(large.get("Corpus.Custom.Large").unwrap().len(), 64 * 1024);
}

#[test]
fn multiple_credentials_for_one_rp_require_an_explicit_credential_id() {
    let directory = tempfile::tempdir().unwrap();
    let base = directory.path().join("base.kdbx");
    let first = directory.path().join("first.kdbx");
    let second = directory.path().join("second.kdbx");
    let ambiguous_output = directory.path().join("ambiguous.kdbx");
    create_base(&base, false);
    create_passkey(&base, &first, "First", "Y29ycHVzLWNyZWRlbnRpYWwtMQ");
    create_passkey(&first, &second, "Second", "Y29ycHVzLWNyZWRlbnRpYWwtMg");

    let reopened = open_database(&second, PASSWORD).unwrap();
    let passkeys = list_passkeys(&reopened);
    assert_eq!(passkeys.len(), 2);
    assert!(passkeys
        .iter()
        .all(|passkey| passkey.signature_counter == 0));

    let result = assert_passkey_save_as_with_credentials(
        &second,
        &VaultCredentials::password_only(PASSWORD),
        SaveAsOptions {
            output_path: ambiguous_output.clone(),
            force: false,
        },
        request(None, "ambiguous", "ambiguous"),
    );
    assert!(result.is_err());
    assert!(!ambiguous_output.exists());
    let unchanged = open_database(&second, PASSWORD).unwrap();
    assert!(list_passkeys(&unchanged)
        .iter()
        .all(|passkey| passkey.signature_counter == 0));
}

#[test]
fn empty_and_malformed_vaults_reopen_with_fail_closed_metadata() {
    let directory = tempfile::tempdir().unwrap();
    let empty_path = directory.path().join("empty.kdbx");
    create_base(&empty_path, false);
    assert!(list_passkeys(&open_database(&empty_path, PASSWORD).unwrap()).is_empty());

    let malformed_path = directory.path().join("malformed.kdbx");
    let mut malformed = Database::open(
        &mut File::open(&empty_path).unwrap(),
        DatabaseKey::new().with_password(PASSWORD),
    )
    .unwrap();
    let group_id = malformed.root().group_ids().next().unwrap();
    malformed
        .group_mut(group_id)
        .unwrap()
        .add_entry()
        .edit(|entry| {
            entry.set_unprotected(fields::TITLE, "Malformed corpus passkey");
            entry.set_unprotected("Anahtar.Passkey.SchemaVersion", "1");
            entry.set_unprotected("Anahtar.Passkey.RpId", "passkey.test");
            entry.set_unprotected("Anahtar.Passkey.CredentialId", "not+base64url");
            entry.set_unprotected("Anahtar.Passkey.Algorithm", "-7");
            entry.set_unprotected("Anahtar.Passkey.SignatureCounter", "0");
        });
    malformed
        .save(
            &mut File::create(&malformed_path).unwrap(),
            DatabaseKey::new().with_password(PASSWORD),
        )
        .unwrap();

    let reopened = open_database(&malformed_path, PASSWORD).unwrap();
    let metadata = list_passkeys(&reopened);
    assert_eq!(metadata.len(), 1);
    assert!(!metadata[0].supported);
    assert!(metadata[0].validation_error.is_some());
}
