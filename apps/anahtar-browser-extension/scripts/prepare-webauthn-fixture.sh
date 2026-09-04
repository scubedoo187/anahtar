#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
FIXTURE="$ROOT/apps/anahtar-browser-extension/test/https-rp"
VAULT="${ANAHTAR_FIXTURE_VAULT:-/tmp/anahtar-webauthn-fixture.kdbx}"
METADATA="${ANAHTAR_FIXTURE_METADATA:-/tmp/anahtar-webauthn-fixture.json}"
CERT="$FIXTURE/generated/certificate.pem"
KEY="$FIXTURE/generated/private-key.pem"

cargo run --quiet -p anahtar-core --example generate_webauthn_fixture_vault -- "$VAULT" "$METADATA"

rm -f "$CERT" "$KEY"
openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 2 \
  -keyout "$KEY" \
  -out "$CERT" \
  -subj "/CN=passkey.test" \
  -addext "subjectAltName=DNS:passkey.test" \
  >/dev/null 2>&1
chmod 600 "$KEY"

SPKI_HASH="$({ openssl x509 -in "$CERT" -pubkey -noout \
  | openssl pkey -pubin -outform der \
  | openssl dgst -sha256 -binary \
  | openssl base64; } | tr -d '\n')"
printf '%s\n' "$SPKI_HASH" > "$FIXTURE/generated/spki-hash.txt"

printf 'Fixture vault: %s\n' "$VAULT"
printf 'Fixture metadata (public only): %s\n' "$METADATA"
printf 'Fixture password: testpass\n'
printf 'Certificate SPKI pin: %s\n' "$SPKI_HASH"
