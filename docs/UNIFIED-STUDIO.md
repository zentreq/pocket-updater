# Unified Occean Studio

Pocket Updater is the canonical desktop companion for device configuration, firmware, asset libraries and recovery. The initial integrated adapter is Tank Pro stock / Lumen; it is not a copy of the proprietary Lumen Companion interface or implementation.

## Implemented in 0.3.48

- The main native app exposes Studio. All existing Tank Studio functions are retained: stock and Lumen identity, logical stock settings/preset/name backup, live rig metadata and parameter edits, bypass, preset browsing/load/save, scene recall, software ROM request, physical NOR backup/verification, raw PRCT inspection, optional dry run, guarded PRCT installation, session diagnostics.
- The full stock user-storage backup remains in Backups. One PocketTankProBackup helper, the advanced WL83 backend and the same approved loader/stock checks serve both workflows. PRCT support is the narrow owner-tested profile; no broadened admission, generic FWSC flashing, NAND writes or restoration.
- Studio shares the app-root device model, busy state and app termination guard across windows; the main navigation blocks concurrent Studio and updater/Bluetooth operations. Leaving Studio invalidates prior identity. The Tank Pro adapter deliberately retains its exact single-normal-device and single-ROM gate; it does not yet support multiple identical pedals concurrently.
- StudioFirmwareProfile and StudioCapability separate device detection from supported firmware operations. The Lumen rig/preset sections become visible only after a correlated firmware handshake. No unsupported capability is advertised.

## Direction

1. Capability discovery should evolve from static compatibility profiles to a versioned negotiated Occean protocol. Stable hardware identities and independently bound transport sessions must precede concurrent physical-device editing.
2. Build the shared local asset library (NAM, IR, OFX where applicable, samples, loops, presets); adapters must describe formats, resource limits, storage inventory and supported export/import commands. A local file is not proof of device compatibility.
3. Add independent original UI modules for signal routing, effects, synth, drums, looper and MIDI/LED mapping. Existing third-party devices need documented or independently verified wire protocols; no speculative device commands, proprietary code/assets or claim of companion parity.
4. Save multi-device projects with explicit target binding, versioned parameter schemas, conflict detection and verified upload. Serialize exclusive recovery/writes; normal editing and audition can use independent sessions where proven.
5. Preserve hardware/recovery checks independently of editor/UI feature flags. CI must retain protocol, file-format and simulated write regression coverage, then qualify on physical devices.

The standalone Tank Studio source is a temporary fallback until the unified build is verified. For the scope of claimed hardware success see [flashing qualification](../TankStudio/Documentation/FLASH-QUALIFICATION.md).
