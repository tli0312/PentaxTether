# PentaxTether

Native Apple silicon apps for tethered studio shooting with a Pentax camera on macOS. No Java, no Rosetta and no driver.

This repo holds two separate apps that work together:

- **[PentaxTether](tether/)** controls the camera over USB. It takes photos, sets aperture, shutter, ISO and exposure compensation, runs live view and interval shooting, and saves each photo to a folder.
- **[Tether Viewer](viewer/)** watches a folder and shows the newest photo full screen (PEF, DNG and JPEG) as soon as it has finished copying. It works with PentaxTether, with PentaxWifi, or with any app that saves into a folder.

Tested with the K-1, KP and K-3 Mark III on an M3 MacBook Air. Both apps need macOS 14 Sonoma or later. They are made and tested on Apple silicon; the Universal DMG also runs on Intel Macs, but it hasn't been tried on one yet.

## Download

Get the DMG with both apps from the [Releases page](../../releases/latest): `PentaxTether-<version>-AppleSilicon.dmg` for an Apple silicon Mac (smaller), or `PentaxTether-<version>-Universal.dmg` for an Intel Mac or if you're not sure. The apps in the Apple silicon DMG won't run on an Intel Mac. Drag both apps to Applications.

The apps aren't signed by Apple yet, so macOS blocks each one the first time you open it. Open the app, click Done, then go to System Settings > Privacy & Security, scroll down and click Open Anyway. You only need to do this once per app.

## Build

Each app builds into a DMG with the Xcode Command Line Tools:

```
cd tether   # or: cd viewer
chmod +x scripts/*.sh
scripts/make-dmg.sh
```

The DMG is in `build/`. These build for Apple silicon; `ARCHS="arm64 x86_64" scripts/make-dmg.sh` builds a universal app that also runs on Intel Macs (that needs full Xcode, see below).

To build one DMG with both apps, run this from the top of the repo:

```
scripts/make-release-dmg.sh              # Apple silicon
scripts/make-release-dmg.sh universal    # Apple silicon and Intel
scripts/make-release-dmg.sh both         # both, one after the other
```

These make `build/PentaxTether-<version>-AppleSilicon.dmg` and `build/PentaxTether-<version>-Universal.dmg`. The universal build needs full Xcode from the Mac App Store; if only the Command Line Tools are selected, the build uses `/Applications/Xcode.app` for it without changing `xcode-select`. It builds in its own folder, `.build-universal`, so both can be built in one run. After each DMG is made, the script opens it and checks that both apps inside have the right architectures. See [RELEASING.md](RELEASING.md) for publishing.

See each app's README for how to use it.

## License

GNU General Public License version 3 (see [LICENSE](LICENSE)), the same licence as PentaxWifi, which this project grew out of.
