# Pad firmware compatibility and recovery observations

## Tested 2026-12-09: Donner STARRYPAD MINI

The official V010 update installed successfully. After that update macOS CoreBluetooth reported "Peer removed pairing information" when attempting to connect to the pad, even though advertisements remained visible. Forgetting the device in macOS Bluetooth settings and reconnecting resolved the pairing problem. This is a useful first troubleshooting step before assuming a radio or firmware fault.

A reconstructed V008 FWSC derived from an original CPU-view backup and a V010 template was then successfully installed by **SincoOTA 2.0.0 over Bluetooth**. SincoOTA reported firmware version 8, and a new Pocket Updater two-pass readback independently verified equality with the original 151552 protected firmware bytes (boot, application and resources). Both new 524288-byte readbacks matched. Persistent data was not restored byte for byte: 26011 bytes outside the protected region differed, including USRFLASH, VM, BTIF, EXIF and USRTRIM. Thus firmware restoration is demonstrated on the tested device, not full raw flash recovery, preset restoration or all hardware revisions.

The reconstruction retained original template loader and ancillary members while restoring the two image entries. Firmware packages, original dumps and private capture evidence are not distributed here.

## Transport observations

| Path | Observed outcome |
|---|---|
| Pocket Updater private USB MIDI identification/readback | Successful |
| M-UPGRADE v3.11.1211 file import | Generic invalid OTA metadata error for both reconstructed V008 and official Pocket V100 |
| SincoOTA file-selection checkmark | Not evidence of valid firmware; incomplete archival files can also be selected |
| Pocket Updater 0.3.15/0.3.16 native USB MIDI-to-HID entry | Timeout; after the legacy upgrade-mode command was submitted to CoreMIDI, no received packets or requests and no firmware bytes served |
| SincoOTA Bluetooth V010 to reconstructed V008 | Successful; post-install protected CPU-view readback exact |
| Pocket Updater native BLE writer | Hardware installation still unverified; single-bank loader reconnection not implemented |

