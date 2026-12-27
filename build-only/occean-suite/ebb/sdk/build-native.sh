#!/bin/sh
# SPDX-License-Identifier: MIT
# Build only; no flash, install, or FWSC package.
set -eu
[ "$#" -eq 1 ] || { echo 'usage: JIELI_TOOLCHAIN=/absolute/toolchain sh build-native.sh /path/to/clean/GalaxiaSDK' >&2; exit 2; }
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
sdk=$(CDPATH= cd -- "$1" && pwd)
: "${JIELI_TOOLCHAIN:?Set verified JieLi Linux x86-64 toolchain path}"
export JIELI_TOOLCHAIN
[ -x "$JIELI_TOOLCHAIN/pi32v2/bin/clang" ]
sh "$here/stage-native.sh" "$sdk"
(cd "$sdk" && ./build.sh occean_ebb_lab)
output="$sdk/build/occean_ebb_lab"
python3 "$here/native_report.py" "$output/occean_ebb_lab.elf" "$output/occean_ebb_lab.bin" > "$output/native-report.json"
cat "$output/native-report.json"
