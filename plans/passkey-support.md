# Passkey Support Plan

## Context

Anahtar is currently a Rust-first KeePass/KDBX-compatible password manager with a native macOS app backed by `anahtar-app::AnahtarService` and `crates/anahtar-ffi`. Existing phase plans explicitly kept passkeys/browser extension work out of the native macOS transition. The new goal is to plan passkey support without breaking the current architecture or duplicating KDBX logic in Swift.

Passkey support is feasible, but it is a product area rather than a small UI feature: it needs a KDBX storage schema, WebAuthn/FIDO2 signing logic, browser or platform integration, and strict origin/RP validation.

## Approach

Build passkeys incrementally, starting with Anahtar-owned passkey storage and local signing primitives before attempting browser integration.

Recommended initial path:

1. Define an Anahtar passkey storage schema inside KDBX entries using namespaced custom fields.
2. Add Rust backend types and service methods for listing passkey metadata, creating passkeys, and generating WebAuthn assertions.
3. Expose the new operations through `crates/anahtar-ffi` for the native macOS app.
4. Add native macOS UI for viewing passkey metadata and requiring explicit user approval before any signing operation.
5. Build a local WebAuthn assertion spike/test harness before browser extension work.
6. Add a browser extension + native messaging host later, with Chrome/Firefox as the practical first integration path.
7. Investigate Safari/macOS Password AutoFill provider separately as a later native-platform track.

The first implementation should not try to become an OS-level credential provider. It should prove Anahtar can safely store and use passkey private keys from KDBX via the Rust backend.

## Files to modify

Likely implementation paths:

- `crates/anahtar-core/src/internal.rs` — passkey KDBX schema parsing/writing and credential lookup helpers.
- `crates/anahtar-core/src/lib.rs` or new module files — public passkey DTOs and operations.
- `crates/anahtar-app/src/lib.rs` — `AnahtarService` passkey methods.
- `crates/anahtar-ffi/src/lib.rs` — C ABI JSON endpoints for passkey operations.
- `apps/anahtar-macos/Sources/AnahtarMac/BackendBridge.swift` — Swift DTOs/bridge calls.
- `apps/anahtar-macos/Sources/AnahtarMac/AppModel.swift` — passkey state/actions.
- `apps/anahtar-macos/Sources/AnahtarMac/RootView.swift` — passkey metadata/detail/approval UI.
- `docs/gui-api-contract.md` — passkey API/secret-handling contract.
- `docs/threat-model.md` — passkey private key, signing consent, RP/origin validation, and phishing considerations.
- `docs/phase-plans/phase-passkeys.md` — final phased passkey execution plan.
- Later: `apps/anahtar-browser-extension/` or similar — browser extension + native messaging integration.

## Reuse

Existing code and policy to reuse:

- `crates/anahtar-app/src/lib.rs` — service boundary and `WriteMode` policy.
- `crates/anahtar-core/src/internal.rs` — existing KDBX traversal, custom field handling, write verification, and group/entry mutation patterns.
- `crates/anahtar-ffi/src/lib.rs` — current C ABI + JSON DTO pattern.
- `apps/anahtar-macos/Sources/AnahtarMac/BackendBridge.swift` — synchronous JSON bridge pattern.
- `apps/anahtar-macos/Sources/AnahtarMac/AppModel.swift` — in-memory session password model and no-secret persistence rule.
- `docs/gui-api-contract.md` — credential handling and no duplicated backend logic.
- `docs/threat-model.md` — no secret logging/persistence baseline.

Potential external crates/libraries to evaluate during the spike:

- Rust WebAuthn/FIDO2 primitives for parsing creation/assertion options and signing.
- P-256 / ES256 signing crates compatible with WebAuthn.
- Native messaging protocol examples for Chrome/Firefox.

## Proposed Anahtar KDBX schema

Use Anahtar-namespaced custom fields on normal KeePass entries. Initial schema should be documented and versioned.

Example field names:

- `Anahtar.Passkey.SchemaVersion`
- `Anahtar.Passkey.RPId`
- `Anahtar.Passkey.UserHandle`
- `Anahtar.Passkey.UserName`
- `Anahtar.Passkey.CredentialID`
- `Anahtar.Passkey.Algorithm`
- `Anahtar.Passkey.PrivateKey`
- `Anahtar.Passkey.SignatureCounter`
- `Anahtar.Passkey.Discoverable`

Sensitive fields:

- `Anahtar.Passkey.PrivateKey` must be treated as a secret.
- UI must never display or copy the private key.
- Logs, errors, JSON reports, and crash reports must not contain private key material.

## Steps

- [x] Create `docs/phase-plans/phase-passkeys.md` with explicit scope, non-goals, and threat model deltas.
- [x] Research WebAuthn data model and choose Rust crypto/parsing crates for ES256/P-256 first.
- [x] Define KDBX custom-field schema and migration/versioning rules.
- [x] Add Rust DTOs for passkey metadata, create request, assertion request, and assertion response.
- [x] Implement core parser/listing for passkey metadata from KDBX entries.
- [x] Implement passkey creation into a KDBX entry with private key stored only in protected/custom field material.
- [x] Implement local assertion signing with strict `rpId` matching.
- [x] Add `AnahtarService` methods for passkey list/create/assert.
- [x] Add FFI JSON endpoints for the same operations.
- [x] Add native macOS read-only passkey metadata display.
- [x] Add native explicit signing approval sheet that shows RP ID, origin, entry title, and username.
- [x] Build a local non-browser WebAuthn assertion test harness.
- [x] Only after the local harness passes, plan browser extension/native messaging. (Planned in `docs/phase-plans/phase-passkeys-browser-extension.md`)
- [x] Plan Chrome/Firefox extension and native messaging host implementation. (Planned in `docs/phase-plans/phase-passkeys-browser-extension.md`; implementation remains future work.)
- [x] Evaluate Safari/macOS AutoFill provider feasibility and packaging requirements. (Evaluated in `docs/phase-plans/phase-passkeys-safari-autofill.md`; implementation remains future work.)

## Verification

Initial non-browser verification:

- Unit tests for passkey custom-field parsing.
- Unit tests that private key fields are not serialized in summaries/reports.
- Round-trip tests creating a passkey in a copied KDBX vault and reopening it.
- Assertion signing tests using deterministic challenge fixtures.
- Negative tests:
  - wrong `rpId` rejected,
  - missing private key rejected safely,
  - unsupported algorithm rejected,
  - locked/no-password session cannot sign.

Native app verification:

- Unlock copied test vault.
- Create/list passkey metadata without showing private key.
- Attempt signing and verify approval sheet appears.
- Confirm cancel refuses signing.
- Confirm approval signs only matching RP ID.
- Confirm no passkey private key appears in toast/errors/log-like UI.

Future browser verification:

- Chrome/Firefox native messaging handshake.
- WebAuthn create/get fixtures.
- Real-site smoke tests against low-risk test accounts.
- Origin/RP mismatch phishing tests.

## Open decisions

- Which first integration target should be prioritized after the local spike: Chrome/Firefox extension or Safari/macOS AutoFill provider?
- Should Anahtar passkeys be stored inside existing password entries or separate passkey-only entries?
- Should passkey creation be allowed in the native app first, or only imported/generated from browser registration flows?
- What should the visible group/category convention be for passkey-enabled entries?
