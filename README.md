# Pocket Updater

Native macOS firmware management for M-VAVE and compatible devices. This standalone project contains the updater only, not custom device firmware, original firmware dumps or private hardware research.

**Current version: 0.3.16 (experimental USB/Bluetooth writer with MIDI handshake diagnostics).** Download compiled packages from the successful [macOS CI runs](https://github.com/zentreq/pocket-updater/actions). The app is ad hoc signed, not notarized. The native build targets macOS 12+; the FM-1 ROM helper requires macOS 14+.

## Features

- USB MIDI device identification, firmware import, SHA-256 verification, and supported Pocket AMP / FM-1 update paths.
- Original firmware backup and supported recovery routes, with explicit model-specific checks.
- Read-only dual-pass 512 KiB SINCO pad extraction for SMC-PAD Pocket and STARRYPAD MINI.
- Experimental AC636N USB MIDI-to-HID firmware installation and standard dual-bank Bluetooth RCSP update transport. Single-bank wireless reconnection and physical pad loader framing remain unverified.

An accepted package or successful CI test is not a guarantee of flashability. Back up your device, use only compatible firmware, and do not disconnect during a write. CPU-view pad backups are not physical ROM recovery images.

## Build and downloads

The public GitHub Actions workflow builds and tests the native app, retains the original icon and helper executables, verifies its signature, runs a non-writing UI smoke test and uploads a versioned ZIP with SHA-256. No private GitHub credentials or private firmware fixtures are needed. See [developer notes](tools/PocketFXSwift/README.md).

## License

GPL-3.0-only for the updater. Third-party notices and build-time dependencies are retained in the source and application bundle. Firmware is obtained separately by the user. No proprietary device firmware or private research archives are included in this repository.
