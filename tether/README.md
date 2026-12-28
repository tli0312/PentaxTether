# PentaxTether

A native Apple silicon app for tethered shooting with a Pentax camera over USB. It takes the photo, downloads it straight into the folder Tether Viewer watches, and lets you change aperture, shutter speed, ISO and exposure compensation from the Mac. No Java, no Rosetta and no driver: it talks to the camera through macOS's own Image Capture framework (ImageCaptureCore).

Version 0.1.3 (in testing) · macOS 14 Sonoma or later · arm64 · unsigned by default · GPLv3

PentaxTether and Tether Viewer are separate apps. PentaxTether saves each photo into a folder, and Tether Viewer shows the newest photo in that folder full screen. Run both.

## Status: tested on the K-1, KP and K-3 Mark III

Version 0.1.1 was first tested on 12 December 2026, and version 0.1.2 was tested in full on 13 December 2026, with a K-1, a KP and a K-3 Mark III on an M3 MacBook Air. [PROTOCOL.md](PROTOCOL.md) lists each command and what the tests showed.

| Part | Status |
| --- | --- |
| Find the camera, open it, read its information | Tested on all three |
| Pentax control mode, take a photo, download it, shutter-button shots | Tested on all three |
| RAW+JPEG and RAW only | Tested |
| Change aperture, shutter, ISO, exposure compensation | Tested on the KP and K-3 Mark III |
| Interval shooting | Tested on the KP and K-3 Mark III |
| Live view, autofocus only, focus near/far | Tested on all three |
| Basic mode for an unknown camera | Low confidence: uses the camera's standard capture command |
| 645Z download (standard PTP GetObject) | New in 0.1.3, tested only with the simulated camera so far |

Changes in 0.1.3 (in testing):
- **Downloads on the 645Z.** A 645Z user (firmware 1.30) reported that live view and the shutter worked but downloads failed with "Pentax.GetTransferCandidateFileInfo answered OperationNotSupported (0x2005)". The 645Z doesn't have Pentax's newer download commands. PentaxTether now fetches its photos with the standard PTP commands instead (GetObjectInfo, then GetPartialObject in blocks or GetObject) and tells the camera with Pentax 0x9003 that each one arrived. Any other body that answers 0x900B with OperationNotSupported switches to the same path. The K-1, KP and K-3 Mark III keep the path they were tested with.

Changes in 0.1.2, from the test log:
- **A camera with a full card connects properly.** Image Capture has to finish reading the card before the camera answers. 0.1.1 waited 8 s, so the K-3 Mark III fell back to basic mode. 0.1.2 waits up to 3 minutes and shows how many files it has read, and tries control mode again once the card has been read.
- **Basic mode no longer copies old photos.** In 0.1.1 it took the files on the card for new shots and copied them into the save folder. It now only downloads files that appear after the card has been read, one at a time.
- Live view no longer gives up during the pause after a shot.
- Smaller logs: setting lists are read every 10 s (or 3 s after a dial changes) and unchanged ones aren't logged; live view logs one line per 150 frames.
- ISO 0 shows as "ISO Auto", and the K-1's extension text in the camera check is readable.

## What it does

- **Take Photo** (Space, or ⌘↩): autofocus and release, or release without autofocus if you untick "Autofocus first".
- **Downloads every shot** into the save folder. Shots taken with the camera's own shutter button download too. Files keep the camera's names (IMGP1234.PEF); a name that already exists gets `-1`, `-2` added. Files are written in one step, so Tether Viewer never sees half a photo. The photo also stays on the memory card.
- **RAW+JPEG**: both files are downloaded.
- **Exposure controls** list the values the camera offers. Settings the camera's mode dial controls are greyed out.
- **Interval shooting**: a photo every N seconds, for a set number of photos.
- **Save folder** defaults to Tether Viewer's folder (`~/Pictures/Temp` unless you changed it there). File > Choose Save Folder (⌘O) changes it.
- **Camera check** (Camera > Run Camera Check): a read-only report on what the camera supports. It changes nothing on the camera.
- **Logs** of every camera command go to `~/Library/Logs/PentaxTether/` (Camera > Show Log Files). The newest 30 logs and reports are kept.
- On quit, it switches the camera back to normal mode.

