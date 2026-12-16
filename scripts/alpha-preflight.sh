#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

for variable in ANAHTAR_PASSKEY_APPROVAL_TIMEOUT_SECONDS ANAHTAR_IDLE_LOCK_TIMEOUT_SECONDS ANAHTAR_BROWSER_SIGNIN_PREVIEW; do
  if [[ -n "${!variable:-}" ]]; then
    echo "Refusing alpha preflight while $variable is set." >&2
    exit 1
  fi
done

case "$(uname -m)" in
  arm64) RUST_TARGET="aarch64-apple-darwin" ;;
  x86_64) RUST_TARGET="x86_64-apple-darwin" ;;
  *) echo "Unsupported macOS architecture: $(uname -m)" >&2; exit 1 ;;
esac

step() { printf '\n==> %s\n' "$1"; }

step "Rust formatting and tests"
cargo fmt --all -- --check
cargo test --workspace
cargo check --workspace --examples

step "Release Rust FFI and native host"
rustup target add "$RUST_TARGET"
cargo build -p anahtar-ffi --release --target "$RUST_TARGET"
cargo build -p anahtar-native-host --release

step "Localized user-facing copy"
python3 scripts/check-localizations.py

step "Swift release build and deterministic harnesses"
ANAHTAR_RUST_TARGET="$RUST_TARGET" swift build --package-path apps/anahtar-macos -c release
ANAHTAR_RUST_TARGET="$RUST_TARGET" swift build --package-path apps/anahtar-macos -c release --target AnahtarCredentialProvider
for harness in \
  AnahtarAutoFillContractHarness \
  AnahtarPasskeyBrokerStateHarness \
  AnahtarPasskeyIpcTransportHarness \
  AnahtarPasskeyApprovalLifecycleHarness \
  AnahtarGlobalShortcutHarness \
  AnahtarIdleLockHarness \
  AnahtarDiagnosticsHarness \
  AnahtarEntryDestinationHarness \
  AnahtarPasswordGeneratorHarness \
  AnahtarKeymapHarness \
  AnahtarCliInstallerHarness \
  AnahtarAgentIpcHarness; do
  ANAHTAR_RUST_TARGET="$RUST_TARGET" swift run --package-path apps/anahtar-macos "$harness"
done

step "Browser adapter, RP verifier, syntax, and manifest gates"
node --test \
  apps/anahtar-browser-extension/test/webauthn-proxy.test.js \
  apps/anahtar-browser-extension/test/https-rp/verifier.test.mjs
for source in \
  apps/anahtar-browser-extension/src/background.js \
  apps/anahtar-browser-extension/src/popup.js \
  apps/anahtar-browser-extension/src/webauthn-proxy.js \
  apps/anahtar-browser-extension/scripts/send-native-message.js \
  apps/anahtar-browser-extension/test/https-rp/server.mjs \
  apps/anahtar-browser-extension/test/https-rp/public/app.js; do
  node --check "$source"
done
for script in apps/anahtar-browser-extension/scripts/*.sh apps/anahtar-macos/scripts/check-credential-provider-bundle.sh scripts/install.sh; do
  bash -n "$script"
done
prepared="$(mktemp -d)"
trap 'rm -rf "$prepared"' EXIT
apps/anahtar-browser-extension/scripts/prepare-extension.sh --browser chrome --output "$prepared/chrome"
apps/anahtar-browser-extension/scripts/prepare-extension.sh --browser firefox --output "$prepared/firefox"
node - "$prepared/chrome/manifest.json" "$prepared/firefox/manifest.json" <<'NODE'
const fs = require("node:fs");
const [chromePath, firefoxPath] = process.argv.slice(2);
const chrome = JSON.parse(fs.readFileSync(chromePath));
const firefox = JSON.parse(fs.readFileSync(firefoxPath));
if (!chrome.permissions.includes("webAuthenticationProxy")) throw new Error("Chrome proxy permission missing");
if (firefox.permissions.includes("webAuthenticationProxy")) throw new Error("Firefox contains Chrome-only permission");
NODE

step "Unsigned release app"
apps/anahtar-macos/scripts/build-app.sh
APP="apps/anahtar-macos/build/Anahtar.app"
[[ -x "$APP/Contents/MacOS/Anahtar" ]]
"$APP/Contents/Helpers/anahtar" --version
if strings "$APP/Contents/MacOS/Anahtar" | grep 'ANAHTAR_.*_TIMEOUT_SECONDS' >/dev/null; then
  echo "Release app contains a debug timeout override hook." >&2
  exit 1
fi
if find "$APP" -type f \( -name '*.kdbx' -o -name '*.kdb' -o -name '*.key' -o -name '*.keyx' -o -name 'passkey-session.json' \) | grep . >/dev/null; then
  echo "Release app contains forbidden vault/session material." >&2
  exit 1
fi

printf '\nAlpha preflight passed: %s\n' "$APP"
