# Anahtar Browser Sign-in Developer Preview

Browser sign-in is **Coming Soon** in normal Anahtar builds. This directory contains a development-only Chrome/Firefox extension and must be used only with test accounts and copied test vaults.

This is **not** yet the full WebAuthn interception implementation. It proves this bridge:

```text
Extension popup -> anahtar-native-host -> Anahtar macOS app IPC -> approval sheet -> assertion response
```

Chrome WebAuthenticationProxy is present only in the prepared Chrome extension bundle. Its popup has an explicit, non-persistent Enable/Disable control; browser cancellation sends a bounded native cancellation request to close an awaiting approval. The checked-in local HTTPS RP fixture verifies the browser-created `PublicKeyCredential`, exact RP/origin/clientData, user-presence flag, persisted counter, and ES256 signature. This remains an **experimental fixture-only path** until its full positive/negative Chrome smoke suite is complete. Firefox remains popup-smoke-only.

The popup now defaults to alpha-safe status only (outcome, RP ID, redacted credential suffix, counter). The raw request/response inspector is inside the collapsed **Developer smoke tools** section and requires an explicit reveal checkbox; do not include its output in alpha feedback.

## Security boundary

- Do not enter vault master passwords in the extension.
- The extension request contains only non-secret WebAuthn assertion metadata: RP ID, origin, challenge, optional credential ID, optional clientDataJSON.
- `anahtar-native-host` forwards the request to the already-unlocked Anahtar app/session.
- On every unlock the app creates a fresh local IPC session token. The host reads it from the owner-only app session descriptor and injects it only into app IPC; the extension never receives it.
- The native app uses its in-memory session credentials and existing FFI persisted assertion path.

## Build host and preview-enabled app

From the repository root:

```bash
cargo build -p anahtar-native-host --release
ANAHTAR_BROWSER_SIGNIN_PREVIEW=1 apps/anahtar-macos/scripts/build-app.sh
```

A normal release build does not start the development TCP listener or show developer sign-in controls.

## Install native host manifest

Firefox development install:

```bash
apps/anahtar-browser-extension/scripts/install-native-host.sh --browser firefox
```

Chrome/Chromium requires the unpacked extension ID. First prepare and load the Chrome-specific unpacked directory (it alone receives the Chrome-only `webAuthenticationProxy` permission), copy the ID, then run:

```bash
apps/anahtar-browser-extension/scripts/prepare-extension.sh \
  --browser chrome \
  --output /tmp/anahtar-chrome-extension
```

Then run:

```bash
apps/anahtar-browser-extension/scripts/install-native-host.sh \
  --browser chrome \
  --chrome-extension-id <your-unpacked-extension-id>
```

Chromium:

```bash
apps/anahtar-browser-extension/scripts/install-native-host.sh \
  --browser chromium \
  --chrome-extension-id <your-unpacked-extension-id>
```

Chrome for Testing (automation only; use the same `--user-data-dir` supplied when launching Chrome):

```bash
apps/anahtar-browser-extension/scripts/install-native-host.sh \
  --browser chrome-testing \
  --chrome-extension-id <your-unpacked-extension-id> \
  --chrome-user-data-dir /tmp/anahtar-chrome-profile
```

## Load extension

### Chrome/Chromium

1. Prepare `/tmp/anahtar-chrome-extension` with `prepare-extension.sh` above.
2. Open `chrome://extensions` or `chrome://extensions` in Chromium.
3. Enable Developer mode.
4. Click “Load unpacked”.
5. Select `/tmp/anahtar-chrome-extension`.

### Firefox

1. Open `about:debugging#/runtime/this-firefox`.
2. Click “Load Temporary Add-on”.
3. Select `apps/anahtar-browser-extension/manifest.json`.

## Smoke test

1. Build/link/run Anahtar macOS app.
2. Unlock a copied test vault containing a passkey for `example.com`.
3. Ensure the passkey credential ID is known, or leave Credential ID blank if there is only one matching RP credential.
4. Open the Anahtar extension popup.
5. Enter:
   - RP ID: `example.com`
   - Origin: `https://example.com`
   - Challenge: base64url no padding, e.g. `Y2hhbGxlbmdl`
   - Credential ID: optional base64url no padding
6. Click “Send assertion request”.
7. Anahtar should show an approval sheet with source `native messaging host`.
8. Cancel once and verify a structured cancellation response.
9. Send again, approve, and verify assertion response fields in the popup.
10. Confirm the passkey signature counter increments in Anahtar.

## Real Chrome WebAuthn HTTPS fixture

The fixture uses the fixed `passkey.test` RP mapped to loopback by a Chrome for Testing resolver rule. It generates a disposable KDBX vault and short-lived self-signed certificate locally; neither is checked in. Chrome trusts only the generated certificate's SPKI pin for this run.

```bash
apps/anahtar-browser-extension/scripts/prepare-webauthn-fixture.sh
ANAHTAR_BROWSER_SIGNIN_PREVIEW=1 apps/anahtar-macos/scripts/build-app.sh
open apps/anahtar-macos/build/Anahtar.app
```

Unlock `/tmp/anahtar-webauthn-fixture.kdbx` with `testpass`, then launch the fixture:

```bash
apps/anahtar-browser-extension/scripts/launch-webauthn-fixture.sh
```

In Chrome for Testing:

1. Enable the proxy in the extension tab.
2. In the RP tab, click **Request Anahtar assertion**.
3. Confirm Anahtar displays `passkey.test`, then explicitly approve.
4. Require the RP result to say `Verified browser PublicKeyCredential`, `ES256 signature valid`, and show a positive counter.
5. For cancellation, start another request and click **Abort browser request**; the native approval sheet must close without signing.
6. Disable the proxy and confirm a later request uses Chrome's normal authenticator flow, then stop the fixture with `scripts/stop-webauthn-fixture.sh`.

Chrome for Testing 145 emitted `onRequestCanceled` for the explicit WebAuthn `AbortSignal` path but not for a page reload. Use the fixture Abort button for deterministic cancellation coverage; app disconnect/timeout/lock still bound an abandoned native request.

Set `ANAHTAR_CHROME_BIN` if Chrome for Testing is not in Playwright's cache. This fixture does not modify `/etc/hosts`, install a root CA, weaken Anahtar's HTTPS validation, or expose the passkey private key.

## Direct host harness

You can test native-message framing without the browser:

```bash
apps/anahtar-browser-extension/scripts/send-native-message.js \
  --rp-id example.com \
  --origin https://example.com \
  --challenge Y2hhbGxlbmdl
```

If Anahtar is not running/unlocked, this should return an `app_unavailable` or locked-style error.

## Static checks

```bash
node --test apps/anahtar-browser-extension/test/webauthn-proxy.test.js
node --test apps/anahtar-browser-extension/test/https-rp/verifier.test.mjs
node --check apps/anahtar-browser-extension/src/background.js
node --check apps/anahtar-browser-extension/src/webauthn-proxy.js
node --check apps/anahtar-browser-extension/src/popup.js
node --check apps/anahtar-browser-extension/scripts/send-native-message.js
```