The USB timeout is not evidence that the file is corrupt. Do not retry destructive operations on alternate MIDI ports or bypass target checks. Related upstream legacy handshake observations: [open-smc-pad-pocket](https://github.com/DRCRecoveryData/open-smc-pad-pocket/blob/f84ab27447431dfa19af9b9e7159e613cd7f7736/docs/sinco-protocol.md).

## SMC-PAD Pocket V004

A complete experimental same-model V100-template reconstruction is structurally validated offline. Its original protected extent is 0x25000 versus V100's 0x34000; changing the primary image length requires relocating later container entries and recalculating the header and directory integrity fields. The newer V100 loader and ancillary metadata have not been independently proven compatible with the older partition map. Do not treat this candidate as verified recovery media. No new firmware-admission allowlist entry is granted merely by this result, and no proprietary firmware or private readback is published.

Successful macOS CI verifies software compilation and offline tests, not physical flashing. The hardware result above concerns SincoOTA installation and Pocket Updater readback, not native USB or BLE writing.

## 0.3.18 experimental cross-model and topology diagnostics

SincoOTA 2.0.0 displayed `Upgrade not started: The firmware does not match the device model` during a cross-model attempt. This establishes vendor-app refusal before upgrade, not the underlying device eligibility policy. Native updater now exposes read-only RCSP target info independent of a selected firmware and logs raw topology attributes. Its optional host-side cross-model policy only admits reviewed Donner V008/V010 hashes on Pocket V004, with separate explicit consent; default same-model and USB behavior unchanged. V100 cross-model, arbitrary packages, device refusal and unsupported single-bank topology remain blocked. No model spoofing, authentication bypass, or physical write test. Single-bank BLE reconnection is the remaining transport research gate.

## 0.3.19 single-bank BLE implementation

Public Jieli SDK 2.2.0 (commit 6db11194ba53e9f0caf08321bbbd683a7d904d60) defines attribute 08 as double-bank flag, needs-loader flag, optional single-bank OTA way; attribute 09 byte 0 is mandatory-upgrade flag. Normal single-bank topology with loader: E1/E2 eligibility then device-driven E5 loader reads, E6=0x80, route 0x0B with [0,0] (BLE and public SDK legacy reconnect default). Without loader download, route follows eligibility. Acknowledged route triggers bounded reconnect only to original CoreBluetooth UUID; fresh 03 must report [0,0] and mandatory=1 before E3 and final E5/E6 transfer. No firmware success on loader status. Changed UUID/MAC matching, vendor-specific pairing and no-ack route are not implemented. Unsupported cases stop; no arbitrary peer selection. This is a conservative public-protocol implementation, not a byte-for-byte reproduction of a vendor capture. Explicit single-bank opt-in; USB/default dual-bank behavior unchanged. No proprietary executable or captures published. Simulation and macOS build do not establish physical acceptance or recovery.

### Vendor-binary corroboration and address-bound route

Static inspection of SincoOTA 2.0.0/build 200: native `cmdOTA_Route:withOtaReconnectType:Result:` sends opcode 0x0B with sequence and the two arguments; `otaPartitionSingle:` invokes it with BLE=0/new reconnect=1. `updateRelinkType:` selects MAC reconnect for result 1, UUID otherwise. The SDK's manufacturer-data helper searches bytes `41 54 4f 4c 4a` (ATOLJ), skips one byte and reverses the following six bytes. The independent implementation requests attribute 17 (BLE address from public SDK), requests the newer route only when that address is available, scans for exact matching manufacturer data on result 1 and refuses ambiguous peers. Result 0 uses original UUID; fresh mandatory-loader feature query remains mandatory. No name/RSSI matching. New route evidence supersedes the same-UUID-only limitation above. No hash-pair implementation, changed-address hardware trace, or physical validation yet.

## 0.3.20 native Jieli hash-pair

Public Jieli SDK 2.2.0 at commit 6db11194ba53e9f0caf08321bbbd683a7d904d60 provides the default hash transform. Static SincoOTA 2.0.0 inspection confirmed identical default protocol parameters and lookup tables; native inputPairData compares its locally computed response before sending the completion token. Native reset is RCSP 06 with sequence FF and payload 01. New independent Swift implementation uses the default public parameters, random 16-byte challenge, strict expected-response comparison, exact completion token, bounded frame reassembly and timeout, with fresh session after loader reconnect. It also responds to an incoming challenge without treating that as proof of the peer. Pairing failure ends the session rather than proceeding with RCSP. No unit-specific keys, captured challenges or vendor binaries published. Public SDK reference-vector tests and malformed/early-pass/replay rejection tests included. The fixed shared default is a compatibility mechanism, not strong identity authentication. No physical pairing or OTA verified yet.

## 0.3.21 vendor-neutral Bluetooth laboratory admission

Goal: convert compatible rebranded M-VAVE/SINCO hardware to original M-VAVE firmware, with reverse conversion. Explicit laboratory mode now admits complete AC636N FWSCs regardless of vendor/model/version, with valid file SHA-256, normal live SINCO identity, validated loader, decoded logical member CRCs and non-overlapping allocated extents, explicit physical compatibility/recovery consent. Offset-dependent ancillary cipher is checked in 32-byte blocks. Known invalid and incompatible research variants remain refused. Unknown vendor names require both known SINCO/RCSP GATT profiles for identity query. Normal same-family approved updates and USB policy unchanged. V100 is not denied on brand grounds, but its layout differs; no approval to flash it. No support claim for other chip families. Host admission does not override device eligibility, topology or pairing. V004 reconstruction remains hardware-unverified. No firmware binaries published or flashed. Regression tests include both directions and synthetic third vendor, malformed CRC/allocations, wrong chip, missing consent and normal-policy rejection. macOS build pending.
