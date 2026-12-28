# Pocket Updater 0.3.52 experimental build record

Date: 2026-12-28. Native application source: [`2aa4bf77ef85cf6046dd1d53f56c78100f341e7f`](https://github.com/zentreq/pocket-updater/commit/2aa4bf77ef85cf6046dd1d53f56c78100f341e7f), public branch `feature/galaxia-051-crossflash-hush`.

- [Successful macOS run #151](https://github.com/zentreq/pocket-updater/actions/runs/52356966517) and [full job log](https://github.com/zentreq/pocket-updater/actions/runs/52356966517/job/161938832130).
- [Download Pocket-Updater-0.3.52-Experimental](https://github.com/zentreq/pocket-updater/actions/runs/52356966517/artifacts/18077510156), Apple Silicon arm64. Artifact is an outer ZIP containing the application ZIP, its SHA-256 sidecar, and smoke-test screenshot.
- Outer GitHub artifact size: 4,085,495 bytes; SHA-256 `ca5772ed4f2f7753b5a902d581d0a58117aa4dce3b20ef5dda1d505c6779bfca`.
- Artifact expiry: 2027-01-11 18:25:40 UTC. Source and workflow remain in Git; re-run the workflow or build with `bash tools/PocketFXSwift/build.sh` on macOS. Ad hoc signed, not notarized. The code seal and launch/import smoke test passed.

## Actual CI evidence

- Device-driven RCSP transfer tests passed.
- Both exact public distribution files from [Galactic Euphoria](https://github.com/zentreq/galactic-euphoria/tree/fd17d2fcf0d44a549d8ca5743ec734e46bebde5c/firmware/bench-901-920) matched their published SHA-256: Galaxia Pro Lab 901 and OCCEAN EBB 920.
- Universal experimental FWSC admission, corrupt/missing checksum rejection, simulated unknown normal and OTA transfer, actual restart identity: PASS.
- Both actual FWSCs admitted and mapped to the WL82 ROM application interval: PASS.
- Synthetic ROM erase/program boundaries, protected regions, exact page framing and argument authorization: PASS.
- Native Swift GUI and all bundled helpers built, signed and packaged; launch/import test passed.
- No physical device writes, boot, audio or recovery test took place.

## Procedure

Follow the [0.3.52 experimental procedure](../tools/PocketFXSwift/README.md#0352--experimental-fwsc-on-usb-midi-or-wl82-rom). For an already-entered WL82 ROM, the original same-unit native backup is selected and its protected regions checked against live flash. The historical USB port in that backup is not a permanent device identifier. The current USB location is rechecked. Only the supported stereo application interval is installed and two complete pre-write rollback reads and two full readbacks are compared.

Normal USB MIDI and already-active OTA loader support user-chosen model matching overrides, not arbitrary unrelated wire protocols. Other ROM writers, malformed or unsupported-format FWSCs, flash geometries and hardware compatibility are not claimed. Physical testing remains the owner's decision.
