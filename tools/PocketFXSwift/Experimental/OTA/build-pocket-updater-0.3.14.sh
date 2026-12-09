#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Builds the main app on your Mac; reuses only the exact existing 0.3.12
# resources and compiled helpers from YOUR local ZIP. Nothing is downloaded.
set -euo pipefail
[[ $(uname -s) == Darwin ]] || { echo 'Run on macOS with Apple Command Line Tools.' >&2; exit 1; }
kit=$(cd "$(dirname "$0")" && pwd)
# Accept the original ZIP or its unpacked .app, independent of filename.
# If a stale path is supplied, look in common local locations.
command -v python3 >/dev/null
base=$(python3 "$kit/resolve-base.py" "${1:-}")
printf 'Using verified 0.3.12 resources: %s\n' "$base"
src=${2:-"$PWD"}
[[ -d "$src/tools/PocketFXSwift/Sources" ]] && src="$src/tools/PocketFXSwift"
cd "$src"
[[ -f Sources/App.swift && -f Sources/Updater.swift && -f Sources/Backup.swift ]] || { echo 'Missing PocketFXSwift source directory.' >&2; exit 1; }
command -v xcrun >/dev/null
command -v python3 >/dev/null
sdk=$(xcrun --sdk macosx --show-sdk-path)
arch=$(uname -m)
[[ "$arch" == arm64 || "$arch" == x86_64 ]] || exit 1
# Resolve-base verifies the complete original bundle or exact archive.
mkdir -p build
stage=$(mktemp -d "$PWD/build/ota-stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
old="$stage/original/Pocket Updater.app"
mkdir -p "$stage/original"
if [[ -d "$base" ]]; then
  /usr/bin/ditto "$base" "$old"
else
  /usr/bin/ditto -x -k "$base" "$stage/original"
fi
[[ -d "$old" ]] || { echo 'Original application missing'; exit 1; }
python3 "$kit/resolve-base.py" "$old" >/dev/null
codesign --verify --deep --strict "$old"
app="$stage/Pocket Updater 0.3.14.app"
mv "$old" "$app"
# Retain the existing helpers exactly, check their architecture before building.
for helper in PocketFXBackup PocketFM1Backup PocketFM1Restore; do
  xcrun lipo "$app/Contents/MacOS/$helper" -verify_arch "$arch"
done
python3 - "$stage" "$app" <<'PY'
import pathlib, plistlib, sys, hashlib
stage,app=map(pathlib.Path,sys.argv[1:]); src=pathlib.Path('Sources/App.swift').read_text()
assert 'PadStockRead.capture' in src, 'Use the pad-stock-backup source, not main.'
assert 'private let padOnlyEdition = true' not in src, 'Use the full source, not a generated pad-only variant.'
def replace(old,new):
    global src
    assert src.count(old)==1, 'Unexpected source: '+old
    src=src.replace(old,new,1)
# Support the previously downloaded source as well as the integrated branch.
if 'BluetoothOTAView(usbBusy:' not in src:
    replace('nav("Firmware", "arrow.up.circle",0);nav("Backups","externaldrive",2);nav("Diagnostics","waveform.path",1)', 'nav("Firmware / USB", "arrow.up.circle",0);nav("Bluetooth OTA","antenna.radiowaves.left.and.right",3);nav("Backups","externaldrive",2);nav("Diagnostics","waveform.path",1)')
    replace('else if page == 2 { originalBackup } else { diagnostics }','else if page == 2 { originalBackup } else if page == 3 { BluetoothOTAView(usbBusy:model.busy) } else { diagnostics }')
# Older source archive lacks the immediate identification log and automatic private selection.
if 'Scan requested: enumerating CoreMIDI' not in src:
    replace('func scan() {\n        guard !busy else { return }; busy=true;', 'func scan() {\n        guard !busy else { append("Scan blocked: busy"); return }\n        append("Scan requested: enumerating CoreMIDI devices and private endpoints.")\n        busy=true;')
if 'if ports.count == 1 { self.identify() }' in src and 'let service = ports.filter' in src:
    replace('if ports.count == 1 { self.identify() }','if ports.count == 1 || service.count == 1 { self.identify() }')
if 'guard !busy,let p=ports.first(where:{$0.source == selected}) else { return }; busy=true;' in src:
    replace('guard !busy,let p=ports.first(where:{$0.source == selected}) else { return }; busy=true;','guard !busy else { append("Identify blocked: busy"); return }; guard let p=ports.first(where:{$0.source == selected}) else { append("Identify blocked: no selected MIDI endpoint"); return }; busy=true;')
    if 'append("Identifying ' not in src:
        replace('status="Reading device identity…"; fraction=nil','status="Reading device identity…"; fraction=nil\n        append("Identifying \\(p.name) [IN \\(p.source), OUT \\(p.destination)]")')
(stage/'App.swift').write_text(src)
info_path=app/'Contents/Info.plist'
info=plistlib.loads(info_path.read_bytes()); assert info['CFBundleShortVersionString']=='0.3.12'
icon=app/'Contents/Resources/AppIcon.icns'
assert hashlib.sha256(icon.read_bytes()).hexdigest()=='36528be2296ed23bb4426492c592833742fcb183a6f6bede6e903145a2e53d44'
info.update(CFBundleIdentifier='local.pocketfx.devicetools.ota-preview', CFBundleShortVersionString='0.3.14', CFBundleVersion='26', CFBundleIconFile='AppIcon', NSBluetoothAlwaysUsageDescription='Pocket Updater discovers Bluetooth services and reads supported M-VAVE device identities. No wireless firmware write is enabled in this preview.', NSBluetoothPeripheralUsageDescription='Pocket Updater discovers Bluetooth services on your selected controller.')
info_path.write_bytes(plistlib.dumps(info))
PY
# Confirm pure protocol code compiles; the actual macOS compilation follows.
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -O -sdk "$sdk" -target "$arch-apple-macos12.0" \
 Sources/Protocol.swift Sources/FirmwareDownload.swift Sources/Updater.swift Sources/MIDI.swift Sources/Backup.swift \
 "$kit/BluetoothOTAProtocol.swift" "$kit/BluetoothOTA.swift" "$stage/App.swift" \
 -framework SwiftUI -framework AppKit -framework CoreMIDI -framework CoreText -framework IOKit -framework Security -framework CoreBluetooth \
 -o "$stage/PocketFX.new"
mv "$stage/PocketFX.new" "$app/Contents/MacOS/PocketFX"
chmod +x "$app/Contents/MacOS/PocketFX"
# Sign only the changed app bundle. Keep nested helper signatures unchanged.
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
zip="$PWD/build/Pocket-Updater-0.3.14-OTA-Preview-$arch.zip"
if [[ -e "$zip" ]]; then zip="$PWD/build/Pocket-Updater-0.3.14-OTA-Preview-$arch-$(date +%Y%m%d-%H%M%S).zip"; fi
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
shasum -a 256 "$zip"
echo "Built: $zip"
echo 'USB support inherited from source and existing helper bundle; wireless diagnostics only. No devices written.'
if [[ ${POCKETFX_NO_REVEAL:-0} != 1 ]]; then open -R "$zip"; fi
