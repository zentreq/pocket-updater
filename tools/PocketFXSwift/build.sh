#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ $(uname -s) != Darwin ]]; then echo 'Run this build on macOS with Apple Command Line Tools.' >&2; exit 1; fi
command -v xcrun >/dev/null || { echo 'Install Command Line Tools: xcode-select --install'; exit 1; }
command -v python3 >/dev/null || { echo 'Python 3.9+ is required to bundle backup support.'; exit 1; }
sdk=$(xcrun --sdk macosx --show-sdk-path)
arch=$(uname -m)
echo "Pocket Updater native build -- source: $PWD"
[[ "$arch" == arm64 || "$arch" == x86_64 ]] || { echo "Unsupported architecture: $arch"; exit 1; }
mkdir -p build
if [[ -z ${POCKET_FOMAJAM_FIXTURE:-} ]]; then
  mkdir -p build/fixtures
  export POCKET_FOMAJAM_FIXTURE="$PWD/build/fixtures/fomajam-bt-0.1.12.fwsc"
  curl -fsSL --retry 2 -o "$POCKET_FOMAJAM_FIXTURE" https://github.com/konsumer/fomajam/releases/download/v0.1.12/fomajam-bt-0.1.12.fwsc
fi
echo "8821af5045646b35e671ae328d8e94dfa6f4ffa885c8e392a03532de47e32852  $POCKET_FOMAJAM_FIXTURE" | shasum -a 256 -c -
# Actual public GalaxiaSDK installer fixtures. Fetch the immutable pages commit;
# no vendor firmware or private backup is needed by CI.
mkdir -p build/fixtures
export POCKET_GALAXIA_FIXTURES="$PWD/build/fixtures/gx-reverb.fwsc:$PWD/build/fixtures/gx-multi-fx.fwsc"
gxbase='https://raw.githubusercontent.com/dhilowitz/GalaxiaSDK/45d83961646602954565695eb312f4708be60823/firmware'
curl -fsSL --retry 2 -o build/fixtures/gx-reverb.fwsc "$gxbase/reverb.fwsc"
curl -fsSL --retry 2 -o build/fixtures/gx-multi-fx.fwsc "$gxbase/multi-fx.fwsc"
printf '%s\n' 'de31580dad0dd51557cd2ef06fe322db33d6e898bdf32f07aede52b9a7c3f4b9  build/fixtures/gx-reverb.fwsc' '1b4170e076e4ed986a7303fae2326772d2a13aa4269f638e83a258e0baf2a681  build/fixtures/gx-multi-fx.fwsc' | shasum -a 256 -c -
# Exact public distribution files; tests parse and plan only, never write hardware.
export POCKET_EXPERIMENTAL_FIXTURES="$PWD/build/fixtures/galaxia-pro-lab-901.fwsc:$PWD/build/fixtures/occean-ebb-920.fwsc"
distribution='https://raw.githubusercontent.com/zentreq/galactic-euphoria/fd17d2fcf0d44a549d8ca5743ec734e46bebde5c/firmware/bench-901-920'
curl -fsSL --retry 2 -o build/fixtures/galaxia-pro-lab-901.fwsc "$distribution/Galaxia-Pro-Lab-901-UNTESTED.fwsc"
curl -fsSL --retry 2 -o build/fixtures/occean-ebb-920.fwsc "$distribution/OCCEAN-EBB-Lab-920-UNTESTED.fwsc"
printf '%s\n' 'f11733172651c6738e55ca86a9f8c05b55368d79972ed32ed6c3a42c5835e389  build/fixtures/galaxia-pro-lab-901.fwsc' '3f8ba981f86841e90dce54e65342bf172d0e41b9016659941726fe164eeb8a8b  build/fixtures/occean-ebb-920.fwsc' | shasum -a 256 -c -
xcrun swiftc -swift-version 5 Sources/Protocol.swift Sources/StereoPedal.swift Sources/Updater.swift Sources/Backup.swift Tests/main.swift -o build/protocol-tests
./build/protocol-tests
xcrun swiftc -swift-version 5 Sources/Protocol.swift Sources/Updater.swift Sources/PadSettings.swift Tests/PadSettings/main.swift -o build/pad-settings-tests
./build/pad-settings-tests
xcrun swiftc -swift-version 5 Sources/JieliROMEntry.swift Tests/ROMEntry/main.swift -o build/rom-entry-tests
./build/rom-entry-tests
xcrun swiftc -swift-version 5 Sources/BLELabSnapshot.swift Tests/BLELab/main.swift -o build/ble-lab-tests
./build/ble-lab-tests
xcrun swiftc -swift-version 5 Sources/ScriptLab.swift Tests/ScriptLab/main.swift -o build/script-lab-tests
./build/script-lab-tests
xcrun swiftc -swift-version 5 Sources/V100Management.swift Tests/V100Management/main.swift -o build/v100-management-tests
./build/v100-management-tests
xcrun swiftc -swift-version 5 Sources/HardwareProbeProtocol.swift Tests/HardwareProbe/main.swift -o build/hardware-probe-tests
./build/hardware-probe-tests
xcrun swiftc -swift-version 5 Sources/HardwareProbeProtocol.swift Sources/PerformanceProtocol.swift Tests/Performance/main.swift -o build/performance-tests
./build/performance-tests
xcrun swiftc -swift-version 5 -O Sources/Protocol.swift Sources/FirmwareDownload.swift Tests/Import/main.swift -framework CryptoKit -o build/firmware-import-tests
./build/firmware-import-tests
mkdir -p build/fixtures
ghr="$PWD/build/fixtures/ghr_ambient_app.bin"
if [[ ! -f "$ghr" ]]; then
  curl -fsSL --retry 2 -o "$ghr" 'https://raw.githubusercontent.com/zentreq/ghr-ambient-tank-g/e59e7adeaa8c939edfa4d2c41ab1b2439c78eaa0/GHR%20AMBIENT%200.11%20for%20Windows/ghr_ambient_app.bin'
