#!/bin/bash
# SPDX-License-Identifier: MIT
# Offline candidate packaging only; no device access.
set -euo pipefail
[ "$#" -eq 2 ] || { echo 'usage: bash package-fwsc.sh SDK_DIR OUTPUT_DIR' >&2; exit 2; }
sdk="$(realpath "$1")"
out="$(realpath "$2")"
here="$(cd "$(dirname "$0")" && pwd)"
test "$(git -C "$sdk" rev-parse HEAD)" = 60820d5780ee0cca42fa96f3a22906d60decc53b
test "$(git -C "$sdk/bsp" rev-parse HEAD)" = cd76d43ab4b94d6da9a8f1f24f3f4446135196b7
test "$(git -C "$sdk/tools/jl-uboot-tool" rev-parse HEAD)" = adb3f18889e88ac512ce0a3c4d8cc3d3cb30696a
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
source="$tmp/upstream-sdk-reverb.fwsc"
curl --fail --location --proto '=https' --proto-redir '=https' --retry 2 --max-time 120 -o "$source" 'https://raw.githubusercontent.com/dhilowitz/GalaxiaSDK/45d83961646602954565695eb312f4708be60823/firmware/reverb.fwsc'
printf '%s  %s\n' de31580dad0dd51557cd2ef06fe322db33d6e898bdf32f07aede52b9a7c3f4b9 "$source" | sha256sum --check
python3 "$sdk/tools/gx_pkg.py" sdk-files "$source" "$tmp/sdk"
printf '%s  %s\n' 9b1133a76a3ff4052184fcb71e6866304bb158ad24abdb0799d768b44c233c34 "$sdk/build/loader/ota.bin" | sha256sum --check
# A rebuild of the unchanged Galaxia Pro source must reproduce the archived native app.
printf '%s  %s\n' 7b791d4c0669082a89674adc2b86981d69abda8de2bea899572c3400f39764f4 "$out/galaxia-pro/galaxia_pro_dual.bin" | sha256sum --check
package_one() {
  local dir="$1" app="$2" pkg="$3" identity="$4"
  python3 "$sdk/tools/gx_pkg.py" package "$dir/$app" "$dir/$pkg" --sdk "$tmp/sdk"
  python3 "$sdk/tools/gx_pkg.py" package "$dir/$app" "$tmp/repeat.fwsc" --sdk "$tmp/sdk"
  cmp "$dir/$pkg" "$tmp/repeat.fwsc"
  echo "Deterministic package: $pkg"
  python3 "$here/inspect-fwsc.py" "$dir/$pkg" "$dir/$app" --identity "$identity" --manifest "$dir/FWSC-MANIFEST.json"
  python3 "$here/check-admission.py" "$sdk" "$dir/$pkg" "$dir/$app" "$identity"
  (cd "$dir" && sha256sum "$app" *.elf native-report.json "$pkg" FWSC-MANIFEST.json > SHA256SUMS.txt && sha256sum -c SHA256SUMS.txt)
}
package_one "$out/galaxia-pro" galaxia_pro_dual.bin Galaxia-Pro-Lab-901-UNTESTED.fwsc SDK-Galaxia_901
package_one "$out/ebb" occean_ebb_lab.bin OCCEAN-EBB-Lab-922-UNTESTED.fwsc SDK-Galaxia_922
cp "$sdk/bsp/LICENSES/Apache-2.0.txt" "$out/AC79-SDK-APACHE-2.0.txt"
