# Tank Pro / Lumen v0.1.2 interoperability analysis
Date: 16 December 2026. All inspection was static: Windows executables were not launched.

## Inputs
| Input | SHA-256 |
| --- | --- |
| TankPro-Lumen-v0.1.2g.bin | e8385c388ed21c204c5790e9030517b214febab1e098d21c1d88968e7b527d41 |
| Lumen.Companion-v0.1.2.zip | 6043f7e6634bde67465db82883bb03d60c4b6720628ee788f19356a350706c1d |
| lumen-tank-pro-Companion-v0.1.2.zip | 6d49cd2dbb2cb37011adfb7e179d0d7349a1b125399d968124fcea29f0724777 |

The smaller ZIP contains documentation and promotional assets, not a buildable firmware or desktop source tree. The large ZIP contains Electron Windows x86-64, a PyInstaller Python 3.11 executable, and packaged files. The archive index was parsed statically; relevant protocol data was inspected, not executed. The license is PolyForm Strict 1.0.0, which restricts distribution and derivative works. No Lumen implementation, documentation, image, stock firmware, stub or proprietary UI assets are redistributed here.

## Firmware
Raw PRCT length 0x13C000 = 1,294,336 bytes. The matched stock FWSC (SHA-256 6776a69fdef4c502d9e4ce415651e648897d1872e27b7556903cb2d7733f92ec) contains a 1,294,336-byte raw primary member, SHA-256 02aef4fbe91affc83bc098d71572b50ea93bde7383a8b0f3341d3bd602ab8a8a. That is identical to the Companion's stock PRCT reference. The candidate's first 0x5000 bytes are identical to the stock reference: SHA-256 c2ca146b474ffe40e4194af9a4ab3991b8336bfc108fc3b57eca58eed2a3e45d.
- Encrypted app directory at 0x5000: SFC 32-byte blocks, key 0x980F, relative block address divided by four XOR seed.
- Independent CRC16/XMODEM checks pass for three entries and their payloads: app_area_head CRC 0x706F, app.bin CRC 0x95F3, cfg_tool.bin CRC 0x2E75.
- Area size 1,162,352; application size 1,161,680; config 383 bytes. Changed sectors: 284, offsets 0x5000 through 0x120000 inclusive; actual last differing byte offset 1,182,831. The protected tail matches. The image is much larger than the documented 560 KiB Lumen MIDI OTA staging limit.
- Validity does not guarantee chip, board, NAND, or boot compatibility. This version is earlier than the v0.1.2k NAND-order fix reported in upstream issue #8. It must not be sent as a vendor FWSC or in the small MIDI OTA path.

## Interoperability
- Stock Tank Pro 0x3654:0x7756 (not unique) and exact stock v040/v038 identity response; single same-entity CoreMIDI endpoint pair.
- The bundled backup backend documents the exact soft reboot SysEx F0 22 24 35 7D F7. It describes a volatile RAM flag and soft reset. This is different from the Pocket AMP updater's 7F soft-key. Reported stock v040 GigaDevice JEDEC C84017 recovery transition succeeded upstream (issues #5/#6). No verification on owner's mac yet.
- Recovery is USB 4C4A:2942, WL83 UBOOT1.00. The existing Pocket Updater GPL helper admits the exact reviewed RAM loader and stock v040, validates the configuration, reads NOR two times and verifies the files. It accepts EF4017 and C84017. It does not read the separate NAND or perform persistent write/restore.
- Native Lumen request: F0 7D 4F 58 38 01 id op args F7; reply uses 78 followed by version, matching id/op, status, data. HELLO, rig/header, slots, model labels, parameter metadata and preset catalog are read only. Explicit edits use parameter/bypass, load, scene recall and preset save; no automatic retry after mutation. Every action performs a fresh HELLO and subsequent rig read. No full OFX, NAM, IR, drum, routing, looper, setlist, Bluetooth or firmware writer parity.
- Physical dump and ROM trigger are distinct operations. A failure to detect ROM is not a successful reboot. Do not initialize the USB disk.
- macOS capture and live device actions are experimental; no hardware was attached to the build environment.

## Sources
Original protocol facts from the user-supplied packages, public mvave-re documentation, and public Lumen guide / issue reports:
- https://github.com/28spawn/lumen-tank-pro
- https://github.com/28spawn/lumen-tank-pro/issues/5
- https://github.com/28spawn/lumen-tank-pro/issues/6
- https://github.com/28spawn/lumen-tank-pro/issues/8
- https://github.com/unlikelytheorist/mvave-re/tree/e09e4109bdf192529577d6fa2e14bb1d5dd6f217/tank-pro
- Existing read-only GPL-3.0 source and tests from https://github.com/zentreq/pocket-updater/tree/52ab26a8c01fef36e977cd8c9e8e240475286c4f/tools/PocketFXSwift. The app uses that reader independently of Lumen's Windows backend.

The dynamic libusb dependency is obtained from the Homebrew libusb formula (LGPL-2.1-or-later); the installed version and upstream source URL are recorded in the bundle. Source: https://github.com/libusb/libusb and https://formulae.brew.sh/formula/libusb.