Not in this version: Bulb with a held shutter (the camera's own Bulb timer works), continuous drive, movies, Wi-Fi.

## Build it on your Mac

You need the Xcode Command Line Tools (or full Xcode). If `swift --version` doesn't print a version, install them with `xcode-select --install`.

```sh
cd tether
chmod +x scripts/*.sh
scripts/make-dmg.sh
```

This builds `build/PentaxTether.app` (arm64, ad-hoc signed) and `build/PentaxTether-0.1.3.dmg`. To build only the app, run `scripts/build-app.sh`. For a universal app that also runs on Intel Macs, run `ARCHS="arm64 x86_64" scripts/make-dmg.sh` (needs full Xcode; it builds in `.build-universal`).

Optional: `swift test` runs the tests, including a full connect, shoot and download run against a simulated camera.

If the build stops with a compiler error, send the error text. Version 0.1.1 fixed the errors from the first build on an M3 with the Command Line Tools; 0.1.2 builds the same way.

## Install

1. Open `build/PentaxTether-0.1.3.dmg`.
2. Drag **PentaxTether** onto **Applications**.
3. Open it from Applications or Spotlight. Because you built it on this Mac, macOS opens it without a warning.

## Before the first test

- **Quit PentaxWifi, Image Capture, Photos and Lightroom.** Only one app can control the camera at a time.
- **Stop Photos or Image Capture opening on connect:** open Image Capture with the camera connected, choose the camera, and set "Connecting this camera opens" to **No application**.
- On the camera, set the USB connection mode to **PTP** (Setup menu), use a single-frame drive mode, and a stills exposure mode (P, Av, Tv, M).

## Test it with the camera (about 10 minutes)

1. Open PentaxTether and Tether Viewer. Connect the camera with USB and turn it on.
2. The dot should turn green and the header should name the camera. With few photos on the card this takes a few seconds; with hundreds it can take a minute or two the first time, and the status line counts the files.
   - If the dot turns yellow ("Basic mode"), Pentax control mode didn't start. Note what the yellow box says.
3. Press **Take Photo**. The photo should appear in the "Saved this session" list and in Tether Viewer a few seconds later.
4. Press the camera's own shutter button. That photo should download too.
5. Change the aperture or shutter speed from the menus (in M mode both are open). Check the camera's top display.
6. Try RAW+JPEG once if you use it.
7. Choose **Camera > Run Camera Check**.
8. Optional: open "Experimental" and try Live view, the focus arrows and AF.
9. Quit PentaxTether. The camera should go back to its normal screen.

Then send these from `~/Library/Logs/PentaxTether/` (Camera > Show Log Files): the newest `PentaxTether-….log` and the `CameraCheck-….txt`. They contain the camera's model and firmware but not its serial number. They show exactly which commands worked, which helps the next round.

### If something goes wrong

| What you see | Try |
| --- | --- |
| Stays on "Looking for a Pentax camera" | Check the cable and the camera's USB mode (PTP). Quit other photo apps. |
| "Couldn't open the camera" | Another app has the camera. Quit it, then Camera > Reconnect (⌘R). |
| "The camera refused Pentax control mode" | Turn the camera off and on, wait for its shooting screen, then Reconnect. |
| Shot taken but nothing downloads | Wait 20 seconds for the message, then send the log. |
| "A photo couldn't be downloaded after 3 tries" | Camera > Discard Stuck Photo lets the camera carry on. The photo is still on the card. |
| Focus arrows go the wrong way | Tick "Reverse focus direction". |

**Detailed log** (under Log) records every status poll and more of each answer. Turn it on only when asked; the files get large.

## Distribution and signing

The app is ad-hoc signed, which is enough to run it on the Mac that built it. To give it to other Macs without a security warning, build with a Developer ID and notarize it (needs a paid Apple Developer membership):

```sh
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=yourprofile scripts/make-dmg.sh
```

## How it works

- `Sources/PTPKit`: the camera protocol and the tethering loop. Foundation only, tested with a simulated camera (`Tests/PTPKitTests`).
  - `PentaxCamera.swift`: one function per camera command.
  - `TetherEngine.swift`: one loop that polls the camera's status every 0.15 s, downloads new photos, and runs your commands in between, so commands never overlap.
- `Sources/PentaxTether`: the app. `ICCTransport.swift` sends each command through ImageCaptureCore's `requestSendPTPCommand`; `CameraBrowser.swift` finds and opens the camera; `TetherController.swift` and `ContentView.swift` are the window.

## Credits and licence

PentaxTether is free software under the GNU GPL version 3 (see [LICENSE](../LICENSE)), the same licence as PentaxWifi.

The command formats come from published documentation and testing in the ian-morgan99 fork of libgphoto2 (LGPL-2.1), which describes Ricoh IMAGE Transmitter 2's USB protocol, and from PentaxWifi's USB feature list. No code from either project, and nothing from Ricoh's closed camera SDK, is included.
