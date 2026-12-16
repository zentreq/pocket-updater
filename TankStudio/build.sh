#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || { echo "An Apple Silicon Mac is required."; exit 1; }
sdk="$(xcrun --sdk macosx --show-sdk-path)"
usb="$(brew --prefix libusb)"
[[ -f "$usb/include/libusb-1.0/libusb.h" && -f "$usb/lib/libusb-1.0.dylib" ]] || { echo "Install libusb with brew install libusb"; exit 1; }
mkdir -p build
xcrun swiftc -swift-version 5 -O Sources/ProtocolCore.swift Recovery/Protocol.swift Recovery/TankProPhysical.swift Tests/Studio/main.swift -o build/studio-tests
build/studio-tests "$@"
xcrun swiftc -swift-version 5 -O Recovery/Protocol.swift Recovery/TankProPhysical.swift Tests/ROM/main.swift -o build/rom-tests
build/rom-tests
app="build/Tank Studio.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Backup"
xcrun swiftc -swift-version 5 -parse-as-library -O -sdk "$sdk" -target arm64-apple-macos14.0 Sources/*.swift Recovery/Protocol.swift Recovery/TankProPhysical.swift -framework SwiftUI -framework AppKit -framework CoreMIDI -framework IOKit -framework CryptoKit -o "$app/Contents/MacOS/TankStudio"
xcrun clang -O2 -arch arm64 -isysroot "$sdk" -mmacosx-version-min=14.0 -I"$usb/include/libusb-1.0" -c Recovery/WL83USB.c -o build/wl83.o
xcrun swiftc -swift-version 5 -O -sdk "$sdk" -target arm64-apple-macos14.0 -import-objc-header Recovery/WL83USB.h Recovery/Protocol.swift Recovery/TankProPhysical.swift Recovery/main.swift build/wl83.o -framework CryptoKit -o "$app/Contents/MacOS/PocketTankProBackup"
cp -L "$usb/lib/libusb-1.0.dylib" "$app/Contents/Resources/Backup/libusb-1.0.dylib"
cp Info.plist "$app/Contents/Info.plist"
cp README.md Documentation/ANALYSIS.md LICENSE "$app/Contents/Resources/"
brew info --json=v2 libusb > "$app/Contents/Resources/Backup/libusb-formula.json"
for license in "$usb/COPYING" "$usb/LICENSE" "$usb/share/doc/libusb/COPYING"; do
  [[ ! -f "$license" ]] || cp "$license" "$app/Contents/Resources/Backup/COPYING"
done
codesign --force --sign - "$app/Contents/Resources/Backup/libusb-1.0.dylib"
codesign --force --sign - "$app/Contents/MacOS/PocketTankProBackup"
codesign --force --sign - "$app"
codesign --verify --deep --strict --verbose=2 "$app"
file "$app/Contents/MacOS/TankStudio" "$app/Contents/MacOS/PocketTankProBackup"
ditto -c -k --sequesterRsrc --keepParent "$app" build/Tank-Studio-0.1-arm64.zip
shasum -a 256 build/Tank-Studio-0.1-arm64.zip > build/Tank-Studio-0.1-arm64.zip.sha256
unzip -tq build/Tank-Studio-0.1-arm64.zip
