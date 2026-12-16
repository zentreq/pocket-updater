# Pocket Updater

[![Pocket Updater macOS](https://github.com/zentreq/pocket-updater/actions/workflows/macos.yml/badge.svg)](https://github.com/zentreq/pocket-updater/actions/workflows/macos.yml)

Native macOS firmware management for M-VAVE and compatible devices. This standalone project contains the updater only, not custom device firmware, original firmware dumps or private hardware research.

**Current version: 0.3.48 (experimental Tank Pro NOR restore planning; physical writes locked).** Download compiled packages from the successful [macOS CI runs](https://github.com/zentreq/pocket-updater/actions). The app is ad hoc signed, not notarized. The native build targets macOS 12+; the FM-1 ROM helper requires macOS 14+.

## Features

- USB MIDI device identification, firmware import, SHA-256 verification, and supported Pocket AMP / FM-1 update paths.
- Experimental native read-only physical backup for `TANK-Gv2_097` and `TANK-Bv2_099` / `TANK-B2_099`, with dual-pass comparison and SFC/JLFS validation. No Tank firmware write or restore support. GHR AMBIENT was tested upstream only on Tank-G v2 097; Tank-B is not a GHR installer/restore target. macOS hardware validation pending.
- Original firmware backup and supported recovery routes, with explicit model-specific checks.
- Read-only dual-pass 512 KiB SINCO pad extraction for SMC-PAD Pocket and STARRYPAD MINI.
- Experimental Cube Baby AC V0.0.1 (`0x4FCE`) native USB MIDI backup: three presets, eight IR sectors and optional dual-read 512 KiB bank 0 memory view. No firmware write, erase, restore or ROM mode; not a verified physical recovery image.
- Experimental AC636N USB MIDI-to-HID firmware installation and standard dual-bank Bluetooth RCSP update transport. Experimental UUID/address-bound single-bank reconnection implemented; hardware loader framing and pairing remain unverified.

An accepted package or successful CI test is not a guarantee of flashability. Back up your device, use only compatible firmware, and do not disconnect during a write. CPU-view pad backups are not physical ROM recovery images.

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


### Tank Pro — Restore Physical NOR (experimental dry run, native Apple Silicon)

Under **Backups → Tank Pro**, choose **Restore Physical NOR…**. Select the original verified backup *folder* from your own physical pedal, containing both `flash-1.bin`, `flash-2.bin` and `tank-pro-physical.json`. A standalone BIN or FWSC is not accepted. The restore planner is restricted to GD25Q64E / JEDEC C84017 / 8,388,608 bytes. Normal read-only backup still supports the previously reviewed Winbond chip.

- **Compare Existing Folders** requires no pedal or administrator authorization; compare two validated complete captures and save a private JSON report. Use the actual installed firmware when interpreting changes: a BOOT2PROBE dump is not a stock dump.
- **Fresh Dual Read** starts only when the pedal already enumerates as WL83 ROM (4C4A:2942). Select the pinned vendor loader and exact stock v040 FWSC, then authorize the unchanged fully patched read-only helper. Two independent complete reads are saved, verified, and compared to the selected target. The fresh backup directory contains `restore-plan.json` with current/target SHA-256, changed and protected 4 KiB sector addresses, and whether a fresh dual read was performed.
- Compare all 2,048 sectors. A difference in any protected sector blocks the entire restoration, not just that sector. Conservative allowlist: aligned sectors within `0x005000–0x13bfff` or `0x204000–0x7fefff` only. All other sectors are read-only, including bootloader/config, intervening device-specific system regions and the final chip-key sector. This is a conservative v040 layout assumption pending independent recovery and write qualification; no unique-device identity is proven by the ROM.
- The Swift transaction engine is exercised using a simulated NOR transport: strict JEDEC and capacity, fresh matching full reads, an independently verified saved rollback prerequisite, differential sector erase/program, blank-check after erase, immediate byte comparison after program, and two full final reads against the target. Failure stops at once; no whole-chip erase, OTP operations, blind retries or automatic rollback. No physical transport implements its erase/program interface in this build.
- **Live erase/program is intentionally unavailable.** The current RAM loader still has all seven safety patches (including erase/program and key/OTP handlers); the host's read-only command whitelist is unchanged. Before adding an actual write transport, verify an independent ROM-entry/recovery method with stock firmware and qualify the exact WL83 GigaDevice erase/program protocol on sacrificial hardware. Installing BOOT2PROBE and restoring via the vendor FWSC updater does not establish recovery from an interrupted physical erase. No preference or CLI switch unlocks live writing.

Keep raw dumps and reports private. Never publish unit-specific NOR images. Native ARM64 CI rejects non-ARM64 runners and verifies the architecture of the app, helpers and libusb. Use the `tank-pro-nor-restore` development branch, not main, until build and hardware qualification.

### Tank Pro — 8 MiB physical NOR backup (experimental, macOS)

Under **Backups → Tank Pro**, choose **Back Up Physical NOR…**. This standalone administrator helper uses the bundled libusb library to claim only USB **4C4A:2942** and requires exact SCSI INQUIRY **WL83 / UBOOT1.00 / 1.00**. No generic USB, flash write or erase interface is exposed.

**Prerequisite: ROM entry is external/manual.** Stock v040 has no verified automatic ROM mode switch. This app deliberately does not install or trigger a modified boot-entry probe. The upstream [v038 boot-state-2 probe runbook](https://github.com/unlikelytheorist/mvave-re/blob/e09e4109bdf192529577d6fa2e14bb1d5dd6f217/tank-pro/BOOTSTATE2_PROBE.md) used modified firmware; that changes what is captured, and its v038 patch must not be used on v040. Do not install a probe in order to obtain an untouched stock image. JieLi documents an external-NOR MISO-low-at-power-on entry mechanism; see the [stock-preserving ROM entry research and validation runbook](docs/TANK_PRO_STOCK_ROM_ENTRY.md). The owner's photos identify U2 GD25Q64ESIG and its datasheet pinout; actual electrical entry and board-level behavior have not yet been validated. If no ROM device appears the helper stops without sending any command to the pedal.

Select:
- `wl83loader.bin` (36,032 bytes), from [JieLi AC792N SDK release/AC792N_SDK_V3, sdk/cpu/wl83/tools](https://gitee.com/embview/fw-AC792_SDK/tree/release/AC792N_SDK_V3/sdk/cpu/wl83/tools). Exact SHA-256 `b2a48064fe659a63975a72ca5031f4b1811d1a8e7f650ea14c8d1b6a04e10461`.
- Your original Tank Pro v040 FWSC (1,326,740 bytes), SHA-256 `6776a69fdef4c502d9e4ce415651e648897d1872e27b7556903cb2d7733f92ec`. Only its validated compiled device config is used, never flashed.

The code checks the full loader hash, JLFV member CRCs, firmware hash, UFW header/table/flash CRCs and compiled config directory/CRC. It patches out all seven loader status-register/erase/program/chip-key write paths in RAM, tests the observed ROM transform, uploads within the bounded RAM window, verifies every block before jump and checks each patch live. It admits only exact 8 MiB SPI NOR IDs EF4017 (Winbond, measured upstream) or C84017 (GigaDevice GD25Q64E, hardware-confirmed on one v040 unit). Unknown or inconsistent IDs fail closed; the manifest records the live reported ID. Reads are 4 KiB in two full independent passes. Both files must have exact lengths, byte equality, nonblank contents and the reviewed compiled config. The private destination folder contains `flash-1.bin`, `flash-2.bin`, `SHA256SUMS.txt` and `tank-pro-physical.json`. Use **Verify Physical Backup…** to recheck. The manifest records whether the captured primary image equals the archived stock v040 image; if a probe or other firmware was installed, the capture is not an untouched stock image. Incomplete/mismatching files are retained with an UNVERIFIED marker.

**Hardware validation (2026-12-16, one Tank Pro v040 / GigaDevice):** After the software ROM-entry test above, Pocket Updater 0.3.47 captured two 8,388,608-byte raw reads. The capture manifest reported `C84017`, both ROM transforms, seven verified RAM patches, and matching compiled config. An independent offline inspection verified ZIP CRCs, both SHA-256 values, byte-for-byte equality of the two reads, and exact matching of the first `0x13C000` bytes to the installed v040 BOOT2PROBE package's raw primary flash member. The decrypted app also matched the patch build exactly. The primary flash region differs from stock by exactly 44 bytes (the expected patch and CRC bytes); the bootloader region is unchanged. Earlier quick-backup styleuser data matched the raw NOR at `0x4BF000`; its live RAM preset table differed from the saved NOR table by 775 bytes over 110 of 120 records, consistent with the distinction between saved flash and live RAM views, but preservation of all live preset state cannot be inferred. No unit-specific dump, hash, preset data or proprietary firmware is published. The test did not validate raw restore, a subsequent cold boot, or NAND capture.

The helper requests a loader reset only after a confirmed jump; scan to verify restart, or power-cycle only after the helper stops. If macOS offers to initialize a disk, click Ignore, never Initialize. A physical NOR backup is unit-specific and may include private data. No looper NAND capture, restore support, unique-unit authentication or automatic ROM entry is provided. Upstream [physical flash research](https://github.com/unlikelytheorist/mvave-re/blob/e09e4109bdf192529577d6fa2e14bb1d5dd6f217/tank-pro/FLASH_DUMP.md) demonstrated the protocol on macOS, and Pocket Updater 0.3.47 has now demonstrated the physical read path on one owner unit. Other devices, raw restoration, and entry from untouched stock firmware remain unverified.
