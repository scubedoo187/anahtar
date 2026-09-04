use anahtar_core::{create_password_vault, database_version, open_database, KdbxVersion};
use keepass::config::KdfConfig;

#[test]
fn creates_verified_password_only_kdbx41_with_initial_groups() {
    let directory = tempfile::tempdir().unwrap();
    let output = directory.path().join("Passwords.kdbx");
    let summary = create_password_vault(&output, "correct horse battery staple").unwrap();

    assert!(summary.entries.is_empty());
    assert!(summary.passkeys.is_empty());
    let paths = summary
        .groups
        .iter()
        .map(|group| group.path.as_str())
        .collect::<Vec<_>>();
    assert!(paths.iter().any(|path| path.ends_with("General")));
    assert!(paths.iter().any(|path| path.ends_with("General/Web")));

    let reopened = open_database(&output, "correct horse battery staple").unwrap();
    assert_eq!(
        database_version(&reopened),
        KdbxVersion::Kdbx { major: 4, minor: 1 }
    );
    assert!(matches!(
        reopened.config.kdf_config,
        KdfConfig::Argon2id { .. }
    ));
    assert_eq!(reopened.iter_all_entries().count(), 0);

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            std::fs::metadata(&output).unwrap().permissions().mode() & 0o077,
            0
        );
    }
}

#[test]
fn refuses_overwrite_invalid_extension_and_empty_password() {
    let directory = tempfile::tempdir().unwrap();
    let existing = directory.path().join("existing.kdbx");
    std::fs::write(&existing, b"do-not-overwrite").unwrap();
    assert!(create_password_vault(&existing, "password").is_err());
    assert_eq!(std::fs::read(&existing).unwrap(), b"do-not-overwrite");

    let invalid_extension = directory.path().join("vault.txt");
    assert!(create_password_vault(&invalid_extension, "password").is_err());
    assert!(!invalid_extension.exists());

    let empty_password = directory.path().join("empty-password.kdbx");
    assert!(create_password_vault(&empty_password, "").is_err());
    assert!(!empty_password.exists());
}
