# Phase — Passkey Support Plan

Status: planning/research started

## Decision

Anahtar can support passkeys, but it should do so in staged layers rather than attempting browser or OS integration first. The first implementation track is Anahtar-owned WebAuthn/passkey data stored inside KDBX entries, with Rust-owned parsing, key generation, and assertion signing. Browser extension/native messaging and Safari/macOS AutoFill provider work are later integration phases.

## Scope

Initial scope:

- Define an Anahtar-specific KDBX custom-field schema for passkey material.
- Support ES256/P-256 passkeys first.
- Store passkey private key material only in KDBX protected/custom field material.
- List passkey metadata in Rust and native macOS without exposing private keys.
- Create Anahtar-owned passkey credentials into KDBX entries.
- Generate local WebAuthn assertions from an unlocked vault.
- Enforce strict RP ID matching before signing.
- Require native explicit user approval before a signing operation.
- Build a local non-browser assertion harness before browser integration.

Later scope:

- Chrome/Firefox extension plus native messaging host.
- Browser-side WebAuthn `create()` / `get()` integration.
- Real-site compatibility testing using low-risk test accounts.
- Safari/macOS AutoFill or credential-provider feasibility investigation.

## Non-goals

- No OS-level passkey provider in the first pass.
- No Safari AutoFill provider implementation in the first pass.
- No browser extension until local storage/create/assert flows pass.
- No support for every WebAuthn algorithm initially; ES256/P-256 first.
- No synced/cloud passkey transport.
- No attestation trust-chain validation beyond what local registration data requires for Anahtar-owned credentials.
- No exporting private keys in UI, logs, JSON reports, screenshots, or crash reports.
- No persisted master password, entry secrets, passkey private keys, TOTP secrets, key-file contents, browser storage secrets, or native messaging logs containing secrets.
- No Swift reimplementation of KDBX traversal, passkey parsing, signing, or write logic.

## Threat model deltas

Passkeys add a new class of secret: credential private keys. They are not clipboard-style transient values; they can authenticate to remote services and therefore require stricter controls.

Additional threats:

- Phishing via signing a challenge for a mismatched origin/RP ID.
- Confused-deputy native messaging requests from a malicious extension/page.
- Accidental private key exposure through custom-field display, logs, JSON DTOs, errors, crash reports, or screenshots.
- Replay/malformed challenge handling bugs.
- Incorrect signature counter handling.
- Browser-extension compromise or malicious native messaging caller.
- KDBX compatibility ambiguity if other KeePass clients display Anahtar passkey custom fields as ordinary fields.

Required mitigations:

- Strict `rpId` equality or WebAuthn-valid suffix matching only where specified and tested; never sign for an unrelated RP.
- Include origin, RP ID, entry title, and username in an explicit native approval sheet before signing.
- Treat private key fields as secret/protected fields and never return them in metadata/list DTOs.
- Keep passkey operations behind an unlocked in-memory session; never persist session password.
- Use allowlisted native messaging host IDs/origins in the later browser phase.
- Add negative tests for RP mismatch, missing private key, unsupported algorithm, and locked/no-session signing.

## WebAuthn data model summary

A passkey credential needs at least:

- RP ID, e.g. `github.com`.
- RP display/name metadata where available.
- User handle bytes.
- Username/display name.
- Credential ID bytes.
- Public key and private key.
- COSE algorithm identifier; ES256 is `-7`.
- Signature counter.
- Discoverable/resident credential flag.
- Optional transports/backup state metadata later.

Assertion signing needs:

- Client data hash from browser/client JSON.
- Authenticator data containing RP ID hash, flags, and counter.
- Signature over `authenticatorData || clientDataHash`.
- Credential lookup by RP ID and optional credential ID allow-list.

## Rust crate choice

Initial choice for implementation spike:

- `passkey-types = 0.5.0` for WebAuthn/CTAP type definitions where they fit Anahtar DTOs.
- `p256 = 0.14.0-rc.12` with ECDSA support for ES256/P-256 signing.
- `rand_core` / crate-compatible OS RNG via `p256` defaults for key generation.
- `sha2` for SHA-256 hashes if not re-exported through chosen crypto APIs.
- `base64ct` or existing URL-safe base64 utilities for WebAuthn base64url fields.
- `serde`/`serde_json` for request/response DTOs.
- `ciborium = 0.2.2` and/or `coset = 0.4.2` only if COSE key encoding/parsing is needed in Anahtar-owned schema or authenticator data fixtures.

Rationale:

- ES256/P-256 is the required first algorithm for broad passkey compatibility.
- `p256` is a focused RustCrypto implementation with ECDSA signing support and permissive licensing.
- `passkey-rs` crates are maintained by 1Password and provide useful WebAuthn/passkey type definitions, but Anahtar should avoid importing a full browser/RP architecture before the local authenticator model is clear.
- `coset`/`ciborium` should be pulled only when COSE/CBOR encoding is actually needed, to avoid premature dependency surface.

