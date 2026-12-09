#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bundle="$1"
archs=(--arch "$(uname -m)")
if [[ "${2:-}" == universal ]]; then archs=(--arch arm64 --arch x86_64); fi
pin=408ac4c0e7b7cec0ffb0b008431108bb24074261
mkdir -p build
# Fresh, detached source; avoid trusting an existing edited dependency.
rm -rf build/FM1Kit
git init -q build/FM1Kit
git -C build/FM1Kit fetch -q --depth=1 https://github.com/ocean/FM1Kit.git "$pin"
git -C build/FM1Kit checkout -q --detach FETCH_HEAD
[[ "$(git -C build/FM1Kit rev-parse HEAD)" == "$pin" ]]
# The SDK has exposed destroyWithOptions: on older macOS where the selector
# was absent. Preserve the existing Pocket Updater compatibility fallback.
python3 - <<'PY'
from pathlib import Path
p=Path("build/FM1Kit/Sources/FM1Rescue/USBDownloadModeConnection.swift")
s=p.read_text()
a="device.destroy(options: [.deviceSurrender])"
assert s.count(a)==2
p.write_text(s.replace(a,'if device.responds(to: NSSelectorFromString("destroyWithOptions:")) { device.destroy(options: [.deviceSurrender]) } else { device.destroy() }'))
# Expose only the value initializer to construct a backup from bounded, already
# verified in-memory bytes. Avoid reopening privileged user paths in FM1Kit.
p=Path("build/FM1Kit/Sources/FM1Rescue/FlashBackup.swift")
s=p.read_text()
a="    init(bytes: [UInt8], uniqueID:"
assert s.count(a)==1
p.write_text(s.replace(a,"    public init(bytes: [UInt8], uniqueID:"))
PY
res="$bundle/Contents/Resources/FM1Kit"
mkdir -p "$res"
for name in mflr-loader-a.bin mflr-loader-b.bin; do
  cp "build/FM1Kit/Sources/FM1Rescue/Resources/$name" "$res/$name"
done
(cd "$res"; printf '%s\n' 'ae0cdf4965cc2438a362e933ccf11d41159322d67f2dc630a61ab84cc58e04d7  mflr-loader-a.bin' '6f9d97fcd3b16a74dd2b056ebca5e516c56a1c789a4b46b5afdd824d42fd684f  mflr-loader-b.bin' | shasum -a 256 -c -)
cp build/FM1Kit/LICENSE "$res/FM1Kit-LICENSE.txt"
cp build/FM1Kit/Sources/FM1Rescue/Resources/NOTICE.md "$res/NOTICE.md"
# Build only our backup-only executable, not the general fm1probe tool.
swift build --package-path FM1Helper --scratch-path "$PWD/build/fm1-helper" -c release "${archs[@]}" --product PocketFM1Backup
bin=$(swift build --package-path FM1Helper --scratch-path "$PWD/build/fm1-helper" -c release "${archs[@]}" --show-bin-path)
cp "$bin/PocketFM1Backup" "$bundle/Contents/MacOS/PocketFM1Backup"
codesign --force --sign - "$bundle/Contents/MacOS/PocketFM1Backup"
"$bundle/Contents/MacOS/PocketFM1Backup" --fm1-self-test

# Separate, unprivileged MIDI-only restore helper; no ROM write API or privilege route.
swift build --package-path FM1Helper --scratch-path "$PWD/build/fm1-helper" -c release "${archs[@]}" --product PocketFM1Restore
cp "$bin/PocketFM1Restore" "$bundle/Contents/MacOS/PocketFM1Restore"
codesign --force --sign - "$bundle/Contents/MacOS/PocketFM1Restore"
if [[ -n "${POCKET_FM1_STOCK_FIXTURE:-}" ]]; then
  "$bundle/Contents/MacOS/PocketFM1Restore" --self-test "$POCKET_FM1_STOCK_FIXTURE"
fi

