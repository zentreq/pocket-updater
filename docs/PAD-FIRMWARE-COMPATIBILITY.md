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
