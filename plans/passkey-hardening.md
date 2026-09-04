# Passkey Hardening Plan

## Context

The first passkey implementation now has Rust core/app/FFI/macOS wiring for KDBX-backed passkey metadata, creation, and local ES256 assertion signing. A code-review pass found several issues that should be fixed before treating passkeys as merge-ready or browser-integration-ready: protected private key exposure through entry detail reveal, incorrect WebAuthn authenticator data layout, weak origin parsing, unsafe ad-hoc clientData JSON construction, non-persistent signature counters, and misleading browser/native-messaging planning language.

The goal of this follow-up is to harden the existing implementation without changing the Rust-first architecture or duplicating KDBX/signing logic in Swift.

## Approach

Fix the merge blockers first in `anahtar-core`, then update app/FFI/macOS surfaces only where the API contract changes. Keep ES256-only scope. Preserve the rule that `Anahtar.Passkey.PrivateKey` is protected KDBX material and is never returned through list/detail metadata, FFI DTOs, Swift models, logs, toasts, or docs examples.

The recommended sequence is:

1. Close secret-exposure and WebAuthn format bugs.
2. Strengthen request validation and test coverage.
3. Add a write-capable assertion path that persists the signature counter using existing safe-write helpers.
4. Adjust app/FFI/macOS callers for the persisted-counter path.
5. Correct docs/plans to distinguish implemented functionality from planned browser/Safari work.

## Files to modify

- `crates/anahtar-core/src/internal.rs` — private-key redaction, authenticatorData format, origin parsing, clientData JSON generation, counter persistence, tests.
- `crates/anahtar-core/Cargo.toml` and root `Cargo.toml` — add URL parsing dependency if needed.
- `crates/anahtar-app/src/lib.rs` — expose write-capable passkey assertion service method.
- `crates/anahtar-ffi/src/lib.rs` — extend assertion request/write-mode handling if counter persistence requires writes.
- `apps/anahtar-macos/Sources/AnahtarMac/BackendBridge.swift` — mirror any FFI request changes.
- `apps/anahtar-macos/Sources/AnahtarMac/AppModel.swift` — call persisted assertion path and refresh passkeys after write.
- `apps/anahtar-macos/Sources/AnahtarMac/RootView.swift` — make approval values read-only for real signing; keep editable fields only if explicitly labeled as local/debug test input.
- `docs/phase-plans/phase-passkeys.md` — align public-key encoding and current status.
- `docs/phase-plans/phase-passkeys-browser-extension.md` — remove master-password-in-native-message design and document app/session-mediated approval.
- `plans/passkey-support.md` — clarify planned vs implemented browser/Safari items.

## Reuse

- `crates/anahtar-core/src/internal.rs`
  - `save_as_kdbx41_verified`
  - `safe_in_place_write_with_credentials`
  - `safe_in_place_write_without_backup_with_credentials`
  - `find_entry`, `group_id_by_path`, existing entry mutation/write-report patterns
  - passkey helpers already added: `list_passkeys`, `passkey_field`, `passkey_private_key_bytes`, `find_passkey_entry_for_assertion`
- `crates/anahtar-app/src/lib.rs`
  - existing `WriteMode` and `write_in_place` policy
- `crates/anahtar-ffi/src/lib.rs`
  - existing JSON C ABI request/response pattern and `write_mode` helper
- macOS app
  - existing bridge DTO/call pattern in `BackendBridge.swift`
  - existing toast/status and approval sheet pattern in `AppModel.swift`/`RootView.swift`

## Steps

- [x] Redact `Anahtar.Passkey.PrivateKey` from `EntryDetail.custom_fields` regardless of `reveal_password`.
- [x] Add tests proving passkey private key is absent/redacted in normal detail, revealed detail, FFI detail, and macOS-facing DTOs where applicable.
- [x] Fix WebAuthn authenticatorData to `rpIdHash(32) || flags(1) || signCount(4)` and assert decoded length is 37 bytes in tests.
- [x] Generate default `client_data_json` with `serde_json::json!`/serialization rather than string interpolation; add escaping tests.
- [x] Replace string-split origin validation with parsed URL validation: require `https`, compare normalized host to stored RP ID, reject scheme-less origins and unrelated hosts, document any localhost/dev exception separately.
- [x] Strengthen passkey metadata validation for base64url fields, private key length, public key parseability, and signature counter parse failures.
- [x] Implement a write-capable assertion operation that increments and persists `Anahtar.Passkey.SignatureCounter` using safe save-as/in-place write helpers.
- [x] Update `AnahtarService`, FFI request structs, and Swift bridge/model to use the persisted assertion path for UI signing.
- [x] Keep or rename the current in-memory `assert_passkey(db, request)` as a pure signing helper for tests only, if useful.
- [x] Make passkey approval sheet request values read-only for real signing; if local manual signing remains, label it as a test/debug flow.
- [x] Fix Swift build/link documentation or scripts so macOS builds always link against an up-to-date `anahtar-ffi` static library for the correct architecture.
- [x] Correct docs: public key encoding, browser/native messaging without master password transfer, and “planned” vs “implemented” status language.

## Verification

Rust verification:

- `cargo fmt --all`
- `cargo test -p anahtar-core`
- `cargo test -p anahtar-app`
- `cargo test -p anahtar-ffi`
- `cargo test`

Specific test expectations:

- Revealed entry detail never contains `Anahtar.Passkey.PrivateKey` material.
- Authenticator data decodes to 37 bytes and contains expected RP hash, flags, and counter bytes.
- Assertion signatures still verify with the generated public/private key pair.
- Reopening the vault after assertion shows the signature counter incremented.
- Invalid origins are rejected: `http://rp`, scheme-less host, unrelated host, malformed URL.
- JSON escaping test passes for challenge/origin strings requiring escaping.
- Malformed passkey fields list as unsupported and do not sign.

macOS verification:

- Build/link native app after rebuilding `anahtar-ffi` for the target architecture.
- Unlock copied test vault.
- Create/list/view passkey metadata without exposing private key.
- Trigger approval sheet and verify origin/challenge are displayed safely.
- Cancel produces no signature.
- Approve signs only matching RP ID/origin and refreshes counter.

Documentation verification:

- Browser/native messaging plan does not include master-password transfer from browser to host.
- Safari AutoFill remains documented as later feasibility work, not implemented.
- Main passkey plan accurately marks local passkey implementation complete and browser/Safari work planned/evaluated only.
