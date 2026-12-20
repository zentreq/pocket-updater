# ToneCore — Apple Silicon build-only

Standalone native SwiftUI USB firmware laboratory for LIVTRA PD200-model pedals: VELRIX, AETHER, CORVEN and ZENITH. This branch is a build-only copy. It contains original host tooling and synthetic tests, not device firmware, bootloader dumps, vendor executables, private research or private test fixtures.

**Status: read-only.** USB and MIDI endpoint discovery, optional DFU enumeration, signed FMU inspection/decode/export, backup-file comparison, offline DFU trace inspection, compatibility planning and local diagnostic export. No physical flash acquisition, writes, restore, bootloader entry, or cross-model installation.

## 0.1.3 — FDU1 bulk trace lab
- Imports normalized bulk-transfer header metadata and payload hashes, without generating or sending USB frames.
- Checks announced/finalized lengths, data offsets, cumulative acknowledgements, endpoint consistency, fixed observed wire length, the pinned 2048-byte payload/2060-byte wire profile, and zero-padding evidence.
- Compares actual captured data hashes against the complete signed FMU and decoded application separately. Static host analysis points to the full signed FMU stream, not raw application bytes; hardware capture still required.
- Report consistency is not device authentication, flash acceptance, signature enforcement or recovery.

Capture schema: JSON object with optional `description` and required `bulks` array. Each record contains integer `endpoint` (USB endpoint address, bit 7 denotes IN), integer `wire_length` (actual complete transfer length including header), string `header_hex` (exactly 24 hex characters of captured header), optional `payload_sha256` (SHA-256 of declared data bytes excluding header/padding), optional boolean `padding_zero` (true only when captured padding was checked). Record order is capture order. One isolated update session; not arbitrary USB capture or split/coalesced URBs. Non-FDU1 headers are flagged, whole/short malformed records may be rejected. Missing evidence cannot establish a full session match. No payload bytes need be retained in exported JSON.

CLI: `dist/tonecore-cli bulk-trace CAPTURE.json [FILE.fmu]` (with FMU: returns separate data hash comparisons).

## 0.1.2 — PD200 USB evidence
- Candidate runtime model and DFU-family IDs identified during USB enumeration (not authentication).
- Offline control trace comparison distinguishes PD200 block-zero, 64-byte chunks from the prior NanoCore-style block-two hypothesis; checks termination separately from data hashes.
- Parses previously captured PD200 model responses and compares against selected FMU model ID; missing responses remain unknown. No USB requests sent by the trace lab.
- Bulk transport, bootloader enforcement, actual DFU IDs, and recovery remain unverified. No physical writes.

## 0.1.1
Offline marker address inspection, a separate observed host-payload-size check, and comparison of sequential captured outbound block hashes against the selected verified FMU or decoded application. No request is sent. The block convention is a NanoCore-style hypothesis, not a confirmed PD200 transfer profile. Run `dist/tonecore-cli trace CAPTURE.json FILE.fmu` for JSON comparison after a local build.

## Native Mac build
```sh
cd build-only/tonecore
bash scripts/build-macos.sh
open dist/ToneCore.app
```
Requires Apple Xcode Command Line Tools on macOS, arm64, target macOS 12+. Local ad hoc signing only, not notarized. The script runs a test-only CLI with generated synthetic signatures and a separate production-key CLI selftest. The test signer is excluded from production executables; the parser in production accepts only the pinned publisher's public verification key.

The GitHub workflow publishes the compiled app ZIP and SHA256SUMS.txt if compilation and checks succeed. No actual pedal or vendor FMU is used in CI.

## Research credit

[re-nanocore](https://github.com/jcuhnoio/re-nanocore) published the separate signed-container decoder and successful raw OS application modification/restoration precedent. The offline trace inspector accepts its documented payload-free control JSON schema (including simulation traces), without performing USB requests, inferring erase geometry, or treating NanoCore descriptors as PD200 ones. The raw DFU path, partitions and processor architecture are distinct; no cross-device commands are shared or assumed.

In particular, the published [raw OS DFU notes](https://github.com/jcuhnoio/re-nanocore/blob/main/tools/custom_fx/RAW_DFU.txt) distinguish the historical hardware-confirmed experiment from the later mock-tested reusable tool. [Host protocol notes](https://github.com/jcuhnoio/re-nanocore/blob/main/docs/protocol.txt) describe the sandboxed host capture methodology. No upstream code or proprietary binaries copied.
