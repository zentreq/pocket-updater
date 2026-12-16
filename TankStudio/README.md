# Tank Studio (macOS, Apple Silicon)
Independent SwiftUI companion for the M-VAVE Tank Pro, an interoperability project. No Lumen executable, firmware image, vendor visual assets, or proprietary implementation code is included. macOS 14+; native arm64. Use privately; hardware validation remains outstanding.

## Build
Install Xcode command line tools (`xcode-select --install`) and Python 3 for the build-time dependency fetch. Then run `bash build.sh`. The script downloads the pinned arm64 libusb wheel and includes its matching upstream source and licence; no Homebrew libusb installation is required. It supports Intel or Apple Silicon macOS build hosts; the delivered executable, backup helper and libusb library are always verified arm64. The output is `build/Tank Studio.app`, ad hoc signed, not notarized. Choose Open from Finder if macOS requires confirmation. No Windows, Electron, Python runtime, or Rosetta is required by the delivered app. On Intel CI, offline tests execute on the host and the arm64 bundle is cross-compiled and architecture/signature checked; no arm64 runtime or pedal hardware test is claimed.

## Workflows
1. Connect a single Tank Pro directly via USB, close all other MIDI software, save any unsaved pedal changes. Choose Scan & identify.
2. On stock 040/038, Quick backup saves two independent matching preset/name/settings captures (logical data only). For an original physical dump use Recovery: verify stock v040 and the reviewed wl83loader.bin, explicitly enter ROM, observe 4C4A:2942, select a new folder for the two 8 MiB reads. Do not mount, initialize, or format the recovery USB disk. The helper requires an administrator prompt. Power cycle when done.
3. Choose Image inspection and import the supplied Lumen PRCT and exact stock v040 FWSC. This verifies CRCs and produces a sector comparison. It does NOT write firmware. Use the actual same-unit backup for any future write planning. Stock FWSC can also be inspected.
4. An already installed Lumen device can be identified and its rig/slots, parameter metadata and presets read. Explicit apply, bypass, load, scene recall and save actions are supported; each action checks the correlated response and refreshes the rig. Save is a persistent operation. Never retry a timed-out mutation without reconnecting and inspecting current state.
5. The app does not yet install Lumen firmware or restore flash, does not back up the separate NAND / looper samples, and is not a full replacement for every Companion editor tab. No standalone MIDI-note synth support is inferred.

See Documentation/ANALYSIS.md for exact findings and provenance. The native WL83 reader is reused from the user's GPL-3.0 Pocket Updater; its original public attribution is retained. The rest of the app is original Swift and implements protocol facts, not the Lumen implementation or UI.

## Local tests
`bash build.sh` runs offline Swift protocol and firmware tests plus the existing WL83 offline transport simulations. No test accesses a pedal.
