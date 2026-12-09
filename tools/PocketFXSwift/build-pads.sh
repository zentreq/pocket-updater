#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")"
[[ $(uname -s) == Darwin ]] || { echo 'Requires macOS.' >&2; exit 1; }
sdk=$(xcrun --sdk macosx --show-sdk-path)
arch=$(uname -m)
mkdir -p build
stage=$(mktemp -d "$PWD/build/pad-stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Pocket Updater Pads.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
python3 - "$stage" <<'PY'
import pathlib, plistlib, sys
stage=pathlib.Path(sys.argv[1]); src=pathlib.Path('Sources/App.swift').read_text()
assert 'PadStockRead.capture' in src
def replace(old,new):
    global src
    assert src.count(old)==1, 'Unexpected source: '+old
    src=src.replace(old,new,1)
replace('private func pocketFont(_ size: CGFloat,_ weight: String = "Regular") -> Font { .custom("Metropolis-\\(weight)",size:size) }','private func pocketFont(_ size: CGFloat,_ weight: String = "Regular") -> Font { .system(size:size) }')
replace('final class Model: ObservableObject {','private let padOnlyEdition = true\nfinal class Model: ObservableObject {')
replace('var canBackUpFM1:Bool { guard let d=detected else {return false};','var canBackUpFM1:Bool { guard !padOnlyEdition,let d=detected else {return false};')
replace('var canBackUp: Bool {\n        guard let d = detected','var canBackUp: Bool {\n        guard !padOnlyEdition,let d = detected')
replace('var updateBlocker: String? {','var updateBlocker: String? {\n        if padOnlyEdition { return "Pad extraction edition: firmware installation disabled." }')
replace('var stockRestoreBlocker:String? {','var stockRestoreBlocker:String? {\n        if padOnlyEdition { return "Pad extraction edition: restore disabled." }')
replace('func checkUSBAccess() {','func checkUSBAccess() {\n        if padOnlyEdition { append("ROM USB diagnostics unavailable in pad extraction edition. Use MIDI Scan."); return }')
replace('WindowGroup("Pocket Updater")','WindowGroup("Pocket Updater — Pads (read-only)")')
(stage/'PadApp.swift').write_text(src)
with open('Resources/Info.plist','rb') as f: info=plistlib.load(f)
info.update(CFBundleIdentifier='local.pocketfx.devicetools.pads',CFBundleName='Pocket Updater Pads',CFBundleDisplayName='Pocket Updater Pads',CFBundleShortVersionString='0.3.13',CFBundleVersion='25')
info.pop('NSRemovableVolumesUsageDescription',None)
info.pop('CFBundleIconFile',None)
with (stage/'Pocket Updater Pads.app/Contents/Info.plist').open('wb') as f: plistlib.dump(info,f)
PY
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -O -sdk "$sdk" -target "$arch-apple-macos12.0" \
  Sources/Protocol.swift Sources/FirmwareDownload.swift Sources/Updater.swift Sources/MIDI.swift Sources/Backup.swift "$stage/PadApp.swift" \
  -framework SwiftUI -framework AppKit -framework CoreMIDI -framework CoreText -framework IOKit -framework Security \
  -o "$app/Contents/MacOS/PocketFX"
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
zip="$PWD/build/Pocket-Updater-0.3.13-Pads-$arch.zip"
[[ ! -e "$zip" ]] || { echo "Archive already exists: $zip"; exit 1; }
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
shasum -a 256 "$zip"
echo "Built: $zip"
if [[ ${POCKETFX_NO_REVEAL:-0} != 1 ]]; then open -R "$zip"; fi
