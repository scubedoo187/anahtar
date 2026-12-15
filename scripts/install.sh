#!/usr/bin/env bash
# Install Anahtar.app and link the bundled `anahtar` command (plan D2, D3, D5).
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/install.sh [APP] [--app-dir DIR] [--prefix DIR] [--no-cli] [--yes]

  APP            Anahtar.app to install (default: newest dist/anahtar-closed-alpha-*/Anahtar.app)
  --app-dir DIR  Install the app into DIR (default: /Applications)
  --prefix DIR   Link the anahtar command into DIR instead of /usr/local/bin or ~/.local/bin
  --no-cli       Install the app only
  --yes          Quit a running copy of the installed app without asking
EOF
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE=""
APP_DIR="/Applications"
PREFIX=""
LINK_CLI=1
ASSUME_YES=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app-dir) APP_DIR="${2:?--app-dir needs a directory}"; shift 2 ;;
    --prefix) PREFIX="${2:?--prefix needs a directory}"; shift 2 ;;
    --no-cli) LINK_CLI=0; shift ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    *) SOURCE="$1"; shift ;;
  esac
done

if [[ -z "$SOURCE" ]]; then
  # shellcheck disable=SC2012 # names are build-generated; newest by mtime
  SOURCE="$(ls -td "$ROOT"/dist/anahtar-closed-alpha-*/Anahtar.app 2>/dev/null | head -n 1 || true)"
  if [[ -z "$SOURCE" ]]; then
    echo "No Anahtar.app found in dist/. Build one with scripts/build-alpha.sh or pass its path." >&2
    exit 1
  fi
fi
SOURCE="${SOURCE%/}"
if [[ ! -x "$SOURCE/Contents/MacOS/Anahtar" ]]; then
  echo "Not an Anahtar app: $SOURCE" >&2
  exit 1
fi

# Writable now, or creatable under a writable existing ancestor.
can_write() {
  local dir="$1"
  while [[ ! -e "$dir" ]]; do dir="$(dirname "$dir")"; done
  [[ -w "$dir" ]]
}

confirm() {
  [[ "$ASSUME_YES" == 1 ]] && return 0
  [[ -t 0 ]] || return 1
  local answer
  read -r -p "$1 [y/N] " answer
  [[ "$answer" == [yY]* ]]
}

DEST="$APP_DIR/Anahtar.app"
if [[ "$(cd "$SOURCE" && pwd -P)" == "$( (cd "$DEST" 2>/dev/null && pwd -P) || true)" ]]; then
  echo "Source and destination are the same app: $DEST" >&2
  exit 1
fi

# Only a copy running from DEST is quit, and only after confirmation.
running_pids() {
  ps -axo pid=,command= | awk -v exe="$DEST/Contents/MacOS/Anahtar" \
    '{ pid = $1; sub(/^ *[0-9]+ /, ""); if (index($0, exe) == 1) print pid }'
}
pids="$(running_pids)"
if [[ -n "$pids" ]]; then
  if ! confirm "Anahtar is running from $DEST. Quit it to update?"; then
    echo "Quit Anahtar first, or run again with --yes." >&2
    exit 1
  fi
  # shellcheck disable=SC2086 # one pid per word
  kill $pids
  for _ in {1..50}; do
    [[ -z "$(running_pids)" ]] && break
    sleep 0.1
  done
  if [[ -n "$(running_pids)" ]]; then
    echo "Anahtar did not quit. Quit it and run this again." >&2
    exit 1
  fi
fi

as_needed() { if can_write "$APP_DIR"; then "$@"; else sudo "$@"; fi; }
can_write "$APP_DIR" || echo "Copying into $APP_DIR needs your administrator password (sudo)."
as_needed mkdir -p "$APP_DIR"
as_needed rm -rf "$DEST"
as_needed ditto "$SOURCE" "$DEST"
echo "Installed $DEST"

[[ "$LINK_CLI" == 1 ]] || exit 0

CLI="$DEST/Contents/Helpers/anahtar"
if [[ ! -x "$CLI" ]]; then
  echo "This app has no bundled anahtar command; skipping the command link." >&2
  exit 0
fi

# 0 linked · 1 not writable / sudo refused · 3 an unrelated file is in the way (D3)
link_into() {
  local dir="$1" use_sudo="$2" link="$1/anahtar"
  if [[ -e "$link" || -L "$link" ]]; then
    if [[ ! -L "$link" || "$(readlink "$link")" != *.app/Contents/Helpers/anahtar ]]; then
      echo "$link already belongs to another program; Anahtar won't replace it." >&2
      return 3
    fi
  fi
  if can_write "$dir"; then
    mkdir -p "$dir" && ln -sfn "$CLI" "$link"
  elif [[ "$use_sudo" == 1 && -t 0 ]]; then
    echo "Linking the anahtar command into $dir needs your administrator password (sudo)."
    sudo mkdir -p "$dir" && sudo ln -sfn "$CLI" "$link"
  else
    return 1
  fi
}

on_path() {
  local dir
  dir="$(cd "$1" && pwd -P)"
  local entry
  IFS=: read -r -a entries <<<"$PATH"
  for entry in "${entries[@]}"; do
    [[ -d "$entry" && "$(cd "$entry" && pwd -P)" == "$dir" ]] && return 0
  done
  return 1
}

finish_link() {
  echo "Linked $1/anahtar -> $CLI"
  if ! on_path "$1"; then
    echo "$1 is not on your PATH. Add this line to your shell settings, then open a new Terminal window:"
    case "${SHELL:-}" in
      */fish) echo "  fish_add_path $1" ;;
      *) echo "  export PATH=\"$1:\$PATH\"" ;;
    esac
  fi
}

if [[ -n "$PREFIX" ]]; then
  link_into "$PREFIX" 1 || { echo "Could not link the anahtar command into $PREFIX." >&2; exit 1; }
  finish_link "$PREFIX"
  exit 0
fi

SYSTEM_BIN="${ANAHTAR_SYSTEM_BIN_DIR:-/usr/local/bin}" # override only for tests
status=0
link_into "$SYSTEM_BIN" 1 || status=$?
if [[ "$status" == 0 ]]; then
  finish_link "$SYSTEM_BIN"
  exit 0
fi
[[ "$status" == 3 ]] && exit 1
link_into "$HOME/.local/bin" 0 || { echo "Could not link the anahtar command." >&2; exit 1; }
finish_link "$HOME/.local/bin"
