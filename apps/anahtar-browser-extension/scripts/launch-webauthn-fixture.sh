#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
EXTENSION_ID="ppcpcapmocedpjbcepkbngkmnplopgak"
PROFILE="${ANAHTAR_CHROME_PROFILE:-/tmp/anahtar-webauthn-chrome-profile}"
PREPARED_EXTENSION="${ANAHTAR_CHROME_EXTENSION:-/tmp/anahtar-webauthn-chrome-extension}"
FIXTURE="$ROOT/apps/anahtar-browser-extension/test/https-rp"
SPKI_FILE="$FIXTURE/generated/spki-hash.txt"
SERVER_LOG="/tmp/anahtar-webauthn-fixture-server.log"
SERVER_PID_FILE="/tmp/anahtar-webauthn-fixture-server.pid"
CHROME_PID_FILE="/tmp/anahtar-webauthn-chrome.pid"

if [[ ! -f "$SPKI_FILE" || ! -f "/tmp/anahtar-webauthn-fixture.json" ]]; then
  echo "Fixture is not prepared. Run scripts/prepare-webauthn-fixture.sh first." >&2
  exit 1
fi

CHROME_BIN="${ANAHTAR_CHROME_BIN:-}"
if [[ -z "$CHROME_BIN" ]]; then
  CHROME_BIN="$(find "$HOME/Library/Caches/ms-playwright" -type f -path '*chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing' -perm -111 2>/dev/null | sort | tail -1)"
fi
if [[ -z "$CHROME_BIN" || ! -x "$CHROME_BIN" ]]; then
  echo "Set ANAHTAR_CHROME_BIN to a Chrome for Testing executable." >&2
  exit 1
fi

for pid_file in "$SERVER_PID_FILE" "$CHROME_PID_FILE"; do
  if [[ -f "$pid_file" ]]; then
    old_pid="$(cat "$pid_file")"
    if kill -0 "$old_pid" 2>/dev/null; then
      kill "$old_pid" 2>/dev/null || true
      sleep 0.5
    fi
    rm -f "$pid_file"
  fi
done

cargo build --quiet -p anahtar-native-host --release
"$ROOT/apps/anahtar-browser-extension/scripts/prepare-extension.sh" \
  --browser chrome \
  --output "$PREPARED_EXTENSION"
rm -rf "$PROFILE"
mkdir -p "$PROFILE"
"$ROOT/apps/anahtar-browser-extension/scripts/install-native-host.sh" \
  --browser chrome-testing \
  --chrome-extension-id "$EXTENSION_ID" \
  --chrome-user-data-dir "$PROFILE"

ANAHTAR_FIXTURE_METADATA="/tmp/anahtar-webauthn-fixture.json" \
  node "$FIXTURE/server.mjs" >"$SERVER_LOG" 2>&1 &
echo $! > "$SERVER_PID_FILE"
sleep 0.5
if ! kill -0 "$(cat "$SERVER_PID_FILE")" 2>/dev/null; then
  cat "$SERVER_LOG" >&2
  exit 1
fi

SPKI_HASH="$(cat "$SPKI_FILE")"
"$CHROME_BIN" \
  --user-data-dir="$PROFILE" \
  --disable-extensions-except="$PREPARED_EXTENSION" \
  --load-extension="$PREPARED_EXTENSION" \
  --host-resolver-rules="MAP passkey.test 127.0.0.1" \
  --ignore-certificate-errors-spki-list="$SPKI_HASH" \
  --remote-debugging-port=9223 \
  --no-first-run \
  --no-default-browser-check \
  "chrome-extension://$EXTENSION_ID/src/popup.html" \
  "https://passkey.test:8443/" \
  >/tmp/anahtar-webauthn-chrome.log 2>&1 &
echo $! > "$CHROME_PID_FILE"

printf 'Chrome for Testing launched.\n'
printf '1. In the extension tab, enable the Chrome passkey proxy.\n'
printf '2. In the RP tab, request an Anahtar assertion.\n'
printf '3. Approve only after checking Anahtar shows RP %s.\n' "passkey.test"
printf 'Logs: %s and /tmp/anahtar-webauthn-chrome.log\n' "$SERVER_LOG"
