# GalaxiaSDK passthrough build-only

This isolated branch compiles the upstream public, unmodified `examples/passthrough` at SDK commit `60820d5780ee0cca42fa96f3a22906d60decc53b`. It uses the pinned toolchain and redistributable public SDK package components already reviewed by the DRIFT workflow. The artifact includes an offline-inspected FWSC, app BIN, ELF, manifest, build log, SDK notices and checksums. Hardware validation is pending. No firmware is installed by CI.