fi
echo "cf8cef6c78438eea8b2d33608a51464397ee104e02500df74ddbebbd53350d16  $ghr" | shasum -a 256 -c -
xcrun swiftc -swift-version 5 -O Sources/Protocol.swift Sources/StereoPedal.swift Sources/Backup.swift Sources/ROMBackup.swift Sources/TankGInstall.swift Tests/ROM/main.swift -o build/native-rom-tests
POCKET_GHR_APP="$ghr" ./build/native-rom-tests
python3 Backup/test_dump.py
xcrun swiftc -swift-version 5 -O Sources/Protocol.swift Sources/TankProPhysical.swift Tests/TankProROM/main.swift -o build/tank-pro-rom-tests
./build/tank-pro-rom-tests
app="$PWD/build/Pocket Updater.app"
# Stage the new bundle separately: an unsuccessful build does not replace a prior build.
stage=$(mktemp -d "$PWD/build/stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
bundle="$stage/Pocket Updater.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources/Fonts"
cp Resources/Info.plist "$bundle/Contents/Info.plist"
cp LICENSE "$bundle/Contents/Resources/LICENSE.txt"
cp README.md "$bundle/Contents/Resources/README.txt"
# Compile before fetching assets so source errors appear immediately.
echo "Compiling native Swift application for ${arch}..."
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -O -sdk "$sdk" -target "$arch-apple-macos12.0" \
  Sources/Protocol.swift Sources/StereoPedal.swift Sources/TankProPhysical.swift Sources/FirmwareDownload.swift Sources/Updater.swift Sources/MIDI.swift Sources/Backup.swift Sources/JieliROMEntry.swift Sources/JieliROMUSB.swift Sources/App.swift Sources/BluetoothOTA.swift Sources/BLELabSnapshot.swift Sources/BLELabView.swift Sources/ScriptLab.swift Sources/ScriptLabView.swift Sources/V100Management.swift Sources/HardwareProbeProtocol.swift Sources/HardwareProbe.swift Sources/HardwareProbeView.swift Sources/PerformanceProtocol.swift Sources/PerformanceLab.swift Sources/PerformanceLabView.swift Sources/BluetoothOTAProtocol.swift Sources/JieliHashPair.swift Sources/PadFirmwareFile.swift Sources/PadRCSPTransfer.swift Sources/PadUSBWriter.swift Sources/PadMIDIVerifier.swift Sources/PadSettings.swift Sources/PadSettingsView.swift Sources/PadWriteAdmission.swift Sources/RCSPInstallSession.swift Sources/VendorFirmwareHandoff.swift \
  -framework SwiftUI -framework AppKit -framework CoreMIDI -framework CoreText -framework IOKit -framework Security -framework CoreBluetooth -framework IOBluetooth \
  -o "$bundle/Contents/MacOS/PocketFX"
xcrun --sdk macosx swiftc -swift-version 5 -O -sdk "$sdk" -target "$arch-apple-macos12.0" \
  Sources/Protocol.swift Sources/StereoPedal.swift Sources/ROMBackup.swift Sources/TankGInstall.swift Sources/NativeUSB.swift BackupHelper/main.swift \
  -framework IOKit -framework IOUSBHost -o "$bundle/Contents/MacOS/PocketFXBackup"
codesign --force --sign - "$bundle/Contents/MacOS/PocketFXBackup"
if [[ "${POCKET_SKIP_FM1_HELPERS:-0}" == "1" ]]; then
  echo "Skipping FM-1 helpers for Command Line Tools-only local build."
else
  bash FM1Helper/build_fm1_helper.sh "$bundle"
fi
python3 Backup/build_support.py "$bundle/Contents/Resources/Backup"
cp "$ghr" "$bundle/Contents/Resources/Backup/ghr_ambient_app.bin"
codesign --force --sign - "$bundle/Contents/Resources/Backup/libusb-1.0.dylib"
# Separate WL83 helper; use the exact bundled libusb source header for its dynamic bridge.
libusb_src="$bundle/Contents/Resources/Backup/Source/libusb-1.0.30.tar.gz"
header=$(tar -tzf "$libusb_src" | grep '/libusb/libusb.h$')
mkdir -p build/wl83-include
tar -xOzf "$libusb_src" "$header" > build/wl83-include/libusb.h
xcrun --sdk macosx clang -O2 -target "$arch-apple-macos12.0" -isysroot "$sdk" -I build/wl83-include \
  -c TankProHelper/WL83USB.c -o build/wl83-usb.o
xcrun --sdk macosx swiftc -swift-version 5 -O -sdk "$sdk" -target "$arch-apple-macos12.0" \
  -import-objc-header TankProHelper/WL83USB.h Sources/Protocol.swift Sources/TankProPhysical.swift TankProHelper/main.swift build/wl83-usb.o \
  -o "$bundle/Contents/MacOS/PocketTankProBackup"
codesign --force --sign - "$bundle/Contents/MacOS/PocketTankProBackup"
python3 -I -S -B "$bundle/Contents/Resources/Backup/dump.py" --check-runtime
"$bundle/Contents/MacOS/PocketFXBackup" --check-runtime
base='https://raw.githubusercontent.com/zentreq/beocreate/1afe3d701cc1947b8225f45c03f674ff4aed1814/Beocreate2/beo-system/common/fonts'
# No font files are distributed in this source archive; fetch the exact Beocreate fonts locally.
while read -r name expected; do
  f="$bundle/Contents/Resources/Fonts/Metropolis-$name.otf"
  curl -fLsS --retry 2 "$base/Metropolis-$name.otf" -o "$f"
  [[ $(git hash-object "$f") == "$expected" ]] || { echo "Font hash mismatch: $name" >&2; exit 1; }
done <<'FONTS'
Light fa71f205cde0c9527adda086fe2ca4911643a6ce
Regular 74c74e09c99bdb5213777f15fd507b6d405d2ab8
Medium aee4d98c48a94810291c69913f2b0c764403efde
SemiBold 2fb1be69d87044ace3e95d497dfda9fdb34af41b
Bold 40a8a16829a81b554e1700158b23457a36b76253
RegularItalic 84760dbd4cd4617a0b4767983c7c7a9d5df413ba
FONTS
curl -fLsS --retry 2 'https://raw.githubusercontent.com/njugunagathere/Metropolis/738e74cea1b5bcef8b3c4fc8f4441829c102867f/Open%20Font%20License.md' -o "$bundle/Contents/Resources/Fonts/OFL.md"
grep -qi 'SIL OPEN FONT LICENSE' "$bundle/Contents/Resources/Fonts/OFL.md" || { echo 'Font licence missing'; exit 1; }
mkdir "$stage/AppIcon.iconset"
xcrun swift Resources/render_icon.swift "$stage/AppIcon.png"
for n in 16 32 128 256 512; do
  sips -z "$n" "$n" "$stage/AppIcon.png" --out "$stage/AppIcon.iconset/icon_${n}x${n}.png" >/dev/null
  d=$((n*2)); sips -z "$d" "$d" "$stage/AppIcon.png" --out "$stage/AppIcon.iconset/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns "$stage/AppIcon.iconset" -o "$bundle/Contents/Resources/AppIcon.icns"
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign - "$bundle"
# Keep a prior successful build until all checks above pass.
if [[ -e "$app" ]]; then mv "$app" "$stage/Previous.app"; fi
mv "$bundle" "$app"
echo "Built: $app"
echo 'Nothing has been written to a connected device.'
if [[ ${POCKETFX_NO_REVEAL:-0} != 1 ]]; then open -R "$app"; fi



