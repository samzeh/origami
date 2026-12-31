#!/bin/bash
# Wraps the OrigamiClose binary into a real .app bundle. macOS grants Accessibility
# per bundled app identity, so the event tap needs this rather than a bare binary.
set -euo pipefail

CONFIG="${1:-debug}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# release.sh sets these; on their own they give a quick build for this Mac.
APP="${APP_PATH:-$ROOT/Origami Close.app}"
VERSION="${VERSION:-0.1}"
ARCHS="${ARCHS:-$(uname -m)}"
BUNDLE_ID="com.samzehuang.OrigamiClose"

cd "$ROOT"
BUILD=(swift build -c "$CONFIG" --product OrigamiClose)
for arch in $ARCHS; do BUILD+=(--arch "$arch"); done
"${BUILD[@]}"
BINARY="$("${BUILD[@]}" --show-bin-path)/OrigamiClose"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/OrigamiClose"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>OrigamiClose</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleName</key><string>Origami Close</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

# Sign with a real identity when one exists. An ad-hoc signature changes on every
# rebuild, which silently invalidates the Accessibility grant each time.
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '$1 == "1)" {print $2}')}"
if [ -n "$IDENTITY" ] && [ "$IDENTITY" != "-" ]; then
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
    echo "Signed with: $IDENTITY"
else
    codesign --force --sign - "$APP"
    echo "Ad-hoc signed (grant will need re-approving after each rebuild)"
fi

echo "Built: $APP"
