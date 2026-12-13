# PentaxTether

Native Apple silicon apps for tethered studio shooting with a Pentax camera on macOS. No Java, no Rosetta and no driver.

This repo holds two separate apps that work together:

- **[PentaxTether](tether/)** controls the camera over USB. It takes photos, sets aperture, shutter, ISO and exposure compensation, runs live view and interval shooting, and saves each photo to a folder.
- **[Tether Viewer](viewer/)** watches a folder and shows the newest photo full screen (PEF, DNG and JPEG) as soon as it has finished copying. It works with PentaxTether, with PentaxWifi, or with any app that saves into a folder.

Tested with the K-1, KP and K-3 Mark III on an M3 MacBook Air. Both apps need macOS 14 Sonoma or later on Apple silicon.

## Build

Each app builds into a DMG with the Xcode Command Line Tools:

```
cd tether   # or: cd viewer
chmod +x scripts/*.sh
scripts/make-dmg.sh
```

The DMG is in `build/`. The apps are unsigned, so the first time you open one, right-click it and choose Open.

See each app's README for how to use it.

## License

GNU General Public License version 3 (see [LICENSE](LICENSE)), the same licence as PentaxWifi, which this project grew out of.
