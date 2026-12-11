# SINCO OEM firmware inventory (research only)

2026-12-11. No package bytes were obtained in the research session: web binary retrieval failed and the local environment could not resolve the vendor host. All hashes and parsed identities are unknown. No cross-flash approval, device writes or hardware tests. Keep proprietary binaries outside this public repo; its README explicitly excludes them. The collector defaults to a local cache.

## Acquisition

```sh
python3 research/sinco-oem/fetch.py --list
python3 research/sinco-oem/fetch.py --id ziron-station-g-101 --id mvave-blackbox
python3 research/sinco-oem/fetch.py
```

Source URLs are mutable and labels are advertised versions, not parsed identities. Save acquisition JSON and hash-addressed blobs; ZIP members are listed, not executed or extracted. Record historical images separately and pin SHA-256 after manual verification. Do not treat successful download as validation. The script has not been run end-to-end in this environment.

## Regulatory seed groups (not a brand-to-model Cartesian product)

- [2ARCP-BLACKBOX declaration](https://device.report/m/ab0fc44296693ece31afcac7c9da0396014d8ca5fd0f52c97c086710d12444c4): trade names M-VAVE, Leo Jaymz, LEKATO, Ziron, EROK, Btuty, Kmise, Donner, UTIMO, Yuimer, GEAR4MUSIC, Muso, Jam King, Bestone, CASON, SquareMoon; models ANNBLACK BOX, SME1000/300/Mini/500/200/100, Station-G/B, PD36/39/40/43/50/51/52, PocketX, SILVERBOX. This is a declared group, not proof every brand sold every model. Ziron Station G/B also resemble Tank devices; do not assign their firmware family from the declaration alone.
- [2ARCP-TANK-G measurement report](https://device.report/m/8cd5e3ceda184065c64d12ed8ba5c5ff08c83be1ba34587714cb84f74202e20c): M-VAVE, PLAYWELL, Chord, GEAR4MUSIC, Btuty, Thomann, CASON, YUIMER, LEKATO; TANK-G, TANK-B, NANO, GX-4, BX-4.
- [2ARCP-CUBEBABY declaration](https://device.report/m/9dbb8309f3e46d660198b9012ff03011216e929e422ebd6e8d768f50754c7cea): M-VAVE, LEKATO, Btuty, Ziron, BERLIN AUDIO, AZOR, CASON, Getaria, GORILLA, CUVAVE, Guitar Repair Pro, HOEREV, HAZE, ISET, Koobic, Muslady, LAYL, BAIO, UTIMO; CUBE BABY, CUBE BABY AC, CUBE BABY BASS.
- [Full grantee index](https://fccid.io/2ARCP), [Tank Mini exhibits](https://device.report/sinco/tank-mini), [pedal exhibits index](https://device.report/sinco/pedal): further declarations and all brands not yet exhaustively enumerated. Extend to MK-300, TANK-PRO, MINI-X, IRBOX, KPT-PRO, pad/keyboard/controller families and other applicable devices.

## Retail sources and priorities

| Brand | Evidence | Next action |
| --- | --- | --- |
| M-VAVE / CUVAVE | [Sinco](https://www.sincoaudio.com/download), [M-VAVE](https://www.m-vave.com/download), [CUVAVE](https://www.cuvave.com/download) portals | download all available current and historical packages |
| Ziron | [official firmware](https://zironefx.com.br/downloads/): Station G 0.96/1.01, Station B 0.96/1.0; M-EFCS and M-UPGRADE | hash ZIPs and internal FWSC, compare identity and layout |
| LEKATO | [ME-01 SKU M03397](https://lekatodeal.com/en-uk/products/lekato-me-01-multi-effects-processor-guitar-pedal-w-6-effects-modules-80-presets-20-irs) links directly to resource.m-vave.com | get exact factory package and read-only identity; ME-05 is a separate platform |
| Donner | [Pocket X support](https://de.donnermusic.com/pages/download), [OpenPocket](https://github.com/isod89/openpocket) AC791N research | locate branded factory download; check Pocket FM, Pocket AMP, pads separately |
| HOEREV | [download page](https://hoerevmusic.com/download) links M-EFCS and factory restoration guidance | determine exact model and package |
| Remaining brands | declarations only for this pass | find retail model mapping, official download, manufacturer support or owner-authorized backup |

[UltraRig](https://github.com/manuaguirre9/ultrarig) reports Ziron Station G/B not supported, and separates Tank-G v1/v2. [OpenPocket](https://github.com/isod89/openpocket) documents a BlackBox-specific cold-start reset issue and different power initialization behavior, even for apparently related Donner hardware. Shared CPU and regulatory declarations are not sufficient for writes. [Pocket Onyx](https://github.com/28spawn/Pocket-Onyx) is a separate Pocket AMP research lead.

## Admission checklist (future implementation, not enabled)

1. Parse container using existing updater parser, verify format/length/integrity and actual embedded product, loader, version and flash geometry; distinguish archive SHA and inner image SHA. Compare board/hardware IDs, SoC, flash maps, oscillator, pinmux, codec, LCD, keys, power and battery logic, bootloader and calibration partitions.
2. Maintain directional compatibility rows keyed by source identity + board revision + destination package SHA, not a global alias or CPU family. States: unknown, static match, bench verified, blocked. Default deny. Preserve existing authentication and bound-device checks.
3. Require a verified same-unit recovery route and backups; don't overwrite device-specific calibration/identity or boot regions unless independently verified necessary and recoverable. Begin with normal same-model recovery tests, then bench tests of directional cross-model candidates; confirm cold power cycle, audio, input/display/buttons, USB/BLE, battery/charging and rollback. Record exact package and post-reboot identity.
4. Only permit explicit opt-in for bench-verified direction and exact revisions. No global bypass, no automatic firmware writes from the catalogue. Existing public updater policy remains unchanged.

Candidate pairs: Donner Pocket X / M-VAVE BlackBox, LEKATO ME-01 / BlackBox, Ziron Station G/B / corresponding Tank hardware, SILVERBOX / BlackBox (declared only), and Galaxia / Elemental Pro ([board research](https://github.com/zentreq/GalaxiaSDK)). All are blocked by this inventory pending individual evidence.
