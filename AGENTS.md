# Pocket Updater

Follow the [ZenTreq standard](https://github.com/zentreq/occean#principles). Keep the native app and [Tank Studio](TankStudio/README.md) independently buildable. Only public inputs and synthetic or permitted fixtures belong in CI.

On macOS run `bash tools/PocketFXSwift/build.sh` or `bash TankStudio/build.sh` as appropriate. Preserve identity checks, independent recovery, backup verification and confirmation. Distinguish the simulator, a signed build and physical evidence. Never use a device write as a routine test.
