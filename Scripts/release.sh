#!/bin/bash
# Builds the download for other people: a .dmg for Apple Silicon and Intel, signed and
# checked by Apple so it opens without a warning. It uploads the .dmg to Apple's notary
# service, but publishes nothing.
#
#   ./Scripts/release.sh 1.0              the real thing
#   ./Scripts/release.sh 1.0 --unsigned   try the packaging without an Apple account
#
# Needs, once: a "Developer ID Application" certificate, and a saved notary login:
#   xcrun notarytool store-credentials origami
set -euo pipefail

VERSION="${1:-}"
MODE="${2:-}"
if ! [[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || [[ -n "$MODE" && "$MODE" != "--unsigned" ]]; then
    echo "Usage: $0 <version, like 1.0> [--unsigned]" >&2
    exit 1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="${NOTARY_PROFILE:-origami}"
DMG="$ROOT/dist/Origami.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

if [ "$MODE" = "--unsigned" ]; then
    IDENTITY="-"
else
    # Only this kind of certificate works for apps downloaded outside the App Store.
    IDENTITY="$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')"
    if [ -z "$IDENTITY" ]; then
        echo "No \"Developer ID Application\" certificate on this Mac." >&2
        echo "Make one in Xcode > Settings > Accounts > Manage Certificates." >&2
        exit 1
    fi
    if ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
        echo "Could not log in to Apple's notary service. Save the login with:" >&2
        echo "  xcrun notarytool store-credentials $PROFILE" >&2
        exit 1
    fi
fi

APP_PATH="$STAGE/Origami.app" VERSION="$VERSION" ARCHS="arm64 x86_64" \
    CODESIGN_IDENTITY="$IDENTITY" "$ROOT/Scripts/make-app.sh" release
codesign --verify --strict "$STAGE/Origami.app"

# People drag the app onto the folder in the background picture, which has an alias over it.
swift "$ROOT/Scripts/dmg-folder.swift" "$STAGE"

# How the window looks when it opens. Finder keeps that in .DS_Store: the background, the size
# and where the icons go. It finds the background by the names used here, the disk's included.
mkdir "$STAGE/.background"
cp "$ROOT/Resources/dmg/background.tiff" "$STAGE/.background/background.tiff"
cp "$ROOT/Resources/dmg/layout.DS_Store" "$STAGE/.DS_Store"
mkdir -p "$ROOT/dist"
hdiutil create -volname "Install Origami" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov -quiet "$DMG"

if [ "$MODE" = "--unsigned" ]; then
    echo "Unsigned test build, not for sharing: $DMG"
    exit 0
fi

codesign --sign "$IDENTITY" --timestamp "$DMG"
echo "Sending it to Apple to check. This usually takes a few minutes."
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
# Fails if Apple did not approve it.
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature --verbose "$DMG"
echo "Ready to share: $DMG"
