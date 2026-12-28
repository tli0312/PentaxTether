Native Apple silicon tethering for Pentax cameras over USB, plus a full-screen viewer for the newest photo. No Java, Rosetta or driver needed.

**Download** one DMG below: `PentaxTether-0.1.3-AppleSilicon.dmg` for an Apple silicon Mac, or `PentaxTether-0.1.3-Universal.dmg` for an Intel Mac or if you're not sure. Each holds both apps:
- **PentaxTether 0.1.3** controls the camera: take photos, set aperture, shutter, ISO and exposure compensation, live view with focus control, and interval shooting. Each photo is saved to a folder.
- **Tether Viewer 0.1.0** shows the newest photo in that folder full screen (PEF, DNG and JPEG). Unchanged since 0.1.2.

**What's new in 0.1.3**
- **Photo downloads on the 645Z.** A 645Z user (firmware 1.30) found that live view and the shutter worked, but every photo failed to download with "Pentax.GetTransferCandidateFileInfo answered OperationNotSupported (0x2005)". The 645Z doesn't have the newer Pentax download commands that the K-1, KP and K-3 Mark III use. PentaxTether now downloads its photos with the standard USB photo commands instead, and leaves the photos already on the card alone. RAW+JPEG gives both files. This is new and hasn't been confirmed on a 645Z yet, so reports are welcome.
- Any other camera that answers the newer download command the same way switches to the standard commands by itself for the rest of the session.
- The camera check report now says which download method is in use.
- The K-1, KP and K-3 Mark III download exactly as in 0.1.2.

**Tested** with the K-1, KP and K-3 Mark III. The 645Z download path is tested only with the simulated camera so far. The K-1 Mark II, K-3, K-70, KF and K-3 Mark III Monochrome are in the camera list but untested.

**Requirements:** macOS 14 Sonoma or later. The apps are made and tested on Apple silicon (M1 or later); the Universal DMG also runs on Intel Macs, but it hasn't been tried on one yet.

**First launch:** the apps aren't signed by Apple, so macOS blocks each one the first time you open it. Open the app, click Done, then go to System Settings > Privacy & Security, scroll down and click Open Anyway. You only need to do this once per app. "Read Me First.txt" in the DMG has the same steps.

**Problems?** Choose Camera > Run Camera Check, then send the newest `PentaxTether-….log` and `CameraCheck-….txt` from Camera > Show Log Files. They include the camera's model and firmware but not its serial number.
