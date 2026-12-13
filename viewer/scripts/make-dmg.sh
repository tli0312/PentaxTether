#!/bin/bash
# make-dmg.sh — build the app and package it as a drag-to-Applications DMG.
#
# Usage:  scripts/make-dmg.sh
# Output: build/TetherViewer-<version>.dmg
#
# Environment (all optional):
#   SKIP_BUILD=1    package the existing build/Tether Viewer.app without rebuilding
#   SIGN_IDENTITY   Developer ID identity; signs the app (via build-app.sh) and the DMG
#   NOTARY_PROFILE  name of a notarytool keychain profile; when set, the DMG is sent
#                   to Apple for notarization and the ticket is stapled to it.
#                   Create one with:
#                   xcrun notarytool store-credentials NAME --apple-id YOU --team-id TEAMID

set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Tether Viewer"
APP="build/$APP_NAME.app"

if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
    scripts/build-app.sh
fi
[[ -d "$APP" ]] || { echo "error: $APP not found; run scripts/build-app.sh first" >&2; exit 1; }

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")"
DMG="build/TetherViewer-$VERSION.dmg"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/tetherviewer-dmg.XXXXXX")"
cleanup() { [[ -n "$STAGE" && -d "$STAGE" ]] && rm -rf -- "$STAGE"; }
trap cleanup EXIT

echo "==> Staging"
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"

echo "==> Creating $DMG"
rm -f "$DMG"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null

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
