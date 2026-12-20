#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then echo "Run on macOS with Xcode Command Line Tools." >&2; exit 1; fi
out="${1:-dist}"
mkdir -p "$out/ToneCore.app/Contents/MacOS"
app="$out/ToneCore.app"
xcrun swiftc -swift-version 5 -parse-as-library -O -target arm64-apple-macos12.0 Sources/Firmware.swift Sources/USB.swift Sources/DFUTrace.swift Sources/BulkTrace.swift Sources/App.swift -framework AppKit -framework SwiftUI -framework CoreMIDI -o "$app/Contents/MacOS/ToneCore"
xcrun swiftc -swift-version 5 -parse-as-library -O -target arm64-apple-macos12.0 Sources/Firmware.swift Sources/DFUTrace.swift Sources/BulkTrace.swift Sources/CLI.swift -o "$out/tonecore-cli"
xcrun swiftc -swift-version 5 -parse-as-library -O -D TONECORE_TESTING -target arm64-apple-macos12.0 Sources/Firmware.swift Sources/DFUTrace.swift Sources/BulkTrace.swift Sources/CLI.swift tests/SyntheticTests.swift -o "$out/tonecore-tests"
"$out/tonecore-tests" selftest
"$out/tonecore-cli" selftest
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
file "$app/Contents/MacOS/ToneCore"
ditto -c -k --keepParent "$app" "$out/ToneCore-0.1.3-macOS-arm64.zip"
shasum -a 256 "$out/ToneCore-0.1.3-macOS-arm64.zip" > "$out/SHA256SUMS.txt"
echo "Built $app"
