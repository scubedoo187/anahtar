# Password-only new vault creation

## Scope

- Native macOS `New Vault…` action on the locked screen and File menu (`⌘N`).
- Save location first, then master-password and confirmation sheet.
- KDBX 4.1 with AES-256 and explicit Argon2id, retaining the `keepass` crate's default cost parameters.
- Initial `General/Web` group tree and no entries/passkeys.
- Reopen/count/version verification before publication.
- Atomic no-clobber publication in the destination directory and owner-only `0600` file mode on Unix.
- Return only safe entry/group/passkey summaries and automatically enter the normal unlocked session.

## Security boundaries

- Existing files are never overwritten, including a race after the Save Panel check.
- Password must contain 1–1024 UTF-8 bytes and must match confirmation in the native UI.
- Password fields are cleared on success or cancel and are never returned by Rust/FFI.
- The creation sheet cannot be interactively dismissed around its explicit cleanup path.
- Key-file creation, attaching an existing key file, password recovery, KDF customization, cloud sync, and templates are deferred.

## Verification

- Core tests cover KDBX 4.1 reopen, empty contents, initial groups, `0600`, invalid extension/password, and byte-for-byte no-overwrite behavior.
- App and FFI tests cover safe initial snapshot and password exclusion from JSON.
- Release UI smoke created and automatically unlocked a new vault with `General/Web` visible; its generated file was independently inspected as KDBX 4.1 with mode `0600`.
