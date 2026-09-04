# Passkey Browser Extension Dev Smoke Plan

## Context

Anahtar now has a hardened passkey backend and a native messaging MVP bridge:

- KDBX-backed ES256 passkey create/list/assert with persisted counters.
- FFI/app/macOS approval flow.
- `anahtar-native-host` with Chrome/Firefox native messaging framing.
- Host-to-macOS-app IPC that forwards non-secret WebAuthn assertion metadata to an unlocked app/session.

The next narrow chunk is not full WebAuthn interception. It is a browser development smoke test proving that a browser extension can call Anahtar through native messaging and receive an approval-mediated assertion response.

## Goal

Build a minimal Chrome/Firefox-compatible development extension that can send a fixed/test `anahtar.passkey.assert` request to `anahtar-native-host`, trigger the Anahtar native approval sheet, and display approve/cancel/error results in the extension UI/console.

## Non-goals

- No `navigator.credentials.get()` monkey-patching/interception yet.
- No passkey registration/create flow from browser.
- No production extension packaging or store publishing.
- No Safari/AutoFill provider.
- No transfer of vault master password, key-file contents, or passkey private key to browser or native host.

## Approach

1. Add a lightweight extension under `apps/anahtar-browser-extension/`.
2. Provide a dev popup/options-style UI with fields for RP ID, origin, challenge, and credential ID.
3. Use `chrome.runtime.sendNativeMessage` / `browser.runtime.sendNativeMessage` to send `anahtar.passkey.assert` to `com.anahtar.passkey`.
4. Add native messaging manifest templates and install scripts for Chrome/Chromium and Firefox development profiles.
5. Add a small Node/dev script that can also frame and send a native-message request to the host for debugging outside the browser.
6. Document the smoke-test flow: build host, install manifest, load unpacked extension, unlock vault, send request, approve/cancel, inspect response.

## Files to add/modify

- `apps/anahtar-browser-extension/manifest.json` — MV3 Chrome-compatible manifest.
- `apps/anahtar-browser-extension/src/background.js` — native messaging wrapper.
- `apps/anahtar-browser-extension/src/popup.html` — dev smoke UI.
- `apps/anahtar-browser-extension/src/popup.js` — form handling and response display.
- `apps/anahtar-browser-extension/src/styles.css` — minimal UI styling.
- `apps/anahtar-browser-extension/native-host/com.anahtar.passkey.chrome.json.template` — Chrome/Chromium native host manifest template.
- `apps/anahtar-browser-extension/native-host/com.anahtar.passkey.firefox.json.template` — Firefox native host manifest template.
- `apps/anahtar-browser-extension/scripts/install-native-host.sh` — dev manifest installer.
- `apps/anahtar-browser-extension/scripts/send-native-message.js` — local host framing smoke harness.
- `apps/anahtar-browser-extension/README.md` — dev setup and smoke-test instructions.
- `docs/phase-plans/phase-passkeys-browser-extension.md` — mark dev smoke chunk and clarify full WebAuthn interception remains future work.

## Steps

- [x] Create `apps/anahtar-browser-extension` scaffold with MV3 manifest, background worker, popup UI, and basic styling.
- [x] Implement browser native messaging wrapper for `anahtar.passkey.assert` with no secret fields.
- [x] Add dev popup form with RP ID, origin, challenge, credential ID, and clientDataJSON generation.
- [x] Add native host manifest templates for Chrome/Chromium and Firefox using `com.anahtar.passkey`.
- [x] Add `install-native-host.sh` to build/install `anahtar-native-host` path into local browser native messaging manifest locations.
- [x] Add Node `send-native-message.js` harness for direct host smoke tests outside browser.
- [x] Document end-to-end dev smoke flow in extension README.
- [x] Update phase docs to show extension dev-smoke is separate from real WebAuthn interception.
- [x] Run validation: `cargo test -p anahtar-native-host`, `cargo test`, and static syntax checks for extension scripts.
- [x] Manually verify Chrome for Testing popup → background worker → native host → unlocked macOS approval: approved assertion returned with a persisted counter; cancellation returned `cancelled` without incrementing it; after locking, the listener stopped and the host returned `app_unavailable`.

## Verification

Automated/static verification:

- `cargo test -p anahtar-native-host`
- `cargo test`
- `node --check apps/anahtar-browser-extension/src/background.js`
- `node --check apps/anahtar-browser-extension/src/popup.js`
- `node --check apps/anahtar-browser-extension/scripts/send-native-message.js`

Manual smoke verification:

1. Build host: `cargo build -p anahtar-native-host --release`.
2. Install dev native host manifest.
3. Build/link/run Anahtar macOS app.
4. Unlock a copied test vault containing a passkey for `example.com`.
5. Load extension unpacked in Chrome/Chromium or Firefox.
6. Open popup, enter matching RP/origin/challenge/credential ID.
7. Send request.
8. Confirm Anahtar approval sheet appears with source `native messaging host`.
9. Cancel once and verify structured cancellation response in popup.
10. Send again, approve, and verify assertion response fields are displayed.
11. Verify passkey counter increments after approval.
12. Lock the vault and verify the localhost listener stops and the host returns `app_unavailable`.

## Security notes

- The extension UI must not request or store vault credentials.
- The native host manifest is restricted to extension IDs/origins by browser manifest policy.
- This smoke UI is development-only and should be clearly labeled as such.
- Real WebAuthn interception requires a later plan for page-isolated script injection, request normalization, response mapping, and compatibility testing.
