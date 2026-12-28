# Pentax USB commands used by PentaxTether

Pentax bodies speak standard PTP over USB plus Ricoh's own vendor operations (vendor extension 0x0D), the ones Ricoh IMAGE Transmitter 2 uses. PentaxTether sends them through ImageCaptureCore's PTP pass-through.

**Sources.** Command formats come from the published notes and tests in the ian-morgan99 fork of libgphoto2 (LGPL-2.1, `docs/pentax/PENTAX_WIRE_PROTOCOL.md` and related files, commit 31153dd), which were worked out by watching IMAGE Transmitter 2. Only facts were taken from it, no code. Upstream libgphoto2 treats the K-1 and KP as plain PTP cameras.

**Confidence key.**
- **Tested**: seen working with PentaxTether 0.1.1 on the bodies named, in the test of 12 December 2026 (K-1 firmware 2.41, KP firmware 1.31, K-3 Mark III firmware 2.13, on a MacBook Air M3 with macOS 26.7.3).
- **Confirmed (others)**: tested on a K-1 Mark II or K-3 Mark III by the libgphoto2 fork, not yet with PentaxTether.
- **Inferred**: described in the notes but not confirmed by a test, or a detail PentaxTether had to guess.

## What the 12 December test showed

| Feature | K-1 | KP | K-3 Mark III |
| --- | --- | --- | --- |
| Vendor mode on and off | Tested | Tested | Tested (second connection; see below) |
| Take a photo from the app (0x9011, AF then release) | Tested | Tested | Tested |
| Autofocus only (0x9011 focus mode 1) | Tested | Not tried | Not tried |
| Photos taken with the camera's shutter button are downloaded | Tested | Tested | Tested |
| Download DNG | Tested, 46 to 51 MB in 3.2 to 6.6 s | Tested, 31 to 33 MB in 3.6 to 4.3 s | Tested, 33 to 35 MB in 1.2 to 3.7 s |
| Download RAW+JPEG | Not tried | Tested (JPEG first, then DNG) | Not tried |
| Change aperture (0x5007) | Not tried | Tested: f/5.6 to f/8, status block and read-back agreed within 0.4 s | Not tried |
| Change shutter, ISO, exposure comp. | Not tried | Not tried | Not tried |
| Manual focus steps (0x9016 / 0x9017) | Not tried | Not tried | Not tried |
| Live view (0xD035 + 0x9006) | Tested: about 15 frames a second, 27 to 29 KB JPEGs | Not tried | Not tried |
| Camera check report | Tested | Not run | Not run |

No command failed, timed out or had to be retried on the K-1 or KP, and every JPEG ended with its end marker. Download times vary with what the camera is doing; the same body was twice as fast on some shots as on others.

**K-3 Mark III, first connection.** Image Capture took 36 s just to report the camera ready and was still listing the card's files (about 5 a second, 490 listed) 75 s in. PentaxTether 0.1.1 stopped waiting after 8 s, so GetDeviceInfo and SetVendorMode got no answer in 10 s and it fell back to basic mode. Basic mode then treated the files being listed as new photos and copied 85 old ones from the card into the save folder before the cable was unplugged. Fixed in 0.1.2: it waits up to 3 minutes for the card to be read, tries vendor mode again once the card has been read, and basic mode only downloads files that appear after that. **Second connection**, 5 minutes later: the card was read in 1 s and everything worked.

## Cameras

| Body | USB product ID | Model number (SetVendorMode) | Focus command |
| --- | --- | --- | --- |
| K-1 | 0x0179 | 77970 (tested) | 0x9016 |
| KP | 0x017F | 78380 (tested) | 0x9017 |
| K-1 Mark II | 0x0183 | 78400 | 0x9016 |
| K-3 Mark III | 0x0189 | 78420 (tested) | 0x9017 |

USB vendor ID 0x25FB (Ricoh Imaging). The K-1 and KP list 23 operations in DeviceInfo, the K-3 Mark III 16; 0x9011 and the download commands work in vendor mode either way. In vendor mode the K-1 reports vendor extension 0xD and sends its extension text big-endian ("pentax.jp: 1.0;"); 0.1.2 decodes that. The body is picked from the DeviceInfo model string ("PENTAX K-1"), with the product ID as a fallback. The model numbers match the IDs pktriggercord uses for the same bodies.

## Session

