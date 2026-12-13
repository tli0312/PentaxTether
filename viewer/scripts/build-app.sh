#!/bin/bash
# build-app.sh — build "Tether Viewer.app" natively for Apple silicon.
#
# Usage:  scripts/build-app.sh
#
# Needs Xcode or the Xcode Command Line Tools (Swift 5.9 or newer).
# Output: build/Tether Viewer.app
#
# Environment (all optional):
#   SIGN_IDENTITY   "Developer ID Application: Your Name (TEAMID)" to sign for
#                   distribution. Without it the app gets an ad-hoc signature,
#                   which is all Apple silicon needs to run it on this Mac.
#   ARCHS           default "arm64". "arm64 x86_64" makes a universal app
#                   (that needs full Xcode, not only the Command Line Tools).

set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Tether Viewer"
EXECUTABLE="TetherViewer"
ARCHS="${ARCHS:-arm64}"
OUT="build"
APP="$OUT/$APP_NAME.app"

if ! command -v swift >/dev/null 2>&1; then
    echo "error: swift not found. Install Xcode, or the Command Line Tools with: xcode-select --install" >&2
    exit 1
fi

arch_flags=()
for arch in $ARCHS; do arch_flags+=(--arch "$arch"); done

echo "==> Building $EXECUTABLE ($ARCHS, release)"
swift build -c release "${arch_flags[@]}"
BIN_DIR="$(swift build -c release "${arch_flags[@]}" --show-bin-path)"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$EXECUTABLE" "$APP/Contents/MacOS/$EXECUTABLE"
cp Resources/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# App icon, drawn by a small Swift script. Optional: without it the app has the default icon.
if [[ ! -f "$OUT/AppIcon.icns" ]]; then
    echo "==> Drawing the app icon"
    rm -rf "$OUT/AppIcon.iconset"
    if swift scripts/make-icon.swift "$OUT/AppIcon.iconset" \
        && iconutil -c icns "$OUT/AppIcon.iconset" -o "$OUT/AppIcon.icns"; then
        :
    else
        echo "warning: icon not made; the app will use the default icon" >&2
    fi
fi
if [[ -f "$OUT/AppIcon.icns" ]]; then
    cp "$OUT/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

echo "==> Signing"
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    # Hardened runtime + secure timestamp: required for notarization.
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
else
    # Ad-hoc signature: runs on this Mac; other Macs will warn (see README).
    codesign --force --sign - "$APP"
fi
codesign --verify --strict "$APP"

echo "==> Done: $APP ($(lipo -archs "$APP/Contents/MacOS/$EXECUTABLE"))"
