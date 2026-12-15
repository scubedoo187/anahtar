#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
APP_DIR="$ROOT/apps/anahtar-macos"
BUNDLE_DIR="$APP_DIR/build/Anahtar.app"
EXECUTABLE="$APP_DIR/.build/release/Anahtar"
RESOURCE_BUNDLE="$APP_DIR/.build/release/AnahtarMac_AnahtarMac.bundle"

case "$(uname -m)" in
  arm64) RUST_TARGET="${ANAHTAR_RUST_TARGET:-aarch64-apple-darwin}" ;;
  x86_64) RUST_TARGET="${ANAHTAR_RUST_TARGET:-x86_64-apple-darwin}" ;;
  *) echo "Unsupported macOS architecture: $(uname -m)" >&2; exit 1 ;;
esac

cd "$ROOT"
rustup target add "$RUST_TARGET"
cargo build -p anahtar-ffi --release --target "$RUST_TARGET"
cargo build -p anahtar-cli --release --target "$RUST_TARGET"
ANAHTAR_RUST_TARGET="$RUST_TARGET" swift build --package-path "$APP_DIR" -c release

rm -rf "$BUNDLE_DIR"
mkdir -p "$BUNDLE_DIR/Contents/MacOS" "$BUNDLE_DIR/Contents/Resources" "$BUNDLE_DIR/Contents/Helpers"
cp "$EXECUTABLE" "$BUNDLE_DIR/Contents/MacOS/Anahtar"
install -m 755 "$ROOT/target/$RUST_TARGET/release/anahtar" "$BUNDLE_DIR/Contents/Helpers/anahtar"
if [[ ! -d "$RESOURCE_BUNDLE" ]]; then
  echo "Missing localization resource bundle: $RESOURCE_BUNDLE" >&2
  exit 1
fi
cp -R "$RESOURCE_BUNDLE" "$BUNDLE_DIR/Contents/Resources/"
cp "$APP_DIR/Assets/AppIcon.icns" "$BUNDLE_DIR/Contents/Resources/AppIcon.icns"
cat > "$BUNDLE_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>Anahtar</string>
  <key>CFBundleIdentifier</key>
  <string>com.anahtar.native-alpha</string>
  <key>CFBundleName</key>
  <string>Anahtar</string>
  <key>CFBundleDisplayName</key>
  <string>Anahtar</string>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleLocalizations</key>
  <array>
    <string>en</string>
    <string>ko</string>
  </array>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>0.1.0</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

echo "Built $BUNDLE_DIR"
