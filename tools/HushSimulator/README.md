# HUSH browser builder — Pocket Updater

Build orchestration lives here; the actual C code remains in private Pocket FX at 2aaa8c262d86a407a3c00f8ff0a9123d5ef459fe. No duplicated DSP, vendor images or target firmware. This public repository never publishes plaintext private build artifacts or private compiler output. The browser build is a simulator, not an AC791N target image.

## Build locally (authorized source checkout)

Install Python 3.12+, Node, Git, Make and Emscripten 3.1.74. With access to Pocket FX:

```sh
git clone https://github.com/zentreq/pocket-fx.git
git -C pocket-fx checkout --detach 2aaa8c262d86a407a3c00f8ff0a9123d5ef459fe
# From the Pocket Updater checkout, with pocket-fx path adjusted:
python3 tools/HushSimulator/build_hush.py --source ../pocket-fx --out ./hush-output
```

The builder archives the exact tracked source into a fresh temporary directory, runs the upstream real-WASM smoke tests and JavaScript syntax checks, and only then creates hush-browser-simulator.zip and its SHA-256. Extract, run python3 serve.py, open http://127.0.0.1:8765. No physical Bluetooth or firmware installation. A pre-existing output ZIP is not evidence that a new build succeeded; check exit status and BUILD.json.

## GitHub Actions

Pocket Updater is public; configure repository Actions secrets in Settings → Secrets and variables → Actions:
- POCKET_FX_READ_TOKEN: a fine-grained token scoped to private Pocket FX, Contents read-only. Never paste credentials into chat or a commit.
- HUSH_ARTIFACT_PASSPHRASE: a randomly generated strong passphrase, at least 32 characters, retained securely by the owner.

Push to the dedicated research branch or use manual dispatch once workflow exists on default branch. PR jobs run packaging fixture tests only; full build intentionally fails without secrets. CI artifacts contain only an encrypted tar.gz.gpg and its checksum, including encrypted diagnostics if the private build fails. Download, verify checksum, decrypt locally with GnuPG (enter passphrase at prompt), then extract:
```sh
gpg --output hush-result.tar.gz --decrypt hush-result.tar.gz.gpg
mkdir hush-result
tar -xzf hush-result.tar.gz -C hush-result
```
On success the decrypted result contains the runnable ZIP; on failure inspect build.log privately. No automatic release, Pages deployment or plaintext upload. Do not share the decrypted private bundle without authorization. Existing macOS updater workflow and write gates remain unchanged.

## Validation

Local packaging unit tests exercise source pin rejection, ZIP checksum/allowlist, malformed WASM header and symlink rejection with synthetic fixture data, not a real firmware build. Full Emscripten build and browser runtime require successful execution and are not yet verified.

The canonical GPL-3.0 text is taken from Pocket Updater's root LICENSE (identical to Pocket FX's existing PocketFXSwift LICENSE); the pinned Pocket FX tree has no root LICENSE. The artifact uploader is gated on successful encryption.
