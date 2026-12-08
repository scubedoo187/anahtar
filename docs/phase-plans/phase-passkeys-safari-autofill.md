# Safari/macOS AutoFill Provider

Status: implementation started — password AutoFill foundation slice complete; signed production integration pending

## Scope

Anahtar native macOS Password AutoFill is implemented as a separate AuthenticationServices track. It is intended for Safari and compatible macOS apps that use Apple's credential-provider extension surface.

This track is separate from:

- passkey/WebAuthn assertion integration;
- Chrome/Firefox login autofill, which remains a browser-extension feature;
- Chrome's `webAuthenticationProxy`, which remains passkey-only.

## Completed foundation slice

- Added `AnahtarCredentialProvider` SwiftPM target.
- Added compile-checked `ASCredentialProviderViewController` shell using the macOS 13-compatible callback surface.
- Added bounded AutoFill list/provide broker contracts in `AutoFillBrokerContract.swift`.
- Ensured list candidates have no password field.
- Added Rust exact-host candidate listing and selected-credential operations in `crates/anahtar-core/src/autofill.rs`.
- Added provider Info.plist and entitlement templates.
- Added bundle validation script and deterministic contract harness.
- Kept the provider fail-closed and out of the unsigned alpha app bundle.

## Remaining implementation slices

1. Replace the fail-closed provider shell with the signed XPC broker client.
2. Add app-owned endpoint handlers backed by the open Rust database session.
3. Add session-scoped identity publication and stale-identity invalidation.
4. Implement interactive locked-vault activation/retry without collecting the master password in the extension.
5. Build and embed a real `.appex` target through a canonical macOS packaging path.
6. Run Safari and compatible-app real-surface tests.
7. Complete Developer ID signing, notarization, clean-machine enablement, update, and rollback tests.

## Security gates

- Rust remains the KDBX authority.
- Candidate listing contains only exact host, title, username, and opaque identity ID.
- Passwords are returned only for the selected identity and are never stored in the system identity index.
- The extension never unlocks the vault or handles the master password.
- Exact-host matching is fail-closed; no parent-domain or subdomain guessing.
- Unsigned alpha artifacts do not claim native AutoFill support.

Detailed execution plan: `plans/macos-native-autofill-credential-provider.md`.
