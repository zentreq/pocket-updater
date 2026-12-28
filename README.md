# Pocket Updater

[![Pocket Updater macOS](https://github.com/zentreq/pocket-updater/actions/workflows/macos.yml/badge.svg)](https://github.com/zentreq/pocket-updater/actions/workflows/macos.yml)

Native macOS firmware management for M-VAVE and compatible devices. This standalone project contains the updater only, not custom device firmware, original firmware dumps or private hardware research.

**Current version on this experimental branch: 0.3.52 (user-authorized FWSC transfer and native WL82 stereo ROM application install).** See [0.3.52 experimental procedures and hardware limits](tools/PocketFXSwift/README.md#0352--experimental-fwsc-on-usb-midi-or-wl82-rom). Older sections below describe the reviewed-mode history. Download compiled packages from the successful [macOS CI runs](https://github.com/zentreq/pocket-updater/actions). The app is ad hoc signed, not notarized. The native build targets macOS 12+; the FM-1 ROM helper requires macOS 14+.

## Features

- USB MIDI device identification, firmware import, SHA-256 verification, and supported Pocket AMP / FM-1 update paths.
- Experimental native read-only physical backup for `TANK-Gv2_097` and `TANK-Bv2_099` / `TANK-B2_099`, with dual-pass comparison and SFC/JLFS validation. No Tank firmware write or restore support. GHR AMBIENT was tested upstream only on Tank-G v2 097; Tank-B is not a GHR installer/restore target. macOS hardware validation pending.
- Original firmware backup and supported recovery routes, with explicit model-specific checks.
- Read-only dual-pass 512 KiB SINCO pad extraction for SMC-PAD Pocket and STARRYPAD MINI.
- Experimental Cube Baby AC V0.0.1 (`0x4FCE`) native USB MIDI backup: three presets, eight IR sectors and optional dual-read 512 KiB bank 0 memory view. No firmware write, erase, restore or ROM mode; not a verified physical recovery image.
- Experimental AC636N USB MIDI-to-HID firmware installation and standard dual-bank Bluetooth RCSP update transport. Experimental UUID/address-bound single-bank reconnection implemented; hardware loader framing and pairing remain unverified.

An accepted package or successful CI test is not a guarantee of flashability. Back up your device, use only compatible firmware, and do not disconnect during a write. CPU-view pad backups are not physical ROM recovery images.

## Galaxia / Elemental Pro (0.3.50 reviewed-mode history; see 0.3.52 above)

Both pedals report JieLi USB **4C4A:C755**, often with a generic USB composite device or FM-1 MIDI name. Pocket Updater identifies the model through the live MIDI handshake, not the USB name or individual serial number. Stock identities `Galaxia_001…004` and `ELEMENTAL PRO_001…004` are recognized; a normal `SDK-Galaxia_N` identity represents either physical pedal. The two stock models are separate targets. Use only one pedal at a time; no USB serials or firmware backups are published.

1. In Firmware / USB, connect **only one** physical pedal and **Scan → Identify**. Check the returned stock model/version. Diagnostics lists the shared normal USB descriptor even if CoreMIDI has not exposed a paired endpoint. Keep a separate original backup folder for each physical unit.
2. Select **Back Up Original Stereo Pedal…** in Backups before making changes. The experimental native read-only helper preflights a new empty directory, requests the reviewed software WL82 ROM entry, verifies the same USB location, UBOOT1.00 inquiry, reviewed RAM reader, 0x980f chip key and 0x856014 1 MiB SPI geometry, and reads all flash twice independently. It writes two separate raw images, a matching `flash_full_1MiB.bin`, SHA-256 and manifest only when validated. It performs no flash erase/write. Ignore macOS disk-initialization prompts. Keep a second private copy, then power-cycle and scan. If the ROM, flash, serial, stock identity or app validation differs, stop; raw/partial files are retained privately but are not qualified for flashing.
3. **Choose Original Stereo Pedal Backup…** verifies the folder's reads, digest, manifest, app and cfg member CRCs and stock identity; V04 also requires the exact known app fingerprint. Native capture stores a local SHA-256 of the USB serial, not the serial itself. An original V04 raw `.bin` from [GalaxiaSDK's ROM backup procedure](https://github.com/dhilowitz/GalaxiaSDK/blob/60820d5780ee0cca42fa96f3a22906d60decc53b/docs/INSTALL.md) can be imported for same-model SDK operations, but does not qualify crossflash. Confirm the backup actually belongs to the attached physical pedal.
4. Use **M-UPGRADE for routine stock updates**. For crossflash, use the reviewed two-hop route: stock → pinned [GalaxiaSDK Reverb or Multi-FX](https://dhilowitz.github.io/GalaxiaSDK/) → other model's exact official V04 FWSC from [M-VAVE](https://www.m-vave.com/download). Do not disconnect, change USB ports, select another backup or quit Pocket Updater between hops. Scan after each reboot. The native backup's normal-mode serial hash is checked on stock; the SDK handoff is tied to the verified original backup and USB location in memory. Confirm `CROSSFLASH` for the opposite stock target or when returning an already crossed stock unit to SDK. Direct opposite stock-to-stock OTA is deliberately not supported. Repeat separately for the second physical unit.
5. The SDK also accepts local `SDK-Galaxia_N` FWSCs with a user-supplied full SHA-256, exact reviewed SDK loader, app/cfg CRCs, matching embedded identity, package extents and blank tail. The stock package's exact official hash overrides the Galaxia marker's terminator collision. The two-stage USB MIDI protocol confirms loader and restart identities at the same USB location. Lower audio output, close editors and keep power stable. A USB location, serial descriptor, CRC and restart identity do not prove physical board compatibility or installed byte-for-byte equality; settings can change.
6. **Recovery limitation:** native full raw restore is not implemented. Retain the original unmodified raw backups and use upstream `gx_flash.py` recovery only for the corresponding physical unit after establishing independent ROM access. Software ROM entry depends on functioning firmware and is not guaranteed cold recovery. Do not start crossflashing until an independent recovery route is available. If an update fails, leave the pedal powered and follow the upstream recovery procedure.

Protocol/board reference: [GalaxiaSDK 60820d5](https://github.com/dhilowitz/GalaxiaSDK/tree/60820d5780ee0cca42fa96f3a22906d60decc53b); published [installer package manifest 45d8396](https://github.com/dhilowitz/GalaxiaSDK/blob/45d83961646602954565695eb312f4708be60823/index.html). Upstream tested the shared board on both model labels, but Pocket Updater's new path is not yet physically validated. No stock or custom firmware binaries are distributed here.

## Experimental JieLi software ROM entry (0.3.48+)

Connect only one target directly via USB, identify it in Firmware / USB, save edits, stop performance and close other editors. **Enter ROM…** requests the reviewed application-level MIDI SysEx `F0 22 24 35 7D F7` once. The action requires a fresh exact identity, the expected normal USB VID/PID, and one known USB location; it waits up to 20 seconds for the expected ROM descriptor at that same location and loss of the normal MIDI pair. There is no automatic retry, loader upload, INQUIRY, flash read, erase, write, or install. If macOS prompts to initialize a disk, select Ignore.

Reviewed software routes (not a promise of hardware compatibility):

| Identity | Normal USB VID:PID | Expected ROM VID:PID |
|---|---|---|
| GHR-AMBIENT-0.11 Rxx | 1209:000A | 4C4A:8057 (WL82) |
| TANK-Bv2_099 / TANK-B2_099 / TANK-Gv2_097 | 3654:7756 | 4C4A:8057 (WL82) |
| FM-1_015 / FM-1_016 | 4C4A:C755 | 4C4A:8057 (WL82) |
| Galaxia_001…004 / ELEMENTAL PRO_001…004 | 4C4A:C755 | 4C4A:8057 (WL82) |
| SDK-Galaxia_N (SDK default USB ID) | 1209:0007 | 4C4A:8057 (WL82) |
| TANK PRO_040 | 3654:7756 | 4C4A:2942 (WL83) |

Tank Pro additionally retains the reviewed original v040 stock FWSC / wl83loader.bin admission checks and correlated read-only Lumen HELLO exclusion used by Tank Studio. These checks do not prove an unmodified application. Other firmware identities remain detection-only for this standalone action; existing supported backup/OTA routes have not been changed.

**Check USB ROM Devices** is read-only USB enumeration: known WL82, WL83 and BR25 ROM VID/PID candidates are labeled, other JieLi IDs are unclassified. USB descriptors alone are not ROM protocol authentication. This is a software-dependent reboot, not independent cold recovery or a replacement for the nonstandard GPIO [USB_KEY method](https://github.com/kagaimiq/jielie/blob/main/isp/usb/usb-key.md). GHR's handler is documented in [tg_usb.c at the reviewed revision](https://github.com/zentreq/ghr-ambient-tank-g/blob/e59e7adeaa8c939edfa4d2c41ab1b2439c78eaa0/firmware/tg_usb.c); Tank Pro's existing implementation is in [Tank Studio](TankStudio/Sources/StudioModel.swift). The new standalone action has not yet been hardware-tested; ROM observation does not establish recovery with a corrupt or missing application.

## Tank Studio — Tank Pro editor and PRCT installer

[Tank Studio](TankStudio/README.md) is currently built separately in this repository. Following the owner's successful real-device PRCT installation report, v0.6 promotes the guarded stock v040 / GigaDevice C84017 WL83 installation path to the standard Tank Studio build. The installer retains fresh verified dual NOR backups, scoped application-sector writes, full verification, independent ROM recovery confirmation and administrator authorization. Other hardware, NAND, arbitrary raw restore and interrupted-write recovery are not qualified. This is not yet a PRCT writer in Pocket Updater's main app; it is intended for integration into the universal Occean companion.

## Build and downloads

The public GitHub Actions workflow builds and tests the native app, retains the original icon and helper executables, verifies its signature, runs a non-writing UI smoke test and uploads a versioned ZIP with SHA-256. No private GitHub credentials or private firmware fixtures are needed. See [developer notes](tools/PocketFXSwift/README.md).

## License

GPL-3.0-only for the updater. Third-party notices and build-time dependencies are retained in the source and application bundle. Firmware is obtained separately by the user. No proprietary device firmware or private research archives are included in this repository.

## Experimental Bluetooth cross-model research

0.3.33 completed a hardware-tested cross-model OTA from STARRYPAD MINI_008 to SMC-PAD Pocket_100, including live identity readback after reboot. 0.3.34 adds independent identity readback, automatic bound post-reboot rediscovery, experimental immediate V100 authentication timing and phase telemetry. No automatic privileged bond repair. Hardware and CI verification of 0.3.34 pending.

0.3.33 follows the observed SincoOTA wire sequence: preserve healthy bonds, targeted forget recovery on stale-bond errors, full BLE target info, `0B 00 01`, device-initiated disconnect, direct original UUID loader reconnection, four-byte zero E3/E7 acknowledgements. Existing authentication, bound loader validation, package admission, and recovery consent remain mandatory. Hardware validation pending.

0.3.32 restores the 0.3.25 address-created device remove operation, single attempt and immediate rediscovery with the original strict release gate. New controllers still skip forget. Retains subsequent picker and loader fixes. Hardware behavior remains unverified.

0.3.31 skips forget for new advertising controllers without observed remembered UUID/address, pairing or connection state. Known devices require an exact-device forget attempt; a retained private paired record after retry is reported as a warning. Fresh bound connection, authentication, topology, explicit risk consent and device eligibility remain mandatory. Hardware validation pending.

0.3.30 hides remembered-only entries by default, labels system-connected peers separately, deduplicates exact addresses and retries persistent paired-record removal once. If macOS refuses to release the record, the updater offers Bluetooth Settings and blocks OTA. Includes compact mandatory loader support from 0.3.29.

0.3.29 recognizes the observed compact mandatory SDK2 loader profile after an authenticated bound legacy handoff, with original EDR identity verified including the observed byte-order variant. Initial admission and explicit bank checks remain strict. Main firmware transfer not hardware verified.

0.3.28 requests the original EDR address and implements exact legacy Jieli manufacturer EDR matching alongside existing bound reconnect mechanisms. Adds bounded vendor advertisement diagnostics. Fresh authentication and mandatory loader topology remain required; hardware validation pending.

0.3.27 scans for the bound loader after legacy route acknowledgement, using original UUID without conflicting address or exact pre-update address. Newer route retains ATOLJ marker binding. Bounded reconnect attempts, fresh authentication and mandatory loader topology remain required. Hardware validation pending.

0.3.26 retains fresh UUID-or-exact-address-bound advertisements after the mandatory forget request, polls release separately, refreshes the scan and reports the exact observed blocking gate. Hardware validation pending.

0.3.25 adds **Forget, Connect & Validate**: guarded experimental macOS unpair of only the explicitly selected exact-address controller, followed by fresh rediscovery and release checks. No global Bluetooth reset, root privileges or private preference edits. Unsupported OS behavior or an ambiguous address blocks OTA. This is not a public macOS API and has not been hardware-verified. Forget is never performed during a write or loader reconnect.

0.3.24 accepts legacy status-only successful RCSP 0B route replies in line with the pinned Jieli SDK. Original UUID, fresh authentication and mandatory loader topology are required before continuing. Hardware loader reconnect remains unverified.

0.3.23 retains verified hash-pair authentication on the unchanged live connection between preflight and installation, rechecking topology before eligibility; every new connection including loader handoff still requires fresh pairing. The read-only probe serializes SINCO/RCSP notification subscriptions and retries a wholly silent peer once. No unauthenticated fallback. Hardware validation pending.

Select your physical Bluetooth device and click **Connect & Validate**, then copy the BLE log. Discovery also retrieves system-connected and previously verified peripherals. Successful validation persists across sidebar navigation; firmware selection automatically checks host admission. This performs hash-pair and RCSP target info (0x03); no eligibility, loader or transfer command. Explicit Bluetooth laboratory admission is vendor-neutral and bidirectional for AC636N FWSC files with validated decoded member CRCs and allocated extents. Normal same-model/USB policy, device eligibility, pairing and selected topology requirements are unchanged. Other chip families, known bad research packages and unsupported bank profiles remain blocked. Official V100 can pass host admission in laboratory mode, but its different flash layout is a major compatibility risk; admission is not hardware approval. Physical recovery and cross-model compatibility are not established. Do not proceed without same-unit recovery. See [compatibility notes](docs/PAD-FIRMWARE-COMPATIBILITY.md).

Topology is read automatically before installation. A separate experimental single-bank toggle selects the two-stage RCSP path. It uses the original CoreBluetooth UUID or an exact address match from the loader manufacturer advertisement, followed by fresh mandatory-loader topology; pairing failure or unrecognized framing stops the session. Not yet hardware-tested. Do not start a single-bank update until independent recovery is established.

### Native hash-pair

0.3.20 performs the Jieli SDK default challenge-response before the topology probe and each installation connection, including the reconnected single-bank loader. Fresh OS randomness, verified response and peer completion are required. No authentication-failure fallback. The algorithm is independently expressed in Swift and checked against public SDK vectors. This legacy public-default protocol is not unique-unit cryptographic attestation; existing identity/package/loader checks remain required. Actual hardware acceptance is unverified.


### 0.3.35
Native offline Pocket .spp RGB editing and all-record white shortcut. Live V100 configuration commands are not enabled. Existing OTA and live settings write gates are unchanged.


### 0.3.36
Arbitrary bulk LED colours across displayed records, one preset or all loaded presets; six local 4×4 animation previews with timed RGB frame JSON export. V100 live control and script upload remain unimplemented; existing OTA and live settings write gates are unchanged.


### 0.3.37
Read-only Bluetooth Lab: advertisement and GATT endpoint inspection, optional SINCO identity query, selected endpoint JSON export and structural comparison. No live V100 settings or script commands, no OTA admission changes. Keep raw diagnostic snapshots private.


### 0.3.38
Fix Bluetooth Lab compilation; experimental V100 USB RGB read and single-field trial with same-unit vendor preset reference, full logical/CPU-view readback and subsequent session-bound bulk editing. V100 hardware validation pending; role and script transactions not decoded. OTA unchanged.


### 0.3.39
Offline Script Lab with four local staging slots, SPY1 candidate inspection and SHA-256/full-file CRC32 fingerprints. Local management capture JSON inspector and byte comparisons; includes research decoder. No hardware deployment or Bluetooth-role writes. Build 50 runner was cancelled before steps; build 49 SwiftUI fix retained. Existing OTA and V100 experimental RGB admission unchanged.


### 0.3.40
Native capture-derived V100 management INFO, slot records, HOST and peer reads, explicit Auto/Central and original-program writes with readback. Only blank-target HOST profile admitted; no Peripheral/target-name/LED/script-upload writes. CI and hardware pending. No firmware OTA commands in management session.


### 0.3.41
Native CoreMIDI hardware probe: explicit endpoint inventory, selected-source MIDI monitor, velocity ranges, single-note LED palette test and targeted clear, manual observations and local JSON export. No SysEx sends or configuration/firmware writes; no third-party code copied. CI and hardware pending.


### 0.3.42
Performance Lab: one/two-pad MIDI merge to a separate instrument, synchronized binary LED patterns and reactive feedback as separate modes. Explicit mapped note and palette confirmation. Standard MIDI only; no persistent writes. Fix 0.3.41 Hardware Probe app compile error. CI/hardware pending.


### Tank Pro (AC792N/WL83) — experimental read-only macOS support

The normal USB identifier 3654:7756 is **not** unique to Tank Pro. Scan/Identify must return exactly `TANK PRO_038` or `TANK PRO_040` from the single connected MIDI port. v036 is recognized only by the offline stock-file checksum verifier, not by the live reader. Close M-EFCS and M-UPGRADE and save pedal edits before starting; do not change presets or controls during either capture.

In **Backups → Tank Pro**:
- **Quick Backup**: 120 preset records (46,560 bytes), current NAM slot (16 KiB), styleuser drum patterns (128 KiB).
- **Back Up User Storage**: the above plus USR (2,796 KiB, including stored models, cab IRs and saved presets), drumuser (128 KiB) and drumnote (3 MiB). Each region is read independently twice; allow roughly 10–15 minutes or more for the full capture. Read requests are limited to 1 KiB, with echo, bounds and response checksum verification. The local folder contains both passes, manifest, and SHA-256 sums. If a region differs or another validation fails, completed files are retained with an UNVERIFIED diagnostic, not accepted as a verified backup. The USR preset table and live RAM presets can differ when edits are not saved; both are retained and their match status is recorded.
- **Verify Stock v036/v040 FWSC**: exact size and SHA-256 match against recorded stock files. Does not import the file for writing; firmware is obtained separately.

The normal MIDI capture is **not** an 8 MiB physical NOR backup or a looper NAND backup, not a recovery image, and provides no firmware or user-data restoration, bootloader entry, erase, or write command. Do not use any Tank G/B v1/v2 firmware or WL82 helper on Tank Pro. The separate WL83 physical NOR helper below is not the normal MIDI reader. Upstream device-tested protocol reference (MIT): [mvave-re Tank Pro](https://github.com/unlikelytheorist/mvave-re/tree/e09e4109bdf192529577d6fa2e14bb1d5dd6f217/tank-pro). Pocket Updater 0.3.47's quick user-data capture was hardware-tested on one v040 unit (matching duplicate reads of presets, active NAM RAM view and styleuser); the full logical backup and other devices are not hardware-validated.


### M-UPGRADE for macOS — same-version force upgrade

**Confirmed on 2026-12-16:** the vendor's M-UPGRADE **v3.11.1211** (Flutter macOS application, native Apple Silicon supported) uses **I + O + P** for its hidden force-upgrade mode. This differs from the older macOS Qt updater's **Y + U + I + O** shortcut documented in the [upstream Tank Pro v040 test](https://github.com/unlikelytheorist/mvave-re/blob/e09e4109bdf192529577d6fa2e14bb1d5dd6f217/tank-pro/README.md#3-update-path-m-upgrade).

1. Connect the pedal in normal operating mode and confirm its exact model and current firmware.
2. Select the matching `.fwsc` package. A same-version file normally leaves **Start upgrade** disabled.
3. Focus the M-UPGRADE window. Hold **I**, **O** and **P** simultaneously and, while holding the keys, click **Start upgrade**.
4. The updater displays **“Force upgrade: model and version prechecks will be skipped”**. Keep the pedal powered and USB connected until the update and post-upgrade verification finish.

Static inspection of the v3.11.1211 native launcher found the same three macOS virtual keycodes in both Mach-O slices (ARM64 and x86_64): `0x22` (I), `0x1F` (O), `0x23` (P). The native launcher uses a local keyboard-event monitor and a `setForce` Flutter method channel. The owner confirmed the shortcut on a TANK PRO reporting v040: the updater accepted a same-version package and began MIDI firmware transfer (observed 217.5 KiB / 1.27 MiB, 16.8%). This confirms force-mode activation and transfer initiation. In the subsequent test, the modified application booted and responded as `TANK PRO_040`; the ROM-entry result is recorded below. A final vendor completion banner was not independently captured.

**Caution:** force mode bypasses model checks as well as version checks. Verify the exact device and package independently; do not use it to cross-flash incompatible models. This is a vendor M-UPGRADE feature, not a Tank Pro write feature in Pocket Updater. The test used an experimental v040 BOOT2PROBE package; its normal MIDI boot, ROM entry, subsequent full NOR capture and return to stock v040 through the vendor updater are now hardware-confirmed on one unit. Stock reinstall was confirmed by the vendor completion/identity result, not a second raw stock readback. Installing modified firmware changes the raw flash contents, so a subsequent dump cannot be considered an untouched factory backup. No firmware or proprietary executable is included here.


### Tank Pro v040 BOOT2PROBE — ROM entry hardware-confirmed (2026-12-16)

A Tank Pro equipped with GigaDevice GD25Q64ESIG NOR booted the experimental v040 BOOT2PROBE image after a same-version vendor M-UPGRADE install. On Apple Silicon macOS the [pinned upstream toolkit](https://github.com/unlikelytheorist/mvave-re/blob/e09e4109bdf192529577d6fa2e14bb1d5dd6f217/tank-pro/tank_pro_tool.py) identified the MIDI endpoint as `TANK PRO` (not the older default `USB Composite Device`), returned `TANK PRO_040` and six zero status bytes. Sending the probe-specific Sinco command 0x24 via its `device boot2-trigger --port "TANK PRO" --yes` action received no reply within 2 seconds, consistent with reboot out of MIDI mode. macOS USB enumeration then reported `WL83UBOOT1.00`, VID:PID `4C4A:2942`, version 3.00, full-speed USB (12 Mb/s). This establishes software ROM entry for the **modified v040 probe**, without shorting pins or external programming hardware. The ROM-entry test does not establish entry from untouched stock firmware or raw restoration. The subsequent physical NOR capture is independently verified below. The probe package is not distributed in this repository.


**Return to stock (2026-12-16):** After the verified BOOT2PROBE physical capture, the owner reinstalled the original `TANK PRO_v040.fwsc` using M-UPGRADE v3.11.1211 on macOS, with the I+O+P same-version force mode. The updater proceeded through restart/interface detection and then displayed “Upgrade complete. Verified TANK PRO_040” with the device connected in normal mode. This is a successful vendor firmware rollback to v040 following the experimental probe, not raw physical NAND/NOR restoration, independent byte-for-byte stock readback, or a test of flash recovery from a bricked device. Tests of audio, individual presets and a post-rollback cold boot remain outstanding.


### Tank Pro — 8 MiB physical NOR backup (experimental, macOS)

Under **Backups → Tank Pro**, choose **Back Up Physical NOR…**. This standalone administrator helper uses the bundled libusb library to claim only USB **4C4A:2942** and requires exact SCSI INQUIRY **WL83 / UBOOT1.00 / 1.00**. No generic USB, flash write or erase interface is exposed.

**Prerequisite: ROM entry is external/manual.** Stock v040 has no verified automatic ROM mode switch. This app deliberately does not install or trigger a modified boot-entry probe. The upstream [v038 boot-state-2 probe runbook](https://github.com/unlikelytheorist/mvave-re/blob/e09e4109bdf192529577d6fa2e14bb1d5dd6f217/tank-pro/BOOTSTATE2_PROBE.md) used modified firmware; that changes what is captured, and its v038 patch must not be used on v040. Do not install a probe in order to obtain an untouched stock image. JieLi documents an external-NOR MISO-low-at-power-on entry mechanism; see the [stock-preserving ROM entry research and validation runbook](docs/TANK_PRO_STOCK_ROM_ENTRY.md). The owner's photos identify U2 GD25Q64ESIG and its datasheet pinout; actual electrical entry and board-level behavior have not yet been validated. If no ROM device appears the helper stops without sending any command to the pedal.

Select:
- `wl83loader.bin` (36,032 bytes), from [JieLi AC792N SDK release/AC792N_SDK_V3, sdk/cpu/wl83/tools](https://gitee.com/embview/fw-AC792_SDK/tree/release/AC792N_SDK_V3/sdk/cpu/wl83/tools). Exact SHA-256 `b2a48064fe659a63975a72ca5031f4b1811d1a8e7f650ea14c8d1b6a04e10461`.
- Your original Tank Pro v040 FWSC (1,326,740 bytes), SHA-256 `6776a69fdef4c502d9e4ce415651e648897d1872e27b7556903cb2d7733f92ec`. Only its validated compiled device config is used, never flashed.

The code checks the full loader hash, JLFV member CRCs, firmware hash, UFW header/table/flash CRCs and compiled config directory/CRC. It patches out all seven loader status-register/erase/program/chip-key write paths in RAM, tests the observed ROM transform, uploads within the bounded RAM window, verifies every block before jump and checks each patch live. It admits only exact 8 MiB SPI NOR IDs EF4017 (Winbond, measured upstream) or C84017 (GigaDevice GD25Q64E, hardware-confirmed on one v040 unit). Unknown or inconsistent IDs fail closed; the manifest records the live reported ID. Reads are 4 KiB in two full independent passes. Both files must have exact lengths, byte equality, nonblank contents and the reviewed compiled config. The private destination folder contains `flash-1.bin`, `flash-2.bin`, `SHA256SUMS.txt` and `tank-pro-physical.json`. Use **Verify Physical Backup…** to recheck. The manifest records whether the captured primary image equals the archived stock v040 image; if a probe or other firmware was installed, the capture is not an untouched stock image. Incomplete/mismatching files are retained with an UNVERIFIED marker.

**Hardware validation (2026-12-16, one Tank Pro v040 / GigaDevice):** After the software ROM-entry test above, Pocket Updater 0.3.47 captured two 8,388,608-byte raw reads. The capture manifest reported `C84017`, both ROM transforms, seven verified RAM patches, and matching compiled config. An independent offline inspection verified ZIP CRCs, both SHA-256 values, byte-for-byte equality of the two reads, and exact matching of the first `0x13C000` bytes to the installed v040 BOOT2PROBE package's raw primary flash member. The decrypted app also matched the patch build exactly. The primary flash region differs from stock by exactly 44 bytes (the expected patch and CRC bytes); the bootloader region is unchanged. Earlier quick-backup styleuser data matched the raw NOR at `0x4BF000`; its live RAM preset table differed from the saved NOR table by 775 bytes over 110 of 120 records, consistent with the distinction between saved flash and live RAM views, but preservation of all live preset state cannot be inferred. No unit-specific dump, hash, preset data or proprietary firmware is published. The test did not validate raw restore, a subsequent cold boot, or NAND capture.

The helper requests a loader reset only after a confirmed jump; scan to verify restart, or power-cycle only after the helper stops. If macOS offers to initialize a disk, click Ignore, never Initialize. A physical NOR backup is unit-specific and may include private data. No looper NAND capture, restore support, unique-unit authentication or automatic ROM entry is provided by the physical reader. A separate experimental software ROM-entry action is described below. Upstream [physical flash research](https://github.com/unlikelytheorist/mvave-re/blob/e09e4109bdf192529577d6fa2e14bb1d5dd6f217/tank-pro/FLASH_DUMP.md) demonstrated the protocol on macOS, and Pocket Updater 0.3.47 has now demonstrated the physical read path on one owner unit. Other devices, raw restoration, and entry from untouched stock firmware remain unverified.

