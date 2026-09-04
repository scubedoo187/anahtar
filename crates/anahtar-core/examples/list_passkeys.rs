use anahtar_core::{list_passkeys, open_database};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let path = std::env::args()
        .nth(1)
        .expect("usage: list_passkeys <kdbx> [password]");
    let password = std::env::args()
        .nth(2)
        .unwrap_or_else(|| "testpass".to_string());
    let database = open_database(path, &password)?;
    for passkey in list_passkeys(&database) {
        println!(
            "rp_id={} credential_id={} signature_counter={} supported={}",
            passkey.rp_id, passkey.credential_id, passkey.signature_counter, passkey.supported
        );
    }
    Ok(())
}
