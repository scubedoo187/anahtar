use anahtar_core::{create_passkey_entry_save_as, PasskeyCreateRequest, SaveAsOptions};
use keepass::{db::Database, DatabaseKey};
use serde::Serialize;
use std::{env, fs::File, path::PathBuf};

const PASSWORD: &str = "testpass";
const RP_ID: &str = "passkey.test";
const ORIGIN: &str = "https://passkey.test:8443";
const CREDENTIAL_ID: &str = "YW5haHRhci13ZWJhdXRobi1maXh0dXJl";
const USER_HANDLE: &str = "YW5haHRhci1maXh0dXJlLXVzZXI";
const PUBLIC_KEY_FIELD: &str = "Anahtar.Passkey.PublicKey";

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct FixtureMetadata {
    rp_id: &'static str,
    origin: &'static str,
    credential_id: &'static str,
    public_key: String,
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let output = env::args()
        .nth(1)
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("/tmp/anahtar-webauthn-fixture.kdbx"));
    let metadata = env::args()
        .nth(2)
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("/tmp/anahtar-webauthn-fixture.json"));
    let base = output.with_extension("base.kdbx");

    if let Some(parent) = output.parent() {
        std::fs::create_dir_all(parent)?;
    }
    if let Some(parent) = metadata.parent() {
        std::fs::create_dir_all(parent)?;
    }
    for path in [&base, &output, &metadata] {
        if path.exists() {
            std::fs::remove_file(path)?;
        }
    }

    let mut db = Database::new();
    db.root_mut().edit(|root| root.name = "Root".to_string());
    db.root_mut()
        .add_group()
        .edit(|group| group.name = "WebAuthn Fixture".to_string());
    db.save(
        &mut File::create(&base)?,
        DatabaseKey::new().with_password(PASSWORD),
    )?;

    create_passkey_entry_save_as(
        &base,
        PASSWORD,
        SaveAsOptions {
            output_path: output.clone(),
            force: false,
        },
        PasskeyCreateRequest {
            group_path: "WebAuthn Fixture".to_string(),
            title: "Anahtar WebAuthn Fixture".to_string(),
            rp_id: RP_ID.to_string(),
            user_name: "fixture-user".to_string(),
            user_display_name: Some("Anahtar Fixture User".to_string()),
            user_handle: Some(USER_HANDLE.to_string()),
            credential_id: Some(CREDENTIAL_ID.to_string()),
            discoverable: false,
        },
    )?;
    std::fs::remove_file(&base)?;

    let loaded = Database::open(
        &mut File::open(&output)?,
        DatabaseKey::new().with_password(PASSWORD),
    )?;
    let public_key = loaded
        .iter_all_entries()
        .find_map(|entry| entry.get(PUBLIC_KEY_FIELD).map(ToOwned::to_owned))
        .ok_or("generated passkey public key is missing")?;
    let fixture = FixtureMetadata {
        rp_id: RP_ID,
        origin: ORIGIN,
        credential_id: CREDENTIAL_ID,
        public_key,
    };
    std::fs::write(&metadata, serde_json::to_vec_pretty(&fixture)?)?;

    println!("Generated {}", output.display());
    println!("Generated public fixture metadata {}", metadata.display());
    println!("Test password: {PASSWORD}");
    Ok(())
}