Deferred crate decisions:

- Whether to use `passkey-authenticator` directly for authenticator behavior or implement a smaller Anahtar-specific local authenticator around `passkey-types` + `p256`.
- Whether browser extension message DTOs should mirror `passkey-types` exactly or use Anahtar-specific JSON DTOs.

## KDBX custom-field schema

Use namespaced custom fields on normal KeePass entries. A normal password entry can also carry passkey material, but passkey-only entries are allowed by leaving ordinary username/password fields empty except for display metadata.

### Version 1 fields

| Field | Required | Protected | Encoding | Notes |
|---|---:|---:|---|---|
| `Anahtar.Passkey.SchemaVersion` | yes | no | decimal string | Initial value: `1`. |
| `Anahtar.Passkey.RPId` | yes | no | UTF-8 string | Canonical relying party ID, e.g. `github.com`. Lowercase, no scheme/path. |
| `Anahtar.Passkey.UserHandle` | yes | no | base64url no padding | WebAuthn user handle bytes. |
| `Anahtar.Passkey.UserName` | yes | no | UTF-8 string | Login/user name for display and matching. |
| `Anahtar.Passkey.UserDisplayName` | no | no | UTF-8 string | Optional friendly display name. |
| `Anahtar.Passkey.CredentialID` | yes | no | base64url no padding | Credential ID bytes. Must be unique per vault. |
| `Anahtar.Passkey.Algorithm` | yes | no | decimal string | COSE alg; initial supported value: `-7` for ES256. |
| `Anahtar.Passkey.PublicKey` | yes | no | base64url no padding | SEC1 uncompressed P-256 point. |
| `Anahtar.Passkey.PrivateKey` | yes | yes | base64url no padding | 32-byte P-256 private scalar. |
| `Anahtar.Passkey.SignatureCounter` | yes | no | decimal string | Unsigned 32-bit compatible counter, initially `0`. |
| `Anahtar.Passkey.Discoverable` | yes | no | `true`/`false` | Whether this is a discoverable/resident credential. |
| `Anahtar.Passkey.CreatedAt` | no | no | RFC3339 string | Optional metadata. |
| `Anahtar.Passkey.LastUsedAt` | no | no | RFC3339 string | Optional metadata updated after successful assertion. |

### Private key field rules

- `Anahtar.Passkey.PrivateKey` is secret material.
- It must be stored as a protected KDBX field where the writer supports protected custom fields.
- It must never be included in list/detail metadata, write reports, FFI metadata responses, logs, toasts, screenshots, or crash reports.
- Any future export flow must be separate, explicit, and out of initial scope.

### Canonicalization and validation rules

- `RPId` must be a lowercase host name with no URL scheme, port, path, query, fragment, or whitespace; invalid URL-like values are rejected rather than silently canonicalized.
- `CredentialID`, `UserHandle`, `PublicKey`, and `PrivateKey` must use base64url without padding.
- Assertion `origin` must parse as an HTTPS origin whose host exactly matches the stored RP ID, with no username, password, path, query, or fragment.
- Provided `clientDataJSON` must parse as JSON and its `type`, `origin`, and `challenge` must match the assertion request.
- `Algorithm` must be `-7` until additional algorithms are explicitly implemented.
- `SignatureCounter` parse failures make the passkey invalid for signing; metadata listing may surface a non-secret validation error.
- Unknown `Anahtar.Passkey.*` fields must be preserved during ordinary entry edits.

### Migration/versioning rules

- Schema version is per entry, not global vault state.
- Version `1` is the only writable version for the first implementation.
- Readers must reject signing for schema versions greater than the maximum supported version.
- Readers may list unsupported future versions as metadata with `supported = false`, but must not sign.
- Any future migration must be explicit and write a normal Anahtar write report.
- Field renames must be additive for at least one version: new readers should understand old and new fields, while writers only emit the current version.
- The implementation must not silently reinterpret private key encodings; if encoding changes, add either `Anahtar.Passkey.PrivateKeyEncoding` or a new schema version.

## Milestones

1. Storage and metadata listing.
2. Credential creation in a copied test vault.
3. Local assertion signing harness.
4. Native metadata UI and explicit signing approval sheet.
5. Browser extension/native messaging plan (`docs/phase-plans/phase-passkeys-browser-extension.md`).
6. Chrome/Firefox extension implementation.
7. Safari/macOS AutoFill feasibility evaluation (`docs/phase-plans/phase-passkeys-safari-autofill.md`).

## Verification

- Unit tests for passkey custom-field parsing.
- Unit tests that private key fields are redacted from summaries and write reports.
- Round-trip tests creating a passkey in a copied vault and reopening it.
- Assertion signing fixture tests.
- Negative tests for wrong `rpId`, missing private key, malformed challenge, unsupported algorithm, and locked/no-session signing.
- Native smoke test for metadata display and approval/cancel signing flow.
