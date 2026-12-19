#!/usr/bin/env bash
# Builds the release app into swift/dist/Claude Sessions.app (the version comes from Resources/Info.plist) and signs it ad hoc.
#
#   scripts/make-app.sh
#
# Environment:
#   SCRATCH_PATH  build directory for swift build (default: swift/.build)
#
# The app bundle holds the menu bar app and a copy of cs-report at
# Contents/Resources/bin/cs-report, the path the installed hooks run.
set -euo pipefail

PKG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRATCH="${SCRATCH_PATH:-$PKG_DIR/.build}"
DIST="$PKG_DIR/dist"
APP="$DIST/Claude Sessions.app"
PLIST_SRC="$PKG_DIR/Resources/Info.plist"
PLIST_BUDDY=/usr/libexec/PlistBuddy

VERSION="$("$PLIST_BUDDY" -c "Print :CFBundleShortVersionString" "$PLIST_SRC")"
ICON_SRC="$PKG_DIR/Resources/icon.png"

cd "$PKG_DIR"
echo "==> swift build -c release ($SCRATCH)"
swift build -c release --scratch-path "$SCRATCH" --product ClaudeSessions
swift build -c release --scratch-path "$SCRATCH" --product cs-report
BIN_DIR="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)"

echo "==> assembling $APP"
# Start from nothing, so re-running gives the same bundle.
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bin"
cp -f "$BIN_DIR/ClaudeSessions" "$APP/Contents/MacOS/ClaudeSessions"
cp -f "$BIN_DIR/cs-report" "$APP/Contents/Resources/bin/cs-report"
chmod 755 "$APP/Contents/MacOS/ClaudeSessions" "$APP/Contents/Resources/bin/cs-report"
cp -f "$PLIST_SRC" "$APP/Contents/Info.plist"
"$PLIST_BUDDY" -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
"$PLIST_BUDDY" -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# The app icon: icon.png (1024 px) at every size iconutil wants.
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$ICON_SRC" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z "$((size * 2))" "$((size * 2))" "$ICON_SRC" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

echo "==> ad hoc codesign"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "==> built $APP ($VERSION)"
