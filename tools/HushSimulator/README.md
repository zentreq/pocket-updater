# HUSH browser packaging

Run `python3 -m unittest -v` in this directory. The public workflow checks synthetic fixtures only. It needs no secrets, firmware checkout, artefact storage or publishing permission. Tests cover the source revision guard, archive allowlist, hashes, invalid WebAssembly and symbolic links.

## Authorised local build

Use a trusted private workspace with Python 3.12+, Node, Git, Make and Emscripten 3.1.74. Set `SOURCE` to an authorised checkout and `REVIEWED_COMMIT` to the independently reviewed 40-character commit ID. Run from the repository root with a fresh private output directory.

```sh
python3 tools/HushSimulator/build_hush.py --source "$SOURCE" --commit "$REVIEWED_COMMIT" --out "$OUTPUT"
```

The builder archives tracked inputs, runs the WebAssembly smoke test, checks JavaScript syntax and packages the simulator with notices and checksums. Check the exit status, BUILD.json and the ZIP digest. Keep outputs and diagnostics private. The simulator uses a mock radio and supplies no hardware validation.
