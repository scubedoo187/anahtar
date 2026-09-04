#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
EXT_DIR="$ROOT/apps/anahtar-browser-extension"
HOST_PATH="$ROOT/target/release/anahtar-native-host"
BROWSER="both"
CHROME_EXTENSION_ID=""
CHROME_USER_DATA_DIR=""

usage() {
  cat <<'USAGE'
Usage: install-native-host.sh [--browser chrome|chromium|chrome-testing|firefox|both] [--chrome-extension-id ID] [--host-path PATH] [--chrome-user-data-dir DIR]

Examples:
  cargo build -p anahtar-native-host --release
  apps/anahtar-browser-extension/scripts/install-native-host.sh --browser firefox
  apps/anahtar-browser-extension/scripts/install-native-host.sh --browser chrome --chrome-extension-id abcdef...
  apps/anahtar-browser-extension/scripts/install-native-host.sh --browser chrome-testing --chrome-extension-id abcdef... --chrome-user-data-dir /tmp/anahtar-profile

Chrome/Chromium native messaging manifests require the unpacked extension ID.
Firefox uses the development extension id from manifest.json: anahtar-passkey-dev@example.local.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --browser)
      BROWSER="${2:?missing browser}"
      shift 2
      ;;
    --chrome-extension-id)
      CHROME_EXTENSION_ID="${2:?missing extension id}"
      shift 2
      ;;
    --host-path)
      HOST_PATH="${2:?missing host path}"
      shift 2
      ;;
    --chrome-user-data-dir)
      CHROME_USER_DATA_DIR="${2:?missing Chrome user data directory}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ ! -x "$HOST_PATH" ]]; then
  echo "Native host binary is missing or not executable: $HOST_PATH" >&2
  echo "Run: cargo build -p anahtar-native-host --release" >&2
  exit 1
fi

install_chrome() {
  local dir="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
  local out="$dir/com.anahtar.passkey.json"
  if [[ -z "$CHROME_EXTENSION_ID" ]]; then
    echo "--chrome-extension-id is required for Chrome" >&2
    exit 1
  fi
  mkdir -p "$dir"
  sed \
    -e "s#__HOST_PATH__#$HOST_PATH#g" \
    -e "s#__CHROME_EXTENSION_ID__#$CHROME_EXTENSION_ID#g" \
    "$EXT_DIR/native-host/com.anahtar.passkey.chrome.json.template" > "$out"
  echo "Installed Chrome native host manifest: $out"
}

install_chromium() {
  local dir="$HOME/Library/Application Support/Chromium/NativeMessagingHosts"
  local out="$dir/com.anahtar.passkey.json"
  if [[ -z "$CHROME_EXTENSION_ID" ]]; then
    echo "--chrome-extension-id is required for Chromium" >&2
    exit 1
  fi
  mkdir -p "$dir"
  sed \
    -e "s#__HOST_PATH__#$HOST_PATH#g" \
    -e "s#__CHROME_EXTENSION_ID__#$CHROME_EXTENSION_ID#g" \
    "$EXT_DIR/native-host/com.anahtar.passkey.chrome.json.template" > "$out"
  echo "Installed Chromium native host manifest: $out"
}

install_chrome_testing() {
  local dir
  local out
  if [[ -z "$CHROME_EXTENSION_ID" || -z "$CHROME_USER_DATA_DIR" ]]; then
    echo "--chrome-extension-id and --chrome-user-data-dir are required for Chrome for Testing" >&2
    exit 1
  fi
  dir="$CHROME_USER_DATA_DIR/NativeMessagingHosts"
  out="$dir/com.anahtar.passkey.json"
  mkdir -p "$dir"
  sed \
    -e "s#__HOST_PATH__#$HOST_PATH#g" \
    -e "s#__CHROME_EXTENSION_ID__#$CHROME_EXTENSION_ID#g" \
    "$EXT_DIR/native-host/com.anahtar.passkey.chrome.json.template" > "$out"
  echo "Installed Chrome for Testing native host manifest: $out"
}

install_firefox() {
  local dir="$HOME/Library/Application Support/Mozilla/NativeMessagingHosts"
  local out="$dir/com.anahtar.passkey.json"
  mkdir -p "$dir"
  sed -e "s#__HOST_PATH__#$HOST_PATH#g" \
    "$EXT_DIR/native-host/com.anahtar.passkey.firefox.json.template" > "$out"
  echo "Installed Firefox native host manifest: $out"
}

case "$BROWSER" in
  chrome)
    install_chrome
    ;;
  chromium)
    install_chromium
    ;;
  chrome-testing)
    install_chrome_testing
    ;;
  firefox)
    install_firefox
    ;;
  both)
    install_firefox
    install_chrome
    ;;
  *)
    echo "Unsupported browser: $BROWSER" >&2
    usage >&2
    exit 2
    ;;
esac
