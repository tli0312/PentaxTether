#!/bin/bash
# make-release-dmg.sh — build PentaxTether and Tether Viewer and put both in one DMG.
#
# Usage:  scripts/make-release-dmg.sh               Apple silicon DMG (arm64)
#         scripts/make-release-dmg.sh universal     universal DMG (Apple silicon and Intel)
#         scripts/make-release-dmg.sh both          both DMGs, one after the other
#
# Output: build/PentaxTether-<version>-AppleSilicon.dmg
#         build/PentaxTether-<version>-Universal.dmg
# The version comes from tether/Resources/Info.plist. With no argument, ARCHS
# works as before: ARCHS="arm64 x86_64" gives the universal DMG.
#
# Each DMG holds both apps, an Applications shortcut to drag them onto, and
# "Read Me First.txt" with the steps for opening unsigned apps.
#
# The universal build needs full Xcode (from the Mac App Store), not only the
# Command Line Tools; the apps' build-app.sh uses /Applications/Xcode.app for
# it when the Command Line Tools are selected, and builds it in its own folder
# (.build-universal), so building both in one run works. Each DMG is opened
# after it's made to check that both apps inside have the architectures they
# should.
#
# Environment (all optional):
#   SKIP_BUILD=1    package the apps already in tether/build and viewer/build
#                   (they must already have the right architectures)
#   SIGN_IDENTITY   "Developer ID Application: Your Name (TEAMID)"; signs both
#                   apps (via their build-app.sh) and the DMG
#   NOTARY_PROFILE  notarytool keychain profile; when set, the DMG is sent to
#                   Apple for notarization and the ticket is stapled to it.
#                   Create one with:
#                   xcrun notarytool store-credentials NAME --apple-id YOU --team-id TEAMID
#   DRY_RUN=1       print which DMGs would be made, and stop

set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"

TETHER_APP="$ROOT/tether/build/PentaxTether.app"
VIEWER_APP="$ROOT/viewer/build/Tether Viewer.app"
TETHER_EXE="PentaxTether"
VIEWER_EXE="TetherViewer"

KIND="${1:-}"
if [[ -z "$KIND" ]]; then
    case " ${ARCHS:-arm64} " in
        *" x86_64 "*) KIND="universal" ;;
        *)            KIND="arm64" ;;
    esac
fi
case "$KIND" in
    arm64|apple-silicon|applesilicon) KINDS="arm64" ;;
    universal)                        KINDS="universal" ;;
    both|all)                         KINDS="arm64 universal" ;;
    -h|--help)
        sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'
        exit 0
        ;;
    *)
        echo "usage: scripts/make-release-dmg.sh [arm64|universal|both]" >&2
        exit 1
        ;;
esac
if [[ "${SKIP_BUILD:-0}" == "1" && "$KINDS" == "arm64 universal" ]]; then
    echo "error: SKIP_BUILD=1 can package one DMG at a time; pass arm64 or universal" >&2
    exit 1
fi

archs_for() { if [[ "$1" == "universal" ]]; then echo "arm64 x86_64"; else echo "arm64"; fi; }
suffix_for() { if [[ "$1" == "universal" ]]; then echo "Universal"; else echo "AppleSilicon"; fi; }
sorted() { echo "$1" | tr ' ' '\n' | sort | xargs; }

if [[ "${DRY_RUN:-0}" == "1" ]]; then
    version="$(sed -n '/CFBundleShortVersionString/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' tether/Resources/Info.plist)"
    for kind in $KINDS; do
        echo "$kind: ARCHS=\"$(archs_for "$kind")\" -> build/PentaxTether-$version-$(suffix_for "$kind").dmg"
    done
    exit 0
fi

STAGE=""
MNT=""
cleanup() {
    if [[ -n "$MNT" && -d "$MNT" ]]; then
        hdiutil detach -quiet "$MNT" 2>/dev/null || true
        rmdir "$MNT" 2>/dev/null || true
    fi
    if [[ -n "$STAGE" && -d "$STAGE" ]]; then rm -rf -- "$STAGE"; fi
}
trap cleanup EXIT

made=()

# check_archs APP EXECUTABLE WANT NAME: stop unless the program has exactly WANT.
check_archs() {
    local app="$1" exe="$2" want="$3" name="$4" have
    have="$(sorted "$(lipo -archs "$app/Contents/MacOS/$exe")")"
    if [[ "$have" != "$want" ]]; then
        echo "error: $name has $have but this DMG needs $want" >&2
        exit 1
    fi
}

