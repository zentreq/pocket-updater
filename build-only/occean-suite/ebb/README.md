# OCCEAN EBB 921 — isolated experimental candidate

Do not merge into updater main. The 920 baseline is unchanged at commit 0622a2ae351c6ea1d9662ae6183f054e0073f348. Only public independently authored MIT source and pinned public SDK/toolchain/package fixtures enter this workflow. Build-only CI: strict host and sanitized tests, PI32v2 native link accounting, clean identical-path rebuild comparison of app/ELF/report, original Pro Lab 901 app hash, deterministic FWSC packaging, container structure/CRC/app and SDK installer admission. No auto flash, no release, no physical qualification or timing claim.

## 921 experiment
- Short tap left toggles wet; short tap right latches/releases the rolling capture. Taps act on release to disambiguate long presses.
- Hold left for 600 ms to latch/cancel wet freeze (green pulses). Turning wet off clears freeze. Freeze gates input; holds delay time at integer samples and fades to near-unity bounded feedback; reverb uses decaying hold. It is not infinite.
- Hold right for 600 ms to switch between Play and Texture pages (red pulses/inverts for 125 ms each 500 ms). Short taps still work. Page selection does not toggle the loop. Each bank retains its values; pickup requires reaching/crossing its stored knob value or within 24 ADC codes. No persistent settings.
- Play top left length, top right wet level, lower left loop level, lower centre time, lower right cross. Selector still 3 rate rows × 3 wet columns, always live. Third wet column now mixes octave-up overlapping two-head delay with ETHER reverb, using existing delay memory.
- Texture top left grain size, top right grain blend, lower left return drive, lower centre feedback/reverb decay, lower right linked virtual clock/crush. Initial 34% size, 0% grain, 0% drive, 50% decay, 0% colour. Grain density/spread fixed; separate physical clock transport and reactive slices are future work. G/F/T console commands toggle grain/freeze/page; C/M/P remain.
- Exact dry passthrough with both returns off, no codec-rate change, no extra large audio buffer. Per-mode stimulus/energy test, all nine positions, both banks, hold gate, bounded stress and prior core regression. Tests are synthetic not subjective tone or hardware ISR measurements.

The experimental app identity is SDK-Galaxia_921 and USB product Galaxia EBB Lab 921. Firmware candidate name OCCEAN-EBB-Lab-921-UNTESTED.fwsc. Do not overwrite or rename 920.
