#!/bin/bash
# build-app.sh — build "Tether Viewer.app" for Apple silicon, or as a universal
# app for Apple silicon and Intel Macs.
#
# Usage:  scripts/build-app.sh                          (Apple silicon)
#         ARCHS="arm64 x86_64" scripts/build-app.sh     (universal)
#
# Needs Xcode or the Xcode Command Line Tools (Swift 5.9 or newer).
# Output: build/Tether Viewer.app
#
# Environment (all optional):
#   SIGN_IDENTITY   "Developer ID Application: Your Name (TEAMID)" to sign for
#                   distribution. Without it the app gets an ad-hoc signature,
#                   which is all Apple silicon needs to run it on this Mac.
#   ARCHS           default "arm64". "arm64 x86_64" makes a universal app.
#                   That needs full Xcode, not only the Command Line Tools;
#                   if the Command Line Tools are selected and Xcode is in
#                   /Applications, this script uses Xcode for this build only
#                   (it doesn't change xcode-select).
#
# The Apple silicon build uses .build, like swift run. A build for more than
# one architecture keeps its own folder, .build-universal, because switching
# architectures in one build folder can break the next build ("No target
# named ... in build description").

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
(( ${#arch_flags[@]} > 0 )) || { echo "error: ARCHS is empty" >&2; exit 1; }

scratch=(--scratch-path .build)
if (( ${#arch_flags[@]} > 2 )); then
    scratch=(--scratch-path .build-universal)
    # A build for more than one architecture goes through Xcode's build
    # system, which the Command Line Tools don't have. Use Xcode for this
    # build when the Command Line Tools are the selected developer folder.
    if [[ -z "${DEVELOPER_DIR:-}" ]]; then
        selected="$(xcode-select -p 2>/dev/null || true)"
        if [[ "$selected" == *CommandLineTools* ]]; then
            if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
                export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
                echo "==> Using Xcode for this universal build ($DEVELOPER_DIR)"
            else
                echo "error: a universal build ($ARCHS) needs full Xcode, and only the Command Line Tools are selected." >&2
                echo "       Install Xcode from the Mac App Store, or set DEVELOPER_DIR to its Developer folder." >&2
                exit 1
            fi
        fi
    fi
fi

echo "==> Building $EXECUTABLE ($ARCHS, release)"
swift build -c release "${scratch[@]}" "${arch_flags[@]}"
BIN_DIR="$(swift build -c release "${scratch[@]}" "${arch_flags[@]}" --show-bin-path)"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$EXECUTABLE" "$APP/Contents/MacOS/$EXECUTABLE"
# Stop if the program is missing an architecture that was asked for, so a
# universal DMG can't quietly hold an Apple silicon only app.
for arch in $ARCHS; do
    if ! lipo "$APP/Contents/MacOS/$EXECUTABLE" -verify_arch "$arch" 2>/dev/null; then
        echo "error: the built program has no $arch code (it has: $(lipo -archs "$APP/Contents/MacOS/$EXECUTABLE"))" >&2
        exit 1
    fi
done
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
