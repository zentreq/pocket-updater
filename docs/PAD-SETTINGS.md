# Mini-pad preset settings (0.3.17 experimental)

Observed layouts from original CPU-view snapshots and Donner .spm export:
- STARRYPAD MINI 008/010: 4 x 4723 bytes, 112 x 42-byte pad records + 19-byte trailer per profile, USRFLASH 0x79000 / 20 KiB.
- SMC-PAD Pocket 004: 4 x 2931 bytes, 112 x 26-byte records + 19-byte trailer, USRFLASH 0x7b000 / 12 KiB.
- In the captured note-mode records, byte 2 is MIDI note, bytes 5..7 RGB, byte 8 is 255. Unknown fields preserved. No support claim for V100 or other message modes.

Public evidence for SINCO settings commands: https://github.com/spectalive/smc-pad/blob/main/reference/FINDINGS.md and https://github.com/prone/fm1-swapper/blob/main/Packages/FM1Kit/Sources/FM1Kit/SMCPad.swift (full-size SMC-PAD, different layout). USB uses bit-packed SysEx, command 0x23 region 4 status and region 5 settings, 0x22 region 5 RGB. This new original implementation requires a successful full logical settings read and exact matching CPU-view partition before any RGB write. It saves the original settings locally, rechecks identity and current bytes, writes only three-byte RGB fields, requires an OK response and readback after each write, and verifies the entire settings area. No raw-flash write, erase, OTA mode or unknown fields touched. No live mini-pad region-5 access has been validated yet. A blank user partition may require initialization in the vendor editor before live writes are enabled.

Donner Control supplied archive contains a generic Qt host and MIDI/protocol/product-manager plugins; model-specific editor command sequence has not been recovered from it. Settings evidence is from captures and independent MidiSuite research, not a claim of full Donner Control decompilation.

Use Pad Settings -> Open preset for offline profile editing/export; Read connected pad for logical read/cross-check; Import RGB into selected profile; Apply saves backup and writes colors only. Other settings, including mappings and velocity, are preserved but not yet editable. Full RGB readback does not establish persistence after power cycle.
