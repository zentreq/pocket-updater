# Sound Library (experimental, read-only)

The native sidebar's Sound Library page inspects locally obtained factory resource files, not a connected pedal. No firmware, vendor binaries, factory presets, raw backups, or model banks are bundled. Nothing in this page sends MIDI or changes the existing firmware admission or device-write policy.

## Preset inspection

Choose the format and open an extracted native .bin bank. The inspector checks the exact length and observed header/trailer, then lists zero-based records and offsets. These checks do not prove model identity, preset validity or installability.

| Selected format | Geometry | Envelope |
| --- | --- | --- |
| Tank G/B / Station G/B | 36 × 21 B | A5 5A prefix |
| Pocket AMP / Blackbox / SK17 | candidate 80 × 92 B | PATCHEND + 2 trailing bytes |
| Tank Pro | 120 × 388 B | PATCHEND |
| MK20 / URM-500 | 150 × 412 B | PATCHEND |
| MK300 / URM-1000 | 160 × 448 B | PATCHEND |

The last three formats display an ASCII name candidate from the first 20 bytes when printable; unknown encodings are left blank. The Pocket record geometry remains inferred from size, not independently decoded. Model identities and sound-parameter layouts are not inferred from a filename or from record size. Unknown bank formats remain unsupported.

## Amp/cabinet inspection

Select Amp / cabinet markers and open a bank. Aligned AM2, AM3, AM4 and CAB NUL-terminated marker candidates are listed with offsets and optional printable name prefixes. The scan is at 4 KiB boundaries; repeated headers and incidental matches are possible, including in non-model resources. It is not a validated slot parser, does not decode IR sample data, and cannot determine the model generation solely from a filename. The file is bounded to 16 MiB. Equal-sized comparison counts differing bytes; it does not convert or align fields.

## MIDI reference

The URM-1000 calculator generates hexadecimal MIDI CC and banked PC messages for the 31 individually documented controls in its v1.0 manual dated 2026-02-10. The overview's range 0–71 does not establish meanings for undocumented controls. Standard channel numbering is 1–16 (B0/C0 corresponds to channel 1). Bank select CC0 precedes PC; values 0 and 127 select banks 0 and 1. Address range 0–255 does not prove that 256 preset slots exist. This is not the Tank Pro MIDI map. Messages are displayed only.

## Testing

The build script compiles and runs the standalone Foundation-only core tests using synthetic, independently generated fixtures. They cover all five geometries, bounds, bad magic/trailers, short buffers, marker alignment and names, comparison, documented CC count, banked addressing and invalid MIDI inputs. Public CI requires no proprietary resources.

Local Swift 6 Linux compilation in Swift 5 language mode and core tests passed on 2026-12-12. Git blob IDs of the compiled core and test files were checked against this branch. Private user-supplied local factory resources were also exercised: 25 unique supported preset banks (6 Tank/Station, 9 Pocket/Blackbox/SK17, 1 Pro, 5 MK20, 4 MK300), 29 amp/cabinet marker banks, and one drum-related negative classification example with four aligned marker candidates. Eleven additional unique resources were not parsed (unsupported layouts and drum data). No proprietary fixture copied to the public repository. These checks establish parsing of observed layouts, not semantic validity, real device compatibility or hardware testing. macOS SwiftUI compilation and UI verification remain pending.

Optional local fixtures can be passed as format index/path pairs (0 Tank, 1 Pocket, 2 Pro, 3 MK20, 4 MK300) or markers/path pairs to the test executable. Keep private assets outside the public source tree and CI.

Next: explicit model and board revision profiles, record-by-record structural diff and documented field decoding, per-slot model/IR geometry and validated formats, offline metadata export, then separately verified read-only device sessions. Conversion, resource writing, cross-model flashing and firmware admission are out of scope for this change.
