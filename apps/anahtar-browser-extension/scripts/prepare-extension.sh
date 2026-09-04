#!/usr/bin/env bash
# Create a browser-specific unpacked extension directory without changing the
# Firefox-compatible source manifest in place.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BROWSER=""
OUTPUT=""

usage() {
  cat <<'EOF'
Usage: prepare-extension.sh --browser chrome|firefox --output DIR

Creates an unpacked extension directory. The Chrome variant adds the
webAuthenticationProxy permission; the Firefox variant retains the development
smoke manifest without Chrome-only permissions.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --browser) BROWSER="${2:-}"; shift 2 ;;
    --output) OUTPUT="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ "$BROWSER" != "chrome" && "$BROWSER" != "firefox" ]]; then
  echo "--browser must be chrome or firefox" >&2
  exit 2
fi
if [[ -z "$OUTPUT" ]]; then
  echo "--output is required" >&2
  exit 2
fi

rm -rf "$OUTPUT"
mkdir -p "$OUTPUT"
cp -R "$ROOT/src" "$OUTPUT/src"
cp -R "$ROOT/_locales" "$OUTPUT/_locales"

node - "$ROOT/manifest.json" "$OUTPUT/manifest.json" "$BROWSER" <<'NODE'
const fs = require("node:fs");
const [source, destination, browser] = process.argv.slice(2);
const manifest = JSON.parse(fs.readFileSync(source, "utf8"));
if (browser === "chrome") {
  manifest.permissions = [...new Set([...(manifest.permissions ?? []), "webAuthenticationProxy"])];
}
fs.writeFileSync(destination, `${JSON.stringify(manifest, null, 2)}\n`);
NODE

echo "Prepared $BROWSER extension at $OUTPUT"
