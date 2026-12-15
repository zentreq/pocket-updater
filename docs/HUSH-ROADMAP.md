# HUSH-I Pro research roadmap

Status: initial read-only development branch, 2026-12-15. No device has been tested. HUSH-I Pro and BLACKBOX packages are never admitted to existing OTA, USB, BLE, ROM backup or recovery write routes. Do not cross-flash.

## Evidence (locally supplied vendor packages)
- HUSH-I-PRO_056 FWSC: 561140 bytes, SHA-256 1480f59b94653b9145b22094ad0552e119f1fa444dac97982cbd11ff1901479c.
- BlackBox_023 FWSC: 676884 bytes, SHA-256 67b087c9bd2aae98f09d63d70a6ab7fbe54826c4389b0dc874a4f183ab84415c.
- Both target AC791N, carry AC791N_STORY, configuration-derived SFC key 0x980F and entry point 0x02000120. Application base 0x4000 vs 0x6000; decoded app bytes 513068 vs 624828. Net app size difference 111760 bytes, not a feature-by-feature allocation.
- HUSH: PRCT end 0x83000, VM 0x83000..0xBE000, BTIF 0xBE000..0xBF000, USR 0xBF000..0xFF000. BLACKBOX: PRCT end 0x9F000, VM 0x9F000..0xBE000, BTIF 0xBE000..0xBF000. BLACKBOX app directory terminates at BTIF; do not infer a USR declaration from unallocated geometry. Both root directories declare key_mac at 0xFF000.
- HUSH exact NUL-terminated CAB/AM2 occurrences 2/2; BLACKBOX CAB/AM2/AM3/AM4/AM5/NAM/LMT counts 8/5/5/5/1/9/8. No runtime support proven by strings.
- pdh.bin and pd40.bin are identical in the supplied Donner editor, SHA-256 e52e2989ce9293f6f5bf86271af895f3127efbe5f3832304c441a1bbf2be29b6. 21 × 8192 bytes; 8 CAB slots, 12 all-FF slots, AM2 Od at 0x28000. pdhbp.bin and pd40bp.bin also identical, SHA-256 e177d8912c6d1a99c7a52b8ba9093e979d6678e61eec3f6b973d1f91d0304440. These are bundled resources, not independently acquired BLACKBOX flash dumps.
- The 506-byte preset resource begins A5 5A and contains 18 consecutive 28-byte records (14 little-endian 16-bit words each), each ending 0x0063. Field meanings and trailer semantics unknown; HUSH Lab reports raw words only.
- The 6144-byte Od payload contains 1536 finite 32-bit floating-point values; neither application contains an exact match for the payload or any of its aligned 64-byte blocks. This supports investigating resource loading separately from application code, not proof of an inference path.
- Package CRCs and unflagged member CRCs, root/app rows, configuration seed and application area/app payload were independently inspected. Flagged ancillary members not decoded. Exact silicon, analog input, screen/pin mapping, hardware protocol, model loading and recovery are unknown.

## Phases and gates
1. **Offline inspection**: HUSH Lab reports package SHA, directory and app CRC checks, addresses, marker counts, PDH/PD40 resource headers and BP preset records. Synthetic isolation tests and optional locally obtained FWSC fixtures. macOS build/CI required before claiming UI qualification.
2. **Identity only**: use existing USB identity request; capture full endpoint inventory, real normal-mode reply and exact HUSH identity on a physical guitar. No new command, loader entry or broadened OTA allowlist. Reject ambiguous ports. Investigate BLE independently without pairing or OTA changes.
3. **Backup**: capture vendor read protocol, validate read-only semantics and bounded extent before implementation. Two independent identical reads, layout/CRC checks, distinguish CPU-view vs physical flash. Establish same-unit restoration and nonbooting recovery path before any write.
4. **IR/presets**: capture vendor editor read/export traffic, compare device readback with local resource bank, document slot offsets and checksums; offline import/export validation first. Device writes only after same-unit backup and proven rollback, separate explicit consent and readback.
5. **AM2**: identify reference to Od and actual signal path via function-level analysis and observed editor behavior; confirm existing engine accepts compatible AM2 without changing hardware initialization. First compare offline with independently acquired known-compatible models. Do not assume AM3/AM4/AM5/NAM support. No speculative command sends.
6. **Official updates**: capture HUSH-specific transport/loader behavior and test exact stock same-model packages with explicit checksums, identity and recovery. No cross-model admission. Preserve existing AMP/FM1/pad gates and run regression tests.
7. **Pocket FX HUSH target**: independently map audio codec, clocks, GPIO/ADC controls, display, battery, tuner, USB/BLE, memory timing and boot path. Port DSP only after safe hardware and recovery qualification; preserve provenance and redistribution rights.

