# Passkeys Browser Extension + Native Messaging Plan

Status: planned

## Goal

Implement a browser integration path that uses Anahtar as a local WebAuthn authenticator for Chrome and Firefox through native messaging, while preserving current Rust-first KDBX signing behavior and explicit local approval.

## Scope (MVP)

1. Chrome and Firefox extension UI/logic for `navigator.credentials.create()` and `navigator.credentials.get()` interception paths.
2. Native messaging host wrapper around existing Rust core assertion logic.
3. Approval UX requirement:
   - every assertion request prompts a confirmation in the native macOS app before signing.
4. Strict RP/origin checks remain enforced in Rust (`assert_passkey`).
5. Non-browser assertion fallback path remains unchanged.

## Non-Scopes (Phase 1)

- Registration attestation flows that include full CTAP policy negotiation.
- Full credential backup/restore UI in-browser.
- Auto-sync of passkeys to browser storage.
- Safari extension in phase 1.

## Message contract (v1)

### Browser → Host: `anahtar.passkey.assert`

```json
{
  "id": "uuid-or-incrementing-call-id",
  "type": "anahtar.passkey.assert",
  "params": {
    "rpId": "github.com",
    "origin": "https://github.com",
    "challenge": "... base64url-no-pad ...",
    "userHandle": "... optional base64url-no-pad ...",
    "credentialId": "... optional base64url-no-pad ...",
    "clientDataJSON": "{...raw JSON...}",
    "extensions": {}
  }
}
```

### Host → Browser

```json
{
  "id": "same-id",
  "ok": true,
  "data": {
    "credentialId": "...",
    "authenticatorData": "base64url-no-pad",
    "clientDataJSON": "...",
    "signature": "base64url-no-pad",
    "userHandle": "...",
    "signatureCounter": 1
  }
}
```

Error response:

```json
{
  "id": "same-id",
  "ok": false,
  "error": {"kind": "verification_failed", "message": "..."}
}
```

## API bridge strategy

- The browser and native messaging host must never receive or forward the vault master password or key-file contents.
- The host should forward validated WebAuthn request metadata to an already-unlocked Anahtar app/session over a local IPC boundary, then wait for explicit native approval.
- The app/session invokes the persisted Rust assertion path internally and returns only the assertion response.
- Host binary may be a small wrapper that validates extension metadata and request shape before forwarding to the app/session.
- For now, host should be separate from UI app process to keep permissions and launch behavior clear.

## Native messaging host manifest (example)

### Chrome/Chromium

`~/Library/Application Support/Google/Chrome/NativeMessagingHosts/com.anahtar.passkey.json`

```json
{
  "name": "com.anahtar.passkey",
  "description": "Anahtar passkey bridge",
  "path": "/Users/<user>/Library/Application Support/Anahtar/anahtar-native-host",
  "type": "stdio",
  "allowed_origins": [
    "chrome-extension://<extension-id>"
  ]
}
```

### Firefox

`~/Library/Application Support/Mozilla/NativeMessagingHosts/com.anahtar.passkey.json`

with same fields as Chromium manifest.

## Extension flow (Chrome/Firefox)

- Service worker intercepts `get()` and `create()` options.
- If WebAuthn fields match passkey mode and Anahtar policy is available, send request to host.
- Validate returned assertion and return it to web page.
- Show user-facing status if host denied or timed out.

## Security and policy

- All messages must be signed with an allowlisted `origin`/extension ID in manifest and runtime checks.
- Host must verify request schema and `rpId`/`origin` consistency before forwarding to the unlocked app/session.
- Keep challenge bytes opaque and never log them except redacted metadata.
- Require explicit confirmation in Anahtar prior to signing for every request in MVP.

## Bridge-first native messaging MVP

Before the full extension service-worker/UI work, Anahtar implements a narrowed native messaging host + app IPC bridge:

- `crates/anahtar-native-host` reads/writes Chrome/Firefox native messaging 4-byte little-endian frames.
- The host validates `anahtar.passkey.assert` request shape and forwards only non-secret assertion metadata to the unlocked macOS app/session over localhost IPC.
- The macOS IPC server is active only while unlocked, requires a fresh per-unlock session token supplied by the local host, and reuses the native approval sheet. The current transport is local-only TCP; a production XPC boundary requires a launchd-managed broker (see `plans/passkey-xpc-production-boundary.md`).
- The app invokes the persisted Rust/FFI assertion path with its in-memory session credentials and returns only assertion data or structured errors.

## Browser extension dev smoke

The first browser-side implementation is a development-only extension under `apps/anahtar-browser-extension/`:

- MV3 manifest with `nativeMessaging` permission.
- Popup form that sends `anahtar.passkey.assert` test requests to `com.anahtar.passkey`.
- Native host manifest templates and development installer script.
- Node framed-message harness for direct host testing outside the browser.
- No `navigator.credentials.get()` interception yet. The approved Chrome-first implementation plan is `plans/passkey-browser-webauthn-proxy.md`: it uses `chrome.webAuthenticationProxy`, not a page-world override; Firefox remains smoke-only until an equivalent supported API is verified.

## Steps

- [x] Stand up a minimal host listener and local message parser.
- [x] Add manifest + extension build pipeline.
- [ ] Implement `navigator.credentials.get()` mapping to `anahtar.passkey.assert`.
- [x] Wire existing approval sheet to extension/native-host requests.
- [ ] Add browser-side negative-path tests for:
  - wrong extension origin,
  - rpId mismatch,
  - malformed payload,
  - user-cancel.

## Milestone exit criteria

- A test RP page in local dev can invoke a mock passkey assertion and receive a valid WebAuthn response from Anahtar without browser extension UI leakage.
- No regression in macOS local approval/metadata flows.
