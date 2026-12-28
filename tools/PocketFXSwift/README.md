## 0.3.52 — Experimental FWSC on USB MIDI or WL82 ROM

Experimental is now a global option in **Firmware / USB → Before updating**. Select it before verifying the file; a mode or checksum change invalidates approval. Choose any structurally valid supported-format FWSC and verify the full published SHA-256. A product name, model allowlist, same version, or a foreign model backup no longer blocks experimental USB MIDI OTA. The app still requires a single responsive paired MIDI endpoint and a fresh identity before it sends an update, and asks you to type **FLASH** for every attempt. Normal/reviewed mode is unchanged. The actual loader must understand the existing Pocket OTA protocol. Experimental mode does not turn unrelated USB hardware into that protocol.

- **Normal MIDI application:** identify, select FWSC, verify digest, Flash Experimental FWSC. Transfer stages the package loader, waits for an actual OTA identity, sends the package, and reports the observed restart identity.
- **Already in OTA loader:** Scan/Identify, verify the FWSC, Resume Experimental FWSC. The first loader transfer is skipped. Only resume a loader you intended to use. No automatic retry.
- **Already in WL82 ROM (4C4A:8057):** Scan, select the original same-unit native stereo backup, select/verify FWSC, Flash FWSC via ROM. ROM has no MIDI identity. Native helper checks the connected location, flash geometry and protected head/factory sector, reads the current full image twice, saves a private rollback, writes only the validated stereo application interval (0x4000–0x7BFFF), and reads the full result twice. The packaged MIDI loader is *not* executed under ROM. A final power-cycle and scan are separate physical boot verification.
- **Other ROM devices or malformed FWSC:** unsupported transport or layout is reported explicitly; no invented flash protocol or unchecked raw write. Current parser accepts bounded AC791N FWSC containers, and ROM install requires the known WL82 stereo app layout/config/flash geometry. WL83/BR25 and other ROM adapters are not implemented for generic FWSC. Do not initialize a ROM disk.

Use exactly one intended physical device, keep independent same-unit recovery and power connected, mute external audio. A SHA-256 verifies bytes, not the publisher or compatibility. A MIDI restart is not raw-readback evidence. Two matching ROM reads are not boot/audio qualification. No physical device write is performed in CI.