## Parallel source-based firmware track (HUSH BSP)

Source work need not wait for stock AM2 management or physical backup. Hardware execution and any installation still require independently verified HUSH recovery and board evidence.

- Start with the existing Pocket FX pinned Pendel application/BSP baseline (Pendel be86aebf74c1342734f8c9b411170b4562b82667, pendel-bsp 0d2e8755210ce4b8f3e4607bd646c0cc1ca8bdcb). Compare current felucca-bsp's separate boards/fm1, boards/pocketamp and boards/galaxia drivers. Reuse shared AC79 chip code; do not assume any existing board driver or loader is compatible.
- Keep a new HUSH board profile and separate target identity. First host-only application and control abstraction, with mock display/ADC/buttons/audio and no flashable artifact. Then link a diagnostic ELF with explicit memory bounds after reconstructing the HUSH linker map; hardware outputs remain disabled until pins, rails, clocks, reset, codec and mute behavior are verified. No existing package builder or loader should be used unmodified for HUSH.
- Fresh offline inspection of supplied stock isd_config.ini records: HUSH and BLACKBOX both encode OSC_FREQ=24000000, SYS_CLK=360000000, HSB_DIV=1, LSB_DIV=2, ENABLE_SDRAM=0. HUSH config revision string 2_1_0_0, RESET PB01_08_0; BLACKBOX 4_1_0_0, RESET PB01_00_0. These are configuration values, not physical measurements; SDRAM disabled at boot does not prove absence of RAM. Preserve HUSH-specific stock boot/config and protected regions until independently validated.
- Map exact display controller, dimensions, interface, reset; each rotary control's ADC/encoder type, switches; piezo input and preamp, audio codec/DMA, jack/output/mute, battery/charging, and USB endpoints. Use FCC internal photographs (FCC ID 2AV7N-HUSH-IPRO), stock firmware and physical measurements; no guessed pin assignments.
- First bring-up after recovery qualification: minimal identity/diagnostics, display, inputs, conservative muted audio initialization then unity dry path; measure clipping, latency, CPU, memory and output level. Add tuner, EQ, IR, delay/reverb, then port selected Pocket FX algorithms. Keep physical MASTER as volume until verified. Stock AM2 investigation remains separate; no vendor neural code or model bytes distributed.
- References: https://github.com/hugelton/felucca-bsp ; https://github.com/hugelton/pendel-bsp ; https://github.com/zentreq/pocket-fx/blob/main/firmware/README.md ; https://github.com/jvitkauskas/pi32v2-isa . Licenses: existing Pendel/Pocket FX GPL-3.0-only, BSP MPL-2.0; preserve attribution and file-level obligations.

## Local verification
From tools/PocketFXSwift on macOS, set POCKET_HUSH_FIXTURE and POCKET_BLACKBOX_FIXTURE to paths of independently obtained raw FWSC files, then run bash build.sh. Standard CI runs synthetic tests without vendor images. HUSH Lab accepts a raw FWSC or standalone 172032-byte resource BIN or 506-byte BP BIN; extract the supplied archive locally. The existing firmware tab remains installation-oriented and rejects these packages.

No proprietary binaries, private data, captures or models committed. No release/version bump or merge requested at this stage.