| Step | Command | Parameters | Data | Confidence |
| --- | --- | --- | --- | --- |
| Camera info | 0x1001 GetDeviceInfo | none | in | Standard. Only answered once Image Capture has finished reading the card. |
| Enter control mode | 0x9001 SetVendorMode | 13, model number, 1, 1, 0 | none | Tested on all three. Took 1.5 s on the K-1 and KP, 24 ms on the K-3 Mark III. Response parameters: K-1 [0, 3], KP none, K-3 Mark III [0, 0]. Can answer 0x2002 right after the camera is switched on (not seen in the test). |
| Leave control mode | 0x9001 SetVendorMode | 13, model number, 0, 1, 0 | none | Tested on all three. Sent on quit and disconnect. |
| Status | 0x900F GetAllConditions | none | in | Tested: 560 bytes on the KP, 576 on the K-1 and K-3 Mark III. Polled every 0.15 s; usually answers in under 15 ms. |

### Status block fields used (byte offsets, little-endian UINT32)

| Offset | Meaning |
| --- | --- |
| 24 | Operation state (low byte) |
| 32 | 1 = a captured file is waiting |
| 36 | Handle of that file |
| 104 | Activity bits: 0x1 shooting, 0x2 processing, 0x100 movie mode, 0x200 recording, 0x1000 interval, 0x100000 self-timer |
| 184 | Exposure mode: 8 M, 9 B, 12 lens B, 20 Astrotracer (inferred; others shown as a number). The test saw 5 on the KP, 2 on the K-1 and 22 on the K-3 Mark III, dial positions not recorded |
| 196 | AF mode, 0 = MF |
| 280 / 284 | Aperture numerator / denominator (tested: 56/10 became 80/10 after setting f/8) |
| 288 / 292 | Exposure compensation numerator (signed) / denominator (tested: -3/10 matched -0.3 EV on the camera's descriptor) |
| 312 | ISO (tested; with Auto ISO on the K-3 Mark III it shows the ISO the camera is choosing, so it changes as the light does) |
| 328 | Open-aperture value, used for the KP focus step (values seen: 35, 20, 32) |
| 492 | Drive mode: 4, 5, 6 are continuous |
| 504 | What can be changed now: 0x1 aperture, 0x2 shutter, 0x4 ISO, 0x8 EV, 0x20 busy changing, 0x40 Bulb timer on |
| 524 | File format 0 JPEG, 1 RAW, 2 RAW+JPEG (tested: 2 on the KP shooting RAW+JPEG, 1 on the K-1 and K-3 Mark III shooting DNG) |

The offsets above were checked against the K-1 camera check and the values the three cameras showed; they all matched.

## Shooting

| Step | Command | Parameters | Confidence |
| --- | --- | --- | --- |
| Take a photo | 0x9011 InitiateCapture | 0, focus mode, 0, 0, 0. Focus mode 3 = AF then release, 2 = release without AF, 1 = AF only | Tested: mode 3 on all three (60 to 500 ms), mode 1 on the K-1 (400 to 900 ms). Mode 2 not tried |
| Stop a capture | 0x9012 TerminateCapture | 0 | Not used yet (needed for held Bulb) |

PentaxTether refuses to shoot in movie mode, in continuous drive, and in Bulb without the camera's Bulb timer, because those need other release modes. If the camera says busy (0x2019) it retries up to three times.

## Download

After a shot, the status block reports a waiting file. Then:

1. **0x900B** GetTransferCandidateFileInfo [0], data in: byte 0 format (1 JPEG, 2 PEF, 3 DNG, 4 TIFF), byte 1 quality, byte 2 size, byte 3 name length in UTF-16 characters, then the name in UTF-16LE. *Tested on all three. The handle is always 1.*
2. Repeat **0x900C** GetCamFileOperationCommand, data in: byte 0 is the instruction (1 begin, 2 end, 3 read N bytes, 4/5/6 seek from start/current/end), bytes 1 to 4 a signed number. *Tested: a JPEG took 6 instructions and a DNG 8 (begin, seek, read the header, seek, read the image, seek, read the rest, end).*
3. For each "read N", repeat **0x900D** GetTransferFileDataBlock [requested size] until N bytes have arrived. Response parameter 1 says how many bytes in the data are valid. PentaxTether asks for up to 2 MB at a time. *Tested. No short blocks were seen, so the short-block handling is still inferred.*
4. After the file is safely written, **0x900E** DeleteTransferCandidate (data in, ignored). This only tells the camera the transfer is done; the photo stays on the card. *Tested on all three.*
5. With RAW+JPEG, the second file appears after the first is finished. *Tested on the KP: the JPEG came first.*

A file that fails three times is skipped; Camera > Discard Stuck Photo sends 0x900E so the camera carries on.

### Download on the 645Z (standard PTP), new in 0.1.3

The 645Z doesn't have 0x900B to 0x900E. A 645Z with firmware 1.30 answered 0x900B with OperationNotSupported (0x2005) while live view and 0x9011 worked (user report, December 2026). The libgphoto2 fork's notes on IMAGE Transmitter 2 agree: its 645Z model entry has no "new transfer" support, and the older bodies use standard PTP GetObject on the object handle, then 0x9003 ReceivedCreatedObject with that handle. *Inferred, not yet tested on a 645Z.*

PentaxTether 0.1.3 does this for bodies marked without new transfer (the 645Z), and switches to it for the rest of the session on any body that answers 0x900B with OperationNotSupported:

1. At connect, **0x1007** GetObjectHandles [0xFFFFFFFF, 0, 0] lists the files already on the card, which are left alone.
2. While the status block reports a waiting file, or a shot from the app is on its way, it lists the handles every 0.5 s, otherwise every 2 s (in case a body never sets the flag). Each new handle, in order, is a new photo (RAW+JPEG gives two).
3. **0x1008** GetObjectInfo [handle] gives the file name and size.
4. **0x101B** GetPartialObject [handle, offset, block size] reads the file in blocks of up to 2 MB. If the camera answers OperationNotSupported, **0x1009** GetObject [handle] reads it whole from then on.
5. After the file is written, **0x9003** ReceivedCreatedObject [handle]. The photo stays on the card. *Whether the 645Z clears the waiting-file flag after this is not known yet; the log shows it.*

The camera check report now says which download path is in use and which of these commands DeviceInfo lists.

## Exposure settings

Read with 0x1014 GetDevicePropDesc (even when DeviceInfo doesn't list the property), written with 0x1016 SetDevicePropValue.

| Setting | Property | Type and value | Confidence |
| --- | --- | --- | --- |
| Shutter speed | 0xD00F | UINT64: numerator in the low 32 bits, denominator in the high 32 bits (1/125 s = 01 00 00 00 7D 00 00 00) | Format tested (the K-1's list runs from 1/8000 to 30 s, plus 0 for Bulb). Writing not tried |
| Aperture | 0x5007 | UINT16, f-number × 100 | Tested, read and write (KP) |
| ISO | 0xD01E, else 0x500F | UINT32 / UINT16 | Format tested: 0 is Auto ISO, listed first on all three bodies. Writing not tried |
| Exposure compensation | 0x5010 | INT16, 1/1000 EV | Unit tested: the K-1 lists -5000 to +5000 in steps of 300 and 400 (1/3 EV) and reported -300 when the camera was at -0.3 EV. Writing not tried |

The descriptor's "current value" can lag, and the K-1 Mark II sometimes accepted a change and ignored it. PentaxTether reads the setting back 0.35 s after a change and logs any difference. Sending data to the camera (a write) is the one direction where ImageCaptureCore's pass-through has been reported to time out on some cameras, so watch for that in the log.

## Experimental

| Feature | Command | Parameters | Confidence |
| --- | --- | --- | --- |
| Focus step (K-1, K-1 II, K-70, KF, 645Z, K-3) | 0x9016 | amount (5 per step, up to 35), direction 0 = near, 1 = far | Confirmed on the K-1 II, which sometimes stopped answering after many steps. Not tried with PentaxTether |
| Focus step (KP, K-3 III) | 0x9017 | signed displacement, open-aperture value × 5/6 per step | Inferred. The sign for "far" disagrees between that project's notes and its code; PentaxTether uses positive = far and has a "Reverse focus direction" switch. Not tried with PentaxTether, so the direction is still unknown |
| Live view on / off | 0xD035 | UINT8 1 / 0 | Tested on the K-1: on took 1.1 s, off 1.5 s. Its descriptor comes back with data type 0, so the camera check shows it as unparsed |
| Live view frame | 0x9006 | none, JPEG in the data | Tested on the K-1. The first 0.5 s and up to 1.5 s after each shot answer 0xA008 with no frame; 0.1.2 no longer counts those as failures while a shot is on its way |

Focus needs the lens set to AF. Commands not used on purpose: 0x9004 (card writing), 0x9013 (Green button).

## Camera check report

Read-only: DeviceInfo (serial number left out), the model match, the vendor-mode flags, storage IDs, a hex dump of the status block, and the descriptors for 0x5001, 0x5005, 0x5007, 0x500A, 0x500F, 0x5010, 0xD00F, 0xD013, 0xD01B, 0xD01E and 0xD035.
