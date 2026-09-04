# Passkey Native Messaging MVP Plan

## Context

Anahtar now has a hardened local passkey foundation: KDBX-backed ES256 passkey create/list/assert, persisted signature counters, FFI exposure, and a native macOS approval sheet. The next product step is browser integration, but the full browser-extension scope is too broad for one chunk.

This chunk narrows the next phase to the minimum secure bridge needed before building browser UI: a native messaging host can receive a browser-style assertion request, forward only non-secret WebAuthn metadata to an already-unlocked macOS app/session, trigger explicit approval, and return a signed assertion. The host must never receive the vault master password, key-file contents, or passkey private key.

## Approach

Implement a host + local IPC bridge for **assertion only** (`navigator.credentials.get()`-style flow), with a local framed-message harness instead of a full browser extension first.

Recommended MVP boundary:

1. Add a small Rust `anahtar-native-host` binary that implements Chrome/Firefox native messaging stdio framing and request/response JSON parsing.
2. Add a macOS-app local IPC endpoint, active only while the vault is unlocked, that receives sanitized passkey assertion requests from the host.
3. Reuse the existing macOS approval sheet/model path to approve or cancel the IPC request.
4. On approval, the macOS app calls the existing FFI `anahtar_assert_passkey_json` persisted assertion path using its in-memory session password.
5. Return only assertion response/error to the host, then to the framed-message caller.
6. Verify the bridge with a local command-line/native-message harness before adding extension service-worker/WebAuthn interception.

Key constraints:

- No master password or key-file contents in browser/host/native-message payloads.
- Assertion only; registration/create is explicitly out of this chunk.
- Chrome/Firefox extension scaffold is out of this chunk except for documenting manifest shape.
- Safari/macOS AutoFill remains out of scope.

## Files to modify

- `Cargo.toml` — add `crates/anahtar-native-host` workspace member.
- `crates/anahtar-native-host/Cargo.toml` — native host binary crate.
- `crates/anahtar-native-host/src/main.rs` — stdio frame loop, schema validation, IPC client, JSON responses.
- `apps/anahtar-macos/Sources/AnahtarMac/AppModel.swift` — pending external passkey request state and approve/cancel completion path.
- `apps/anahtar-macos/Sources/AnahtarMac/RootView.swift` — reuse/adjust approval sheet labels for external request source.
- `apps/anahtar-macos/Sources/AnahtarMac/BackendBridge.swift` — reuse existing persisted assertion request DTO.
- New macOS IPC helper file, e.g. `apps/anahtar-macos/Sources/AnahtarMac/PasskeyIpcServer.swift` — local Unix-domain socket or loopback IPC server.
- `docs/phase-plans/phase-passkeys-browser-extension.md` — update to reflect the narrowed bridge-first chunk and host/app boundary.
- `docs/threat-model.md` — add native host/app IPC trust boundary details.

## Reuse

- `crates/anahtar-ffi/src/lib.rs`
  - `anahtar_assert_passkey_json` persisted signing endpoint.
- `apps/anahtar-macos/Sources/AnahtarMac/AppModel.swift`
  - in-memory session password and no-secret-persistence model.
  - existing `preparePasskeyAssertion` / `confirmPasskeyAssertion` approval flow.
- `apps/anahtar-macos/Sources/AnahtarMac/RootView.swift`
  - existing `PasskeyApprovalSheet`.
- `crates/anahtar-core/src/internal.rs`
  - strict RP/origin/clientData validation, protected private key enforcement, persisted counter.
- Existing FFI JSON response shape (`ok/data/error`) for host response consistency.

## Steps

- [x] Define `anahtar.passkey.assert` host/app IPC JSON request and response structs with no vault password/key material.
- [x] Add `crates/anahtar-native-host` with native messaging 4-byte little-endian length framing.
- [x] Implement host-side validation for message type, request id, `rpId`, `origin`, `challenge`, optional `credentialId`, and `clientDataJSON` size limits.
- [x] Add host IPC client that forwards the sanitized request to the running macOS app/session and returns app response.
- [x] Add macOS IPC server that starts only after unlock and stops on lock; reject requests when locked.
- [x] Require a fresh per-unlock app IPC session token; keep it out of browser/native-message payloads and remove its owner-only descriptor on lock.
- [x] Add pending external passkey assertion state in `AppModel` and show approval sheet with source = native messaging host.
- [x] On approve, call existing `backend.assertPasskey(...)` with session credentials; on cancel, return a structured cancellation error.
- [x] Add a local framed-message test harness for the host without a browser extension.
- [x] Add unit/integration tests for malformed frame, oversized payload, locked app/session, user cancel, RP/origin mismatch, and successful approved assertion.
- [x] Update docs and threat model with the host/app IPC trust boundary and no-secret message contract.

## Verification

Rust/native host verification:

- `cargo fmt --all`
- `cargo test -p anahtar-native-host`
- `cargo test`
- Feed a valid length-prefixed `anahtar.passkey.assert` message into the host and verify a well-formed response.
- Feed malformed/oversized/native-message payloads and verify safe errors without secret leakage.

macOS verification:

- Build Rust FFI and Swift app.
- Unlock copied test vault in Anahtar.
- Start/confirm IPC server availability only while unlocked.
- Send assertion request through host harness.
- Confirm approval sheet displays RP ID, origin, challenge, entry/user info, and request source.
- Cancel returns cancellation error and does not increment counter.
- Approve returns assertion and increments persisted counter.
- Lock vault; subsequent host requests fail without signing.

Manual end-to-end smoke:

1. Open copied generated vault in macOS app.
2. Create or use a test passkey for `example.com`.
3. Run host harness with `rpId = example.com`, `origin = https://example.com`, matching `credentialId`, and valid `clientDataJSON`.
4. Approve in the app.
5. Verify returned `authenticatorData`, `clientDataJSON`, `signature`, `credentialId`, and incremented counter.

## Explicit non-goals for this chunk

- No browser extension service worker or injected WebAuthn interception yet.
- No passkey registration/create from browser.
- No master password transfer to native host.
- No Safari/AutoFill provider.
- No background signing or remembered approval.
