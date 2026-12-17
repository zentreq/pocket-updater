# Tank Pro WL83 flashing qualification

Status: **STANDARD INSTALLER ENABLED FOR THE GUARDED STOCK v040 / GIGADEVICE C84017 PROFILE; OWNER-REPORTED SUCCESS ON HARDWARE**.

## Release decision (2026-12-17)

The project owner reports that PRCT installation worked flawlessly and requests promotion from experimental to productive use. Tank Studio v0.6 therefore exposes the existing guarded installer in the ordinary build, without a separate experimental artifact or compile-time opt-in. This is a scoped product decision based on an owner-reported successful real-device installation, not an independent hardware certification or a claim that all previous physical release gates passed.

The supported installation path is exactly the existing GigaDevice C84017 (8 MiB) WL83 profile with a byte-exact stock v040 primary, pinned stock and RAM-loader inputs, and a validated 0x13C000-byte raw PRCT with matching protected bytes. No change to device, sector or image admission. Independent WL83 ROM entry/re-entry on the exact unit must be established before installing. The stock software trigger is not a substitute for independent recovery if the application cannot boot. Winbond EF4017 remains backup-only; NAND, other Tank models/revisions, arbitrary raw restores, firmware-to-firmware upgrades from a non-stock primary and recovery after partial writes are not qualified.

## Verified source-level controls

- `Recovery/PRCTInstall.swift`: exact geometry and JEDEC, two matching nonblank physical NOR reads, exact stock primary and boot config, image SHA and protected-tail checks, changed sectors restricted to application region, durable verified backups required before mutation, read-before-erase, blank readback, program readback, two final full NOR reads and SHA checks.
- `Recovery/TankProPhysical.swift`: writer-specific RAM loader profile, command allowlist, sector authorization and payload matching; `mutationStarted` and `mutationFinished` track incomplete transactions; reset blocked after incomplete mutation.
- `Recovery/main.swift`: helper checks privileged arguments, fresh captures and backup readback; on incomplete mutation emits keep-powered diagnostic and avoids USB reattachment.
- `Sources/RecoveryAuthorization.swift`: validates privileged invocation and bundle integrity, requires administrator authorization.
- `Tests/ROM/main.swift`: simulated WL83 sector erase/program and final verification, denied erase without authorization, simulated program-readback failure prevents reset. These are offline simulations, not independent physical qualification.
- `Sources/StudioModel.swift`: explicit critical confirmation, independent ROM recovery and a fresh dual backup are still mandatory. The installer calculates its own plan inside the helper; a separate live dry run is optional.

## Prior evidence

On 2026-12-16 the supplied `TankPro-Lumen-v0.1.3.bin` (1,294,336 bytes, SHA-256 `2db8dc8f01e4bb69c36b261c8695d9cf8796750f37707e752ad580aed66b61f7`) matched the PRCT dry-run image SHA. The dry run planned 287 changed 4 KiB sectors and sent no writes. The new owner report establishes a successful installation, but its exact image SHA, build commit, post-restart test details and private verification log were not supplied in that report; do not infer them from the earlier dry run.

## Outstanding qualification

- Repeatable independent cold-power WL83 re-entry on the exact board, including after interrupted writes, and a verified restoration path.
- USB claim failures, disconnect/power loss, partial erase/program and mismatch handling on real hardware. Do not deliberately induce a destructive failure on the only working pedal.
- Representative hardware and firmware variations beyond the reported successful installation.
- Record the exact tested build, image SHA, dual verification results and post-install boot, identity and audio/MIDI results when available.

Keep both private backups; do not publish raw physical NOR dumps or device identifiers. A verified NOR readback is not a boot result. After a failed mutation, keep ROM powered and do not reset, disconnect or blindly retry.
