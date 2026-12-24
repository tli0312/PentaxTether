# Tether Viewer

A native Apple silicon app that replaces `fullscreen.sh`. It watches the folder PentaxWifi saves to and shows each new photo full screen as soon as it has finished copying. It works alongside PentaxWifi as it is today, over USB or Wi-Fi.

Version 0.1.0 · macOS 14 Sonoma or later · arm64 · unsigned by default

## What it does

- **Watches the folder with FSEvents.** macOS reports new files; there is no polling loop. Default folder is `~/Pictures/Temp`; File > Choose Folder (⌘O) changes it and the choice is remembered.
- **Never shows a half-copied photo.** A new file is shown only once it is non-empty and its size and time have stayed the same for 0.7 s. JPEGs are also checked for their end marker, which covers a Wi-Fi transfer that pauses.
- **Opens PEF, DNG, JPEG and other RAW formats** through macOS's own decoder (ImageIO), the one Preview uses. For RAW files it shows the camera's embedded preview first, then decodes the full RAW when you zoom to 100%.
- **RAW+JPEG pairs count as one photo**, so stepping through the session doesn't show each shot twice. Options > RAW+JPEG Pairs picks which one is shown.
- **No Accessibility permission.** The viewer is the app's own window, not Quick Look driven by a keystroke.
- **Keeps up while hidden.** App Nap is turned off while the app runs, and Options > Keep Display Awake (on by default) stops the display from sleeping during a session.

### Keys

| Key | Action |
| --- | --- |
| ← / → | Previous / next photo in the session |
| Home / End (or ⌘↑ / ⌘↓) | First / newest photo; L also jumps to the newest |
| Space or Z, or double-click, or pinch | Toggle fit ↔ 100% (drag or scroll to move around at 100%) |
| ⌘0 / ⌘9 | 100% / fit to screen |
| Esc | Leave full screen (or go back to fit) |
| F or ⌃⌘F | Toggle full screen |
| I or ⌘I | Keep the info bar showing (otherwise it shows for 2.5 s on each photo) |
| ⌥⌘1 … ⌥⌘9 | Move the viewer to display 1–9 (View > Show on Display); the display is remembered |
| ⌘J | Jump to each new photo (on by default) |

### fullscreen.sh modes

| fullscreen.sh | Tether Viewer |
| --- | --- |
| `./fullscreen.sh` or `-l` | Options > At Launch > Show the Newest Photo (default), then each new photo |
| `-w SECONDS` | Options > At Launch > Wait for the Next Photo |
| `./fullscreen.sh FOLDER` | File > Choose Folder |

The same options work from Terminal, for this run only:

```sh
open -a "Tether Viewer" --args ~/Pictures/Temp -w
open -a "Tether Viewer" --args --folder /Volumes/Shoot -l --display 2 --windowed
```

## Build it on your Mac

You need the Xcode Command Line Tools (or full Xcode). If `swift --version` doesn't print a version, install them with `xcode-select --install`.

```sh
cd viewer
chmod +x scripts/*.sh
scripts/make-dmg.sh
```

This builds `build/Tether Viewer.app` (arm64, ad-hoc signed) and `build/TetherViewer-0.1.0.dmg`. To build only the app, run `scripts/build-app.sh`. For a universal app that also runs on Intel Macs, run `ARCHS="arm64 x86_64" scripts/make-dmg.sh` (needs full Xcode; it builds in `.build-universal`).

Optional: `swift test` runs the unit tests for the session list, the finished-copy check and the launch options.

## Install

1. Open `build/TetherViewer-0.1.0.dmg`.
2. Drag **Tether Viewer** onto **Applications**.
3. Open it from Applications or Spotlight.

Because you built it yourself on this Mac, macOS opens it without a security warning.

## Test it

**Without the camera:**

1. Open Tether Viewer. It shows the newest photo in `~/Pictures/Temp`, or a message if the folder is empty.
2. In Terminal, copy a photo in slowly, the way a Wi-Fi transfer arrives:
   ```sh
   scripts/simulate-capture.sh ~/Pictures/some-photo.JPG
   ```
   The photo should appear about a second after the script prints "Finished", and never half-drawn. Try a PEF too.
3. Press ← and → to step back and forth, Space to zoom to 100%, Esc to leave full screen.

**With the camera:**

1. Start PentaxWifi as you do today (USB still runs under Rosetta; Wi-Fi works as before) and make sure it saves to `~/Pictures/Temp`, or point Tether Viewer at its folder with ⌘O.
2. Open Tether Viewer. If you have a second display, move the viewer there with View > Show on Display.
3. Shoot. Each photo should appear full screen right after it finishes copying. With RAW+JPEG, the JPEG shows first unless you chose Show the RAW.

You can quit `fullscreen.sh` for good; Tether Viewer doesn't need it.

## Unsigned builds, signing and notarization

The default build has an **ad-hoc signature**. That is all Apple silicon needs to run an app on the Mac that built it, and a build you make yourself carries no download "quarantine" mark, so it opens normally.

If you copy the DMG to **another Mac** by download, AirDrop or Messages, macOS marks it as downloaded and blocks the first launch with "Apple could not verify…". On macOS 15 or later, open System Settings > Privacy & Security and click **Open Anyway** next to Tether Viewer, then confirm. (Control-click > Open no longer skips this on macOS 15.) This only has to be done once per Mac.

**What paying for the Apple Developer Program ($99 a year) would add:** a Developer ID certificate to sign the app and the DMG, and notarization, where Apple scans the build and issues a ticket. A signed, notarized DMG opens on any Mac with no warning. The scripts already support it:

```sh
xcrun notarytool store-credentials tether-notary --apple-id you@example.com --team-id TEAMID
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=tether-notary scripts/make-dmg.sh
```

For your own studio Mac this isn't needed.

## Code layout

| Path | What it is |
| --- | --- |
| `Package.swift` | Swift package: `TetherCore` library, `TetherViewer` app, tests |
| `Sources/TetherCore/` | Foundation-only logic: photo formats, session list and RAW+JPEG pairing, finished-copy check, launch options |
| `Sources/TetherViewer/FolderWatcher.swift` | FSEvents wrapper |
| `Sources/TetherViewer/FolderMonitor.swift` | Keeps the session list in step with the folder |
| `Sources/TetherViewer/ImageLoader.swift` | ImageIO decoding, screen-sized and full size, with a small cache |
| `Sources/TetherViewer/ImageCanvasView.swift` | The black full-screen view: photo, zoom, pan, info bar |
| `Sources/TetherViewer/AppController.swift` | Window, full screen, displays, menus, keys |
| `Resources/Info.plist` | App bundle settings (bundle id `local.pentaxtether.TetherViewer`) |
| `scripts/` | `build-app.sh`, `make-dmg.sh`, `make-icon.swift`, `simulate-capture.sh` |

Later phases of the tether plan (native USB control, Wi-Fi control) will add a capture pipeline that hands finished files straight to this viewer; the folder watcher stays for any other folder.