make_one() {
    local kind="$1" archs suffix want
    archs="$(archs_for "$kind")"
    suffix="$(suffix_for "$kind")"
    want="$(sorted "$archs")"

    echo
    echo "======== PentaxTether release DMG: $kind ($archs) ========"
    if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
        echo "==> Building PentaxTether"
        (cd tether && chmod +x scripts/*.sh && ARCHS="$archs" scripts/build-app.sh)
        echo "==> Building Tether Viewer"
        (cd viewer && chmod +x scripts/*.sh && ARCHS="$archs" scripts/build-app.sh)
    fi
    for app in "$TETHER_APP" "$VIEWER_APP"; do
        [[ -d "$app" ]] || { echo "error: $app not found" >&2; exit 1; }
    done

    # Both apps must have exactly the architectures this DMG is named for.
    check_archs "$TETHER_APP" "$TETHER_EXE" "$want" "PentaxTether.app"
    check_archs "$VIEWER_APP" "$VIEWER_EXE" "$want" "Tether Viewer.app"

    local version viewer_version dmg macs
    version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$TETHER_APP/Contents/Info.plist")"
    viewer_version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$VIEWER_APP/Contents/Info.plist")"
    mkdir -p build
    dmg="build/PentaxTether-$version-$suffix.dmg"
    if [[ "$kind" == "universal" ]]; then
        macs="For Macs with Apple silicon or an Intel processor, macOS 14 Sonoma or later."
    else
        macs="For Macs with Apple silicon (M1 or later), macOS 14 Sonoma or later."
    fi

    STAGE="$(mktemp -d "${TMPDIR:-/tmp}/pentaxtether-release.XXXXXX")"
    echo "==> Staging"
    ditto "$TETHER_APP" "$STAGE/PentaxTether.app"
    ditto "$VIEWER_APP" "$STAGE/Tether Viewer.app"
    ln -s /Applications "$STAGE/Applications"

    if [[ -n "${SIGN_IDENTITY:-}" ]]; then
        cat > "$STAGE/Read Me First.txt" <<TXT
PentaxTether $version and Tether Viewer $viewer_version
$macs

1. Drag both apps onto the Applications folder.
2. Open Tether Viewer, then PentaxTether, and connect your camera by USB.

Full instructions: see the README on the project's GitHub page.
TXT
    else
        cat > "$STAGE/Read Me First.txt" <<TXT
PentaxTether $version and Tether Viewer $viewer_version
$macs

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

    echo "==> Creating $dmg"
    rm -f "$dmg"
    hdiutil create -volname "PentaxTether $version" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$dmg" >/dev/null
    rm -rf -- "$STAGE"
    STAGE=""

    if [[ -n "${SIGN_IDENTITY:-}" ]]; then
        echo "==> Signing the DMG"
        codesign --force --timestamp --sign "$SIGN_IDENTITY" "$dmg"
    fi

    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        [[ -n "${SIGN_IDENTITY:-}" ]] || { echo "error: notarization needs SIGN_IDENTITY too" >&2; exit 1; }
        echo "==> Notarizing (this waits for Apple)"
        xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$dmg"
    fi

    # Open the finished DMG and check both apps inside it, as a downloader gets them.
    echo "==> Checking the apps inside $dmg"
    MNT="$(mktemp -d "${TMPDIR:-/tmp}/pentaxtether-mnt.XXXXXX")"
    hdiutil attach -quiet -nobrowse -readonly -noautoopen -mountpoint "$MNT" "$dmg"
    local tether_inside viewer_inside
    tether_inside="$(lipo -archs "$MNT/PentaxTether.app/Contents/MacOS/$TETHER_EXE")"
    viewer_inside="$(lipo -archs "$MNT/Tether Viewer.app/Contents/MacOS/$VIEWER_EXE")"
    codesign --verify --strict "$MNT/PentaxTether.app"
    codesign --verify --strict "$MNT/Tether Viewer.app"
    [[ -f "$MNT/Read Me First.txt" ]] || { echo "error: no Read Me First.txt on the DMG" >&2; exit 1; }
    hdiutil detach -quiet "$MNT"
    rmdir "$MNT"
    MNT=""
    if [[ "$(sorted "$tether_inside")" != "$want" || "$(sorted "$viewer_inside")" != "$want" ]]; then
        echo "error: the apps inside $dmg have $tether_inside (PentaxTether) and $viewer_inside (Tether Viewer), not $want" >&2
        exit 1
    fi
    echo "    architectures: $tether_inside (both apps)"

    made+=("$dmg|$tether_inside")
}

for kind in $KINDS; do
    make_one "$kind"
done

echo
echo "==> Done"
for entry in "${made[@]}"; do
    dmg="${entry%%|*}"
    archs="${entry#*|}"
    printf '    %s  (%s, %s)\n' "$dmg" "$archs" "$(du -h "$dmg" | cut -f1 | tr -d ' ')"
    printf '    sha256 %s\n' "$(shasum -a 256 "$dmg" | cut -d' ' -f1)"
done
if [[ "$KINDS" == "arm64 universal" ]]; then
    echo "    (tether/build and viewer/build now hold the universal builds)"
fi
