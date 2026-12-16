# Tank Pro WL83 flashing qualification

Status: **OFFLINE CODE REVIEW COMPLETE; PHYSICAL WRITE NOT QUALIFIED; DEFAULT BUILD WRITE-LOCKED; EXPERIMENTAL BUILD OPT-IN AVAILABLE**.

Reviewed on 2026-12-16 after merge of `tank-studio-macos` into `main`.

## Verified source-level controls

- `Recovery/PRCTInstall.swift`: `hardwareWritesEnabled=false` by default, `true` only with the compile-time `TANK_STUDIO_EXPERIMENTAL_FLASH` flag; strict GigaDevice JEDEC `0xc84017` / 8 MiB, two matching nonblank physical NOR reads, exact stock primary and boot config, image SHA and protected-tail checks, changed sectors restricted to application region, durable verified backups required before mutation, read-before-erase, blank readback, program readback, two final full NOR reads and SHA checks.
- `Recovery/TankProPhysical.swift`: writer-specific RAM loader profile, command allowlist, sector authorization and payload matching; `mutationStarted` and `mutationFinished` track incomplete transactions; reset blocked after incomplete mutation.
- `Recovery/main.swift`: helper checks privileged arguments, fresh captures and backup readback; on incomplete mutation emits keep-powered diagnostic and avoids USB reattachment.
- `Sources/RecoveryAuthorization.swift`: validates privileged invocation and bundle integrity, requires administrator authorization.
- `Tests/ROM/main.swift`: simulated WL83 sector erase/program and final verification, denied erase without authorization, simulated program-readback failure prevents reset. These are **offline simulations**, not proof of device write reliability.
- `Sources/StudioModel.swift`: installation remains gated by `hardwareWritesEnabled` and user confirmation.

## Firmware identity

User-supplied `TankPro-Lumen-v0.1.3.bin`: 1,294,336 bytes, SHA-256 `2db8dc8f01e4bb69c36b261c8695d9cf8796750f37707e752ad580aed66b61f7`. Matches the PRCT dry-run image SHA. The dry run planned 287 changed 4 KiB sectors and sent **no writes**.

## Physical release gates — NOT PASSED

1. Independently demonstrate repeatable **cold-power WL83 ROM entry and re-entry** on the exact hardware, including after interrupted loader sessions, without relying on BOOT2PROBE or a working application.
2. Resolve/qualify macOS `libusb -99` claim failures and privileged USB ownership, including permission prompts, kernel-driver state, timeout/disconnect recovery, and a documented abort path.
3. Validate real `0xfb01` erase and `0xfb04` program framing, completion acknowledgements, timing, sector boundaries, and readback behavior on a **recoverable sacrificial device or noncritical test region**, with independent verification. Never first-test destructive commands on the only working pedal.
4. Exercise failure injection: lost USB, lost power, partial erase, partial program, mismatch, changed-before hash; prove no automatic reset or unsafe retry, and document physical recovery.
5. Demonstrate a complete write, dual full-flash verification, successful cold boot, firmware identification, and audio/MIDI functionality on representative hardware.
6. Confirm build/test workflow passes on `main`; record the exact build commit, test logs, firmware SHA, and device profile. Maintain explicit opt-in and backups.

## Release decision

**NO-GO** for enabling `hardwareWritesEnabled` or offering live installation. The existing code is a candidate implementation, not hardware-qualified. Only flip the gate after independent evidence for all physical gates, with review of error handling and tested restoration. Do not publish raw physical NOR dumps or device identifiers.

## Experimental build for supervised qualification (not a release)

The standard GitHub Actions artifact remains **read-only**. On a Mac with Xcode command line tools, a deliberate local build can enable the existing guarded physical installer in **both the app and its privileged helper**:

```bash
cd TankStudio
TANK_STUDIO_EXPERIMENTAL_FLASH=I_ACCEPT_HARDWARE_RISK bash build.sh
```

This produces a **dangerous experimental** application. It does **not** make WL83 erase/program or independent ROM re-entry qualified. It preserves fresh stock matching, exact image SHA and protected-tail checks, two durable NOR backups, fresh in-transaction plan SHA, one-shot sector authorization, per-sector readback, dual full-flash verification, administrator authorization and critical confirmation. Before testing any write, establish independent cold-power ROM recovery and a verified restoration path; avoid using the only working pedal as a first destructive test target. If any mutation fails, keep ROM powered and do not reset/disconnect until recovery is planned. The user must choose to accept this risk; no flashing was executed by this code change.

## Automated per-install checks (2026-12-16)

Experimental install now performs its own fresh two-pass physical NOR capture and on-disk verification, validates exact stock and image SHA, calculates the sector plan from that capture, writes only the approved application sectors, checks each erase and program readback, and verifies the entire 8 MiB NOR twice. A **separate user-triggered dry run and manually transferred before-SHA are no longer prerequisites**. `--tank-pro-install-prct` takes the explicit `--confirm-independent-rom` token; the GUI still requests an explicit critical-risk confirmation and macOS administrator authorization. The user must still select an empty private backup directory. These changes have **not** been hardware-qualified or proven by a successful CI build yet.
