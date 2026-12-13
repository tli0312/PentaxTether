#!/bin/bash
# make-release-dmg.sh — build PentaxTether and Tether Viewer and put both in one DMG.
#
# Usage:  scripts/make-release-dmg.sh
# Output: build/PentaxTether-<version>-mac.dmg
#
# The DMG holds both apps, an Applications shortcut to drag them onto, and
# "Read Me First.txt" with the steps for opening unsigned apps.
#
# Environment (all optional):
#   SKIP_BUILD=1    package the apps already in tether/build and viewer/build
#   SIGN_IDENTITY   "Developer ID Application: Your Name (TEAMID)"; signs both
#                   apps (via their build-app.sh) and the DMG
#   NOTARY_PROFILE  notarytool keychain profile; when set, the DMG is sent to
#                   Apple for notarization and the ticket is stapled to it.
#                   Create one with:
#                   xcrun notarytool store-credentials NAME --apple-id YOU --team-id TEAMID

set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"

TETHER_APP="$ROOT/tether/build/PentaxTether.app"
VIEWER_APP="$ROOT/viewer/build/Tether Viewer.app"

if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
    echo "==> Building PentaxTether"
    (cd tether && chmod +x scripts/*.sh && scripts/build-app.sh)
    echo "==> Building Tether Viewer"
    (cd viewer && chmod +x scripts/*.sh && scripts/build-app.sh)
fi
for app in "$TETHER_APP" "$VIEWER_APP"; do
    [[ -d "$app" ]] || { echo "error: $app not found" >&2; exit 1; }
done

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$TETHER_APP/Contents/Info.plist")"
VIEWER_VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$VIEWER_APP/Contents/Info.plist")"
mkdir -p build
DMG="build/PentaxTether-$VERSION-mac.dmg"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/pentaxtether-release.XXXXXX")"
cleanup() { [[ -n "$STAGE" && -d "$STAGE" ]] && rm -rf -- "$STAGE"; }
trap cleanup EXIT

echo "==> Staging"
ditto "$TETHER_APP" "$STAGE/PentaxTether.app"
ditto "$VIEWER_APP" "$STAGE/Tether Viewer.app"
ln -s /Applications "$STAGE/Applications"

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    cat > "$STAGE/Read Me First.txt" <<TXT
PentaxTether $VERSION and Tether Viewer $VIEWER_VERSION

1. Drag both apps onto the Applications folder.
2. Open Tether Viewer, then PentaxTether, and connect your camera by USB.

Full instructions: see the README on the project's GitHub page.
TXT
else
    cat > "$STAGE/Read Me First.txt" <<TXT
PentaxTether $VERSION and Tether Viewer $VIEWER_VERSION
For Macs with Apple silicon (M1 or later), macOS 14 Sonoma or later.

INSTALL
1. Drag both apps onto the Applications folder.

FIRST LAUNCH (once per app)
These apps are not signed by Apple, so macOS blocks them the first time.
1. Open the app from Applications. macOS says it can't be opened. Click Done.
2. Open System Settings > Privacy & Security and scroll down.
3. Next to the message about the app, click Open Anyway, then confirm.
Do this for PentaxTether and for Tether Viewer. After that they open normally.

Or, in Terminal, run this once instead:
xattr -dr com.apple.quarantine /Applications/PentaxTether.app "/Applications/Tether Viewer.app"

USE
1. Quit Image Capture, Photos, Lightroom and PentaxWifi.
2. Open Tether Viewer, then PentaxTether, and connect your camera by USB.
PentaxTether saves each photo to the folder Tether Viewer watches.

Full instructions: see the README on the project's GitHub page.
TXT
fi

echo "==> Creating $DMG"
rm -f "$DMG"
hdiutil create -volname "PentaxTether $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    echo "==> Signing the DMG"
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
fi

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    [[ -n "${SIGN_IDENTITY:-}" ]] || { echo "error: notarization needs SIGN_IDENTITY too" >&2; exit 1; }
    echo "==> Notarizing (this waits for Apple)"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
fi

echo "==> Done: $DMG"
shasum -a 256 "$DMG"
