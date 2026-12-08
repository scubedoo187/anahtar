#!/usr/bin/env bash
set -euo pipefail

bundle="${1:-}"
if [[ -z "$bundle" || ! -d "$bundle" ]]; then
  echo "usage: $0 /path/to/AnahtarCredentialProvider.appex" >&2
  exit 2
fi

info="$bundle/Contents/Info.plist"
if [[ ! -f "$info" ]]; then
  echo "credential provider is missing Contents/Info.plist" >&2
  exit 1
fi

read_plist() {
  /usr/bin/plutil -extract "$1" raw -o - "$info" 2>/dev/null || true
}

assert_value() {
  local key="$1"
  local expected="$2"
  local actual
  actual="$(read_plist "$key")"
  if [[ "$actual" != "$expected" ]]; then
    echo "invalid $key: expected '$expected', got '${actual:-<missing>}'" >&2
    exit 1
  fi
}

assert_value 'NSExtension.NSExtensionPointIdentifier' 'com.apple.authentication-services-credential-provider-ui'
assert_value 'NSExtension.NSExtensionPrincipalClass' 'AnahtarCredentialProvider.AnahtarCredentialProviderViewController'
assert_value 'NSExtension.NSExtensionAttributes.ASCredentialProviderExtensionCapabilities.ProvidesPasswords' 'true'

binary="$bundle/Contents/MacOS/AnahtarCredentialProvider"
if [[ ! -x "$binary" ]]; then
  echo "credential provider is missing executable $binary" >&2
  exit 1
fi

if [[ -d "$bundle/Contents/_CodeSignature" ]]; then
  /usr/bin/codesign --verify --strict "$bundle"
  echo "Credential provider bundle: valid signed structure"
else
  echo "Credential provider bundle: valid development structure (unsigned)"
fi