Public bench packages and exact checksums: [Galaxia Pro Lab 901 and OCCEAN EBB 920](https://github.com/zentreq/galactic-euphoria/tree/main/firmware/bench-901-920). CI verifies the immutable distribution hashes, exercises generic normal/OTA via a fake transport and validates the ROM application mapping of both actual packages.

---

## 0.3.51 stereo recovery (experimental)

- SDK loader \(1209:0007\) is now included in USB diagnostics. A conservative one-to-one global CoreMIDI endpoint fallback is limited to one SDK USB device; exact SysEx identity is still required. Scan recreates the idle MIDI client.
- If an SDK FWSC update fails during a live session, leave the pedal connected and powered. Scan and identify `ota-SDK-Galaxia_900`; retain the original checked native backup and exact FWSC. Resume is admitted only by the live in-memory ticket for the backup/package digest and original USB location. No anonymous or cross-session resume.
- Choose the **native original stereo pedal backup folder**, identify the SDK application (or already-entered WL82 ROM at the original backup port), and select **Restore Original Stereo Stock…**. Explicitly confirm same-unit ownership, choose a new rollback folder, and authorize the helper. It checks WL82, key and chip, matches the original boot head and factory sector, saves two matching pre-restore raw reads, and writes only changed 4 KiB sectors in `0x4000..0xFEFFF` using exact 256-byte pages. It reads the full flash twice and compares to the original before permitting a power-cycle. Then verify original identity and audio. There is no cold-recovery or hardware certification yet; protected bytes do not uniquely attest the physical unit. Keep rollback/private backups offline; a failed write requires explicit diagnosis and the reviewed upstream recovery procedure. No terminal or Python dependencies are required for these new GUI paths.

The 0.3.50 hardware test proved the upstream SDK CLI continuation and original V002 restore, not this new native implementation. Hardware qualification remains pending.

# 0.3.50 — Galaxia / Elemental Pro (build 62)

Build 60 failed at SwiftUI type checking; build 61 passed all tests and app packaging after splitting ContentView. Native read-only WL82 stereo backup, independent dual 1 MiB read + raw export + manifest, local normal-mode serial digest, two-stage stock → GalaxiaSDK → opposite official V04 crossflash with explicit confirmation and same-session location binding. M-UPGRADE remains the routine stock updater. No native raw flash restore, direct cross-model stock transfer or blind loader resume. Actual public SDK FWSCs and synthetic stock/capture fixtures exercise the gates; no vendor binary or physical serial is published. Physical hardware qualification is pending.

# 0.3.42 — Performance Lab (build 54)

Fix 0.3.41 Swift spacing error (probe unit tests passed, app build failed). Mac-hosted one/two-pad MIDI merge to separate physical instrument, synchronized binary LED patterns, and reactive feedback as separate modes. Explicit per-pad note mapping and measured palette confirmation, no persistent changes or proprietary writes. No direct pad-to-pad topology or verified V100 LED response claimed. CI/hardware pending.

# 0.3.41 — Native MIDI Hardware Probe (build 53)

Independent CoreMIDI endpoint inventory, selected-source monitor (notes, pressure, CC, pitch, clock/transport, SysEx length only), strike velocity statistics, individually armed pad-note feedback pulses, manual palette tests and observations, targeted note-on-zero cleanup, local JSON export. No SysEx sends, firmware/management/config writes, MIDI forwarding or broad note sweeps. Output restricted to identifiable non-private pad hardware entities. 0.3.40 passed CI; 0.3.41 compilation/hardware pending.

# 0.3.40 — Captured V100 management transactions (build 52)

Bluetooth Lab reads SPYD INFO, four slot records, BHCF HOST, BHPR peer. Explicit Auto/Central writes and original-program command use capture-derived framing, strict target and readback checks. Peripheral write, nonblank target name, wireless RGB writes, script upload/run are not enabled. Existing OTA admission unchanged. Tests and hardware validation pending.

# 0.3.39 — Script Lab and management capture inspection (build 51)

Four local staging slots, bounded SPY1 candidate inspection (size and assumed offset-zero magic only), SHA-256/full-file CRC32 fingerprints and header hex. Import local decoder JSON, inspect connection/direction/attribute/command groups, payload markers and byte differences. No script execution, device slot read, upload or role writes. No change to OTA or 0.3.38 experimental RGB admission. Build 50 runner was cancelled before steps; build 49 SwiftUI type-check fix retained. Hardware and macOS CI pending.

# 0.3.38 — Experimental V100 USB RGB transactions (build 50)

Fix 0.3.37 Bluetooth Lab SwiftUI type-check failure by splitting the view. V100 read admission uses reviewed preset file layout and CPU-view partition location. Experimental initial RGB apply requires matching logical/CPU-view settings, a same-unit vendor SPP exactly matching the edited preset, one changed RGB field, backup and explicit confirmation. Full logical/CPU readback unlocks further RGB edits only for the same in-memory snapshot and selected port. V100 compatibility untested. No role/script command values inferred from strings. No OTA changes.

# 0.3.37 — Bluetooth Lab (build 49)

Read-only research mode using the existing central, mutually exclusive with OTA: duplicate-enabled advertisement scan, exact UUID selection, GATT discovery, optional explicit reviewed SINCO identity query (0x11), bounded selected-endpoint JSON snapshot export/import and structural comparison. No AE02 subscription, HashPair, firmware or configuration writes in Lab. Live V100 settings still require vendor management frames; offline .spp editor unchanged. CI/hardware pending.

# 0.3.36 — Bulk LED colour and local animation lab (build 48)

Select any colour for displayed 16 records, the selected 112-record preset, or all loaded presets. Export single .spp/.spm or raw four-preset bank. Six local looping 4×4 animation previews, selectable colour/tempo, export of host-only RGB frame JSON. Existing hardware write gates unchanged; V100 live control not enabled. Management BLE and SPY1 scripting research requirements are tracked privately.

# 0.3.35 — Native offline Pocket preset editing (build 47)

Supports reviewed 2931-byte Pocket V004/V100 exported preset files for offline RGB editing, native .spp export and all-112-record white shortcut. Preserves non-RGB bytes and keeps the existing live-write whitelist unchanged. V100 LED/dual-Bluetooth live settings are a separate research milestone pending captured configuration frames. No firmware or Bluetooth OTA changes.

# 0.3.34 — Post-update readback and phase telemetry (build 46)

0.3.33 hardware baseline: full single-bank cross-model OTA from STARRYPAD MINI_008 to SMC-PAD Pocket_100, E6=00, E7=00000000, reboot and two live V100 identity replies. Post-update AE02 subscription disconnected before challenge twice. 0.3.34 keeps the wire transfer and admission unchanged. Adds independent identity-only connection, historical identity and readback status, bounded automatic post-reboot scan and identity-only query on a unique UUID/address-bound peer, explicit physical selection if binding changed, experimental immediate V100 HashPair reset after AE02 subscription, phase-specific estimated progress from E8 and unique requested bytes, rate/elapsed/ETA, monotonic timestamp and compact E5 logs (optional verbose with offsets). No automatic Keychain/database deletion. CI and hardware pending.

# 0.3.33 — Vendor-trace-driven BLE OTA (build 45)

SincoOTA hardware capture on original SMC-PAD Pocket with official V100: healthy existing bond, HashPair reset 06 ff 01 already implemented, full target-info mask FF FF FF FF 01, 0B 00 01 with empty legacy acknowledgement, device-initiated disconnect, original UUID retrieval after ~1 s, fresh authentication, compact mandatory loader, E3 four-byte zero, E6=00 and E7 four-byte zero. Direct connection is default; selected-device forget is a recovery option for stale-bond errors. Exact UUID loader reconnect first on route 0, bound scan fallback, ATOLJ on explicit route 1. Redact private target-info fields. Validate matching E7 acknowledgement without treating it as independent installation verification. Hardware and CI pending.

# 0.3.32 — Restore original Bluetooth forget operation (build 44)

Restore the 0.3.25 address-created IOBluetoothDevice remove call, single attempt, immediate duplicate-enabled scan and two-second settle gate for known controllers. Require exact original BLE address, disconnected state, absent paired record and no matching system connection before validation. Remove the retained-record bypass and paired-list-object retry. New devices still skip forget; live picker, later loader fixes and all write gates retained. This is a rollback experiment, not evidence that macOS will clear an existing BLE bond. No bulk deletion by device name. Hardware verification pending.

# 0.3.31 — Forget only known Bluetooth devices (build 43)

New advertising controllers without a remembered UUID/address, paired record or system connection skip forget. Known controllers require a targeted forget attempt; a retained internal paired-list record after bounded retry is a warning, not proof of failed BLE communication. Fresh bound advertisement, disconnected state, system connection release, SINCO identity, HashPair, topology, explicit risk consent and device eligibility remain mandatory. No forget during an active OTA or loader handoff. Hardware and CI verification pending.

# 0.3.30 — Live peer picker and persistent paired-record recovery (build 42)

Remembered-only peers hidden by default; exact-address duplicates collapsed, live advertisements preferred, separate same-name controllers retained. Explicit selection of a live or system-connected device is mandatory. Forget requests use the exact paired-list object if present, with one bounded retry after system connection release. If macOS still reports a paired entry, block OTA and offer direct Bluetooth Settings fallback. No claim of guaranteed automatic BLE unpair through private APIs. Includes 0.3.29 compact loader fix. Hardware verification pending.

# 0.3.29 — Compact mandatory loader response (build 41)

Official Pocket V100 cross-model hardware attempt in 0.3.28 reached bound loader reconnect and fresh HashPair, then returned only SDK type 2, mandatory flag 1 and original EDR in reverse byte order. Accept this exact compact legacy profile only after a bound authenticated single-bank handoff, with original EDR equality in either observed byte order. Explicit contradictory bank topology, missing EDR, wrong SDK and nonmandatory state remain rejected. Initial admission unchanged. E3 success and full transfer not yet hardware verified. V100 is not a validated same-model package for Donner.

# 0.3.28 — Legacy EDR loader binding (build 40)

0.3.27 hardware test: automatic forget, authentication, E2=00, E6=80, route 0 and disconnect succeeded; 3,419 advertisement callbacks, zero bound candidates or connection attempts. The pinned public Jieli OTA SDK also recognizes legacy manufacturer advertisements using the original EDR address. Request RCSP attribute 2 alongside attribute 17; retain the authenticated address and match exact D6 05 manufacturer EDR field. No name-only match, no weaker authentication, no write before mandatory loader topology. Bounded vendor/identity diagnostics. Actual loader advertisement and EDR support remain unverified.

# 0.3.27 — Bound loader rediscovery (build 39)

Hardware 0.3.25: automatic forget succeeded on second attempt; E2=00, E6=80, 0B status zero empty payload accepted; first loader reconnect timed out. Scan for a fresh advertisement after route acknowledgement instead of connecting only to stale peripheral object. Legacy route requires original UUID without conflicting address or exact pre-update address; newer route still requires ATOLJ address. Offline fallback, bounded attempts, scan refresh and diagnostic logging; no name-only matching, no forget during loader handoff, no eligibility or main firmware data until fresh authentication and mandatory loader topology. Hardware validation pending.

# 0.3.26 — Observable forget rediscovery (build 38)

Keep mandatory selected-device forget. Start scanning after OS settle instead of dropping early advertisements; retain fresh UUID-or-exact-address-bound candidates and poll release separately, refresh scan twice, and log pairing/system-connection state, advertisement counts, matching criteria and last blocking gate. A changed address with the same original UUID requires release checks for both addresses. Never use name-only matching or proceed without fresh advertisement and release checks. Hardware validation pending; no claim that unpair actually succeeded on every macOS version.

# 0.3.25 — Mandatory Bluetooth forget before OTA (build 37)

Select a controller and click **Forget, Connect & Validate**. Experimental macOS-only address resolution and forget use guarded undocumented selectors (as used in Bleak / blueutil), never name matching, administrator access, global Bluetooth reset or plist edits. Wait for a fresh advertisement with exact address, disconnected CoreBluetooth state, no matching IOBluetooth paired entry and no matching system-connected peer before connecting. These checks are observable evidence of release, not proof of deleted BLE keys. Failure blocks OTA, and the actual OS behavior is not yet hardware-verified. Forget is done once before authentication, never between validation and installation or during loader handoff. Existing explicit write consent and loader gates remain. Local incremental compilation now links IOBluetooth.

# 0.3.24 — Legacy loader route acknowledgement (build 36)

Recognize a matching status-zero RCSP 0B response with no result byte as legacy reconnect (result 0), consistent with the pinned Jieli SDK ResponseResult parser default. Reconnect only to the original peripheral UUID; require fresh pairing and mandatory-loader topology before firmware transfer. Nonzero status, malformed result, different peer or ordinary application topology still fail. Log control response bytes. No automatic resume of interrupted sessions; no hardware completion claim.

# 0.3.23 — Retain verified Bluetooth session (build 35)

Physical 0.3.22 test: system-connected STARRYPAD MINI discovery, GATT and SINCO identity succeeded; pairing timed out. On advertisement discovery, authentication and target topology succeeded, but installation triggered a second pairing reset and timed out. No eligibility or transfer occurred. Reuse verified authentication only on the same still-connected UUID and live AE02 subscription, continue RCSP sequence, and recheck topology before device-side eligibility. Disconnect, service invalidation or loader reconnect invalidates authentication; loader requires fresh pairing. Serialize AE42 unsubscribe and AE02 subscription; retry wholly silent read-only pairing once on the same peer with fresh challenge. No retry on invalid response or during writing; no unauthenticated fallback. Hardware verification remains pending.

# 0.3.22 — One-click Bluetooth validation (build 34)

Select a physical BLE device and click **Connect & Validate** once. Discovery includes system-connected, previously verified and advertising peers. GATT, SINCO identity, Jieli hash-pair and read-only RCSP target info run automatically. A successful probe retains the authenticated connection and topology across sidebar navigation; selecting a firmware runs host admission automatically. Unsupported topology, missing consent or incompatible packages remain blocked. Device-side E1/E2 eligibility is intentionally deferred until explicit install confirmation because acceptance can start the single-bank loader stage. Actual disconnect clears live validation and consent; reconnect and validate before flashing. No physical OTA test yet.

# Pocket Updater developer notes

Version 0.3.44, build 56. The source layout is retained from the original application so existing build and regression paths remain usable. This is the canonical standalone public project for updater development.

## Build

On a Mac with a Swift 6.1+ toolchain (needed for FM1Helper):

```sh
cd tools/PocketFXSwift
bash build.sh
```

The standard public CI build uses macos-15 and produces a versioned ZIP, SHA-256 and smoke-test screenshot. The app builds from source; no previous local app ZIP is required. `build.sh` obtains pinned public dependencies and verifies package/loader hashes, builds native USB and FM-1 helpers, generates the icon, bundles dependencies and ad hoc signs the result.

The public FOMAJAM fixture is used in regression tests only. For optional pad fixture tests provide independently obtained firmware locally; do not commit it. The historical `Experimental` directory preserves the earlier preview and transfer test code but is not the normal application build.

## Firmware and recovery scope

Existing device profiles, backup requirements, package digest admission, USB MIDI updater and native ROM helpers are retained. The AC636N pad reader uses a recognized private MIDI port and two independently matching 512 KiB reads. It cannot establish full physical ROM recovery or uniquely identify a physical unit from firmware identity alone.

The pad writer uses device-driven RCSP range requests with bounded offsets, response sequences and a separate loader-completion state. Native USB HID framing and actual pad installation remain experimental. Bluetooth supports standard dual-bank updates only; no single-bank loader reconnect is implemented. The code does not imply support for arbitrary models or cross-brand updates. The reconstructed V008 package is not distributed here.

## Dependencies and provenance

The updater is GPL-3.0-only; existing source attribution and third-party license files are retained. Build-time references include Pocket AMP Tools, FM1Kit, M-Flasher, jl-uboot-tool, PyUSB, libusb, Metropolis and public firmware test releases. See the pinned build scripts and their license/notice handling. Bundled RAM helper loaders are distinct from installable device firmware. No private captures, proprietary firmware archives, personal diagnostics, or previous private Git history were imported.

Protocol references: [JieLi AC63 SDK](https://github.com/Jieli-Tech/fw-AC63_BT_SDK), [JieLi OTA implementation](https://github.com/Jieli-Tech/WeChat-Mini-Program-OTA), [open SMC-PAD Pocket](https://github.com/DRCRecoveryData/open-smc-pad-pocket).

## Validation

A successful CI artifact establishes native compilation, package/signature verification and offline tests, not hardware compatibility. Record physical verification separately, without publishing private user backups.

## Experimental Tank v2 physical backup and GHR AMBIENT app-area installer

Native macOS administrator backup admits factory `TANK-Gv2_097`, the sole revision reported tested upstream, and `TANK-Bv2_099` / `TANK-B2_099` (099 vendor identity aliases). The Tank-B combination is experimental: an observed physical dual-read backup and offline image-layout validation do not establish codec/pin compatibility or successful app boot. No v1 or other revision support, no arbitrary stock G/B crossflash, and no OTA admission change.

1. Disconnect every other MIDI/ROM device. Identify your original Tank in normal mode. Backups > Back Up Current Firmware (Native USB). The read-only helper saves two independently matching 1 MiB reads, validates the live key and CRCs, and exports `flash_full_1MiB.bin`, `SHA256SUMS.txt` and a manifest. Keep an offline copy privately.
2. Select the extracted original same-unit folder in Backups > Experimental Tank v2 GHR application. Read all risk notices. Install GHR AMBIENT requires typing INSTALL. The native helper verifies the backup independently, the exact identity, pinned public application, ROM loader flash ID and live SFC key. It checks matching protected bytes and app area, and saves two complete pre-write images and a rollback report.
3. Only planned 4 KiB sectors in [0x4000, 0x7B000) may be erased/programmed. The directory is erased first and programmed last; all changes are read back, with two final full-flash reads compared to the expected image. No writes to the original bootloader, dynamic VM/settings or other flash regions. The package does not promise that GHR will boot on Tank-B.
4. After a successful verification, power-cycle and scan. If a write fails, keep USB and power connected; do not power-cycle after a failed write. Restore Original Application requires typing RESTORE and the same original backup. If still in ROM, scan with only that device connected (no MIDI expected). The restore path admits an exact pinned GHR app, exact stock app or invalid interrupted application on the same verified flash/key/protected regions. It does not repair other areas or restore the full raw flash. Physical recovery from a failed boot is not qualified. The original Windows GHR installer is not supported on Tank-B.

Source attribution: [GHR AMBIENT GPL-3.0-only](https://github.com/zentreq/ghr-ambient-tank-g/tree/e59e7adeaa8c939edfa4d2c41ab1b2439c78eaa0), GerbilHamster Records, tankg_flash.cs and pinned GHR AMBIENT 0.11 app. The build downloads and SHA-256 checks the upstream application. Native tests simulate erase/program/readback and rollback, but they cannot substitute for physical compatibility and recovery tests.

### Stock restoration write test before GHR

Use the original same-unit physical backup, **not** a vendor FWSC package. On a working, identified stock Tank, ordinary Restore Original Application is a useful read-only preflight when the application matches (zero sectors changed). The separate **Test Stock Restore (2 sectors)** button requires the exact stock app, same-unit key, matching protected regions, the original backup and typed `TEST STOCK`. It performs real erase/program operations on exactly two sectors (directory first to erase, last to program, plus one complete nonblank app.bin sector). It loads no GHR app; the target is exactly the entire pre-write flash image, including settings. The helper saves two matching pre-write reads, per-sector readbacks, two matching post-write reads, and a report explicitly recording the two sector offsets. It refuses GHR/interrupted/foreign stock or unsupported models. Check that the normal firmware starts, identifies at the original version, and audio works after successful readback. This is a deliberately bounded stock write test, **not** a full rewrite, whole-chip restore, or proof of recovery from a failed boot. It can still brick a device if interrupted or unsuccessful; if a write fails, keep USB/power connected and use the original restore in ROM only if available. Offline tests simulate the stock test, refusal paths and interrupted restore; physical test remains outstanding.

## Experimental Cube Baby AC read-only USB MIDI backup

Protocol facts: [cubebaby-editor, PROTOCOL.md (MIT)](https://github.com/walbertfreitas/cubebaby-editor/blob/main/docs/PROTOCOL.md), author-reported tested Cube Baby AC, USB 301a:5555, firmware V0.0.1. The native path requires one named same-entity paired USB2.0 Device MIDI port, exact SINCO-CubeBaby identity signature/version and exact 20-byte model/geometry response (0x4FCE). VID/PID and unique physical serial are not verified by CoreMIDI. No other Cube model admitted; only identity 0x11 and bounded read 0x23, maximum 113-byte payload. Close CubeSuite and DAWs. Use Backups > Back Up Presets & IRs first; it independently reads three preset records (48 B, bank 5) and eight IR sectors (32 KiB bank 0) twice. Read Firmware Memory also captures the vendor-reported 512 KiB bank 0 twice, checks pair equality, nonuniform content, independent model-info and IR sector matches, and saves both reads with SHA-256 metadata. This is an experimental CPU-visible bank view, NOT a qualified physical flash image or boot recovery path. Full bank readability and macOS hardware support have not been tested. Do not flash the standard Cube Baby A .up file to AC. No OTA/erase/write/restore changes. Keep dumps private.

Cube Baby capture diagnostics: the full capture saves verified user regions and each completed 512 KiB pass immediately, even if later cross-checks fail. A failed operation retains an UNVERIFIED.txt diagnostic, not a verified bank manifest; the exact mismatch (bank passes, uniform data, direct model-info slice or IR sector) is reported. The reviewed 113-byte request size is unchanged; estimated time and a 30-minute outer deadline are provided. Do not assume a direct model-info reply is physically identical to the surrounding bank until measured.

