#!/usr/bin/env bash
set -euo pipefail

for pid_file in /tmp/anahtar-webauthn-chrome.pid /tmp/anahtar-webauthn-fixture-server.pid; do
  if [[ -f "$pid_file" ]]; then
    pid="$(cat "$pid_file")"
    if kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
    fi
    rm -f "$pid_file"
  fi
done
