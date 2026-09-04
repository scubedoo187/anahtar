#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

scripts/alpha-preflight.sh

VERSION="$(awk '
  /^\[workspace\.package\]$/ { in_package = 1; next }
  in_package && /^version = / {
    gsub(/^[^\"]*\"|\".*$/, "", $0)
    print $0
    exit
  }
' Cargo.toml)"
if [[ -z "$VERSION" ]]; then
  echo "Could not read workspace version from Cargo.toml." >&2
  exit 1
fi
ARCH="$(uname -m)"
OUTPUT="$ROOT/dist/anahtar-closed-alpha-$VERSION-$ARCH"
rm -rf "$OUTPUT"
mkdir -p "$OUTPUT"
cp -R apps/anahtar-macos/build/Anahtar.app "$OUTPUT/Anahtar.app"
cp docs/closed-alpha-introduction.html "$OUTPUT/START-HERE.html"
cp docs/closed-alpha-tester-guide.md "$OUTPUT/TESTING-GUIDE.md"
python3 - "$OUTPUT/START-HERE.html" "$VERSION" "$ARCH" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
version = sys.argv[2]
architecture = sys.argv[3]
architecture_label_en = {
    "arm64": "an Apple M-series chip",
    "x86_64": "an Intel processor",
}.get(architecture, architecture)
architecture_label_ko = {
    "arm64": "Apple M 시리즈 칩",
    "x86_64": "Intel 프로세서",
}.get(architecture, architecture)
text = path.read_text()
text = text.replace("__VERSION__", version)
text = text.replace("__ARCH_EN__", architecture_label_en)
text = text.replace("__ARCH_KO__", architecture_label_ko)
path.write_text(text)
PY
if grep -E '__VERSION__|__ARCH_(EN|KO)__' "$OUTPUT/START-HERE.html" >/dev/null; then
  echo "START-HERE.html contains an unresolved build placeholder." >&2
  exit 1
fi
cat > "$OUTPUT/UNSIGNED-CLOSED-ALPHA.txt" <<'EOF'
UNSIGNED CLOSED ALPHA

Open START-HERE.html before using Anahtar.
This artifact is not signed, notarized, or suitable for public distribution.
Use only copied test vaults and remove the artifact when testing is complete.
EOF

SOURCE_EPOCH="${SOURCE_DATE_EPOCH:-$(date +%s)}"
export ROOT OUTPUT VERSION ARCH SOURCE_EPOCH
python3 - <<'PY'
import datetime
import hashlib
import json
import os
import pathlib
import platform
import subprocess

root = pathlib.Path(os.environ['ROOT'])
output = pathlib.Path(os.environ['OUTPUT'])
revision = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True).strip()
dirty = bool(subprocess.check_output(['git', 'status', '--porcelain'], cwd=root, text=True).strip())
timestamp = datetime.datetime.fromtimestamp(
    int(os.environ['SOURCE_EPOCH']), datetime.timezone.utc
).isoformat().replace('+00:00', 'Z')
payload_paths = [
    path for path in sorted(output.rglob('*'))
    if path.is_file() and not path.name.startswith('artifact-')
]
payload_checksums = ''.join(
    f"{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.relative_to(output).as_posix()}\n"
    for path in payload_paths
)
payload_path = output / 'artifact-files.sha256'
payload_path.write_text(payload_checksums)
payload_list_digest = hashlib.sha256(payload_path.read_bytes()).hexdigest()
(output / 'artifact-files.sha256.sha256').write_text(
    f'{payload_list_digest}  artifact-files.sha256\n'
)

files = []
for path in sorted(output.rglob('*')):
    if not path.is_file() or path.name in {'artifact-manifest.json', 'artifact-manifest.sha256'}:
        continue
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    files.append({
        'path': path.relative_to(output).as_posix(),
        'sha256': digest,
        'sizeBytes': path.stat().st_size,
    })
manifest = {
    'schemaVersion': 1,
    'label': 'UNSIGNED CLOSED ALPHA',
    'version': os.environ['VERSION'],
    'gitRevision': revision,
    'dirtyWorktree': dirty,
    'buildTimestampUtc': timestamp,
    'architecture': os.environ['ARCH'],
    'platform': platform.platform(),
    'files': files,
}
manifest_path = output / 'artifact-manifest.json'
manifest_path.write_text(json.dumps(manifest, indent=2, sort_keys=True) + '\n')
manifest_digest = hashlib.sha256(manifest_path.read_bytes()).hexdigest()
(output / 'artifact-manifest.sha256').write_text(f'{manifest_digest}  artifact-manifest.json\n')
PY

if find "$OUTPUT" -type f \( -name '*.kdbx' -o -name '*.kdb' -o -name '*.key' -o -name '*.keyx' -o -name 'passkey-session.json' \) | grep . >/dev/null; then
  echo "Artifact contains forbidden vault/session material." >&2
  rm -rf "$OUTPUT"
  exit 1
fi

(
  cd "$OUTPUT"
  shasum -a 256 -c artifact-files.sha256.sha256
  shasum -a 256 -c artifact-files.sha256
  shasum -a 256 -c artifact-manifest.sha256
)
printf 'Built unsigned closed-alpha artifact: %s\n' "$OUTPUT"
printf 'Artifact verification code (send separately to testers): '
awk '{print $1}' "$OUTPUT/artifact-files.sha256.sha256"
printf 'Manifest checksum: '
cat "$OUTPUT/artifact-manifest.sha256"
