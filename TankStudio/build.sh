#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
[[ "$(uname -s)" == Darwin ]] || { echo "macOS with Xcode command line tools is required."; exit 1; }
host="$(uname -m)"
[[ "$host" == arm64 || "$host" == x86_64 ]] || { echo "Unsupported macOS host: $host"; exit 1; }
echo "Host: $host; output target: arm64. Offline Swift tests run on the host."
sdk="$(xcrun --sdk macosx --show-sdk-path)"
flash_flags=()
if [[ "${TANK_STUDIO_EXPERIMENTAL_FLASH:-}" == "I_ACCEPT_HARDWARE_RISK" ]]; then
  flash_flags=(-D TANK_STUDIO_EXPERIMENTAL_FLASH)
  echo "WARNING: EXPERIMENTAL FLASHING ENABLED IN APP AND PRIVILEGED HELPER. Real NOR erase/program can brick hardware."
fi
mkdir -p build
# Catch application type errors before offline tests or package downloads.
app_sources=(Sources/*.swift Recovery/Protocol.swift Recovery/TankProPhysical.swift Recovery/PRCTInstall.swift)
frameworks=(-framework SwiftUI -framework AppKit -framework CoreMIDI -framework IOKit -framework CryptoKit -framework Security)
echo "Type-checking complete arm64 application..."
xcrun swiftc ${flash_flags[@]+"${flash_flags[@]}"} -swift-version 5 -parse-as-library -typecheck -sdk "$sdk" -target arm64-apple-macos14.0 "${app_sources[@]}" "${frameworks[@]}"
xcrun swiftc ${flash_flags[@]+"${flash_flags[@]}"} -swift-version 5 -O Sources/ProtocolCore.swift Recovery/Protocol.swift Recovery/TankProPhysical.swift Recovery/PRCTInstall.swift Tests/Studio/main.swift -o build/studio-tests
build/studio-tests "$@"
xcrun swiftc ${flash_flags[@]+"${flash_flags[@]}"} -swift-version 5 -O Sources/ProtocolCore.swift Recovery/Protocol.swift Recovery/TankProPhysical.swift Recovery/PRCTInstall.swift Tests/ROM/main.swift -o build/rom-tests
build/rom-tests
usb="$PWD/build/arm64-libusb"
python3 Recovery/fetch_libusb.py "$usb"
app="build/Tank Studio.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Backup"
xcrun swiftc ${flash_flags[@]+"${flash_flags[@]}"} -swift-version 5 -parse-as-library -O -sdk "$sdk" -target arm64-apple-macos14.0 "${app_sources[@]}" "${frameworks[@]}" -o "$app/Contents/MacOS/TankStudio"
xcrun clang -O2 -arch arm64 -isysroot "$sdk" -mmacosx-version-min=14.0 -I"$usb" -c Recovery/WL83USB.c -o build/wl83.o
xcrun swiftc ${flash_flags[@]+"${flash_flags[@]}"} -swift-version 5 -O -sdk "$sdk" -target arm64-apple-macos14.0 -import-objc-header Recovery/WL83USB.h Sources/ProtocolCore.swift Recovery/Protocol.swift Recovery/TankProPhysical.swift Recovery/PRCTInstall.swift Recovery/main.swift build/wl83.o -framework CryptoKit -o "$app/Contents/MacOS/PocketTankProBackup"
cp "$usb/libusb-1.0.dylib" "$usb/COPYING" "$usb/libusb-1.0.30.tar.gz" "$usb/DEPENDENCIES.json" "$app/Contents/Resources/Backup/"
# Generate all native icon representations from the original 1024px rose artwork.
iconset="build/TankStudio.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" Resources/TankStudio.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
  hi=$((size*2))
  sips -z "$hi" "$hi" Resources/TankStudio.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/TankStudio.icns"
test -s "$app/Contents/Resources/TankStudio.icns"
cp Info.plist "$app/Contents/Info.plist"
cp README.md Documentation/ANALYSIS.md LICENSE "$app/Contents/Resources/"
for binary in "$app/Contents/MacOS/TankStudio" "$app/Contents/MacOS/PocketTankProBackup" "$app/Contents/Resources/Backup/libusb-1.0.dylib"; do
  actual="$(xcrun lipo "$binary" -archs)"
  echo "$binary: $actual"
  [[ "$actual" == arm64 ]] || { echo "Non-arm64 binary: $binary ($actual)"; exit 1; }
  xcrun otool -L "$binary"
done
codesign --force --sign - "$app/Contents/Resources/Backup/libusb-1.0.dylib"
codesign --force --sign - "$app/Contents/MacOS/PocketTankProBackup"
codesign --force --sign - "$app"
codesign --verify --deep --strict --verbose=2 "$app"
file "$app/Contents/MacOS/TankStudio" "$app/Contents/MacOS/PocketTankProBackup"
ditto -c -k --sequesterRsrc --keepParent "$app" build/Tank-Studio-0.5-arm64.zip
shasum -a 256 build/Tank-Studio-0.5-arm64.zip > build/Tank-Studio-0.5-arm64.zip.sha256
unzip -tq build/Tank-Studio-0.5-arm64.zip
