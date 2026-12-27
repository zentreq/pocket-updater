#!/bin/sh
# SPDX-License-Identifier: MIT
# Native target build; no install, no flash. Fresh pinned, complete SDK checkout.
set -eu
[ "$#" -eq 1 ] || { echo "usage: JIELI_TOOLCHAIN=/path/to/toolchain sh native-build.sh /path/to/GalaxiaSDK" >&2; exit 2; }
src=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
sdk=$(CDPATH= cd -- "$1" && pwd)
pin=60820d5780ee0cca42fa96f3a22906d60decc53b
[ "$(git -C "$sdk" rev-parse HEAD)" = "$pin" ] || { echo "SDK checkout must be $pin" >&2; exit 1; }
[ -f "$sdk/bsp/chip/crt0.S" ] || { echo "SDK BSP missing: git submodule update --init --recursive" >&2; exit 1; }
: "${JIELI_TOOLCHAIN:?Set JIELI_TOOLCHAIN to the verified JieLi Linux toolchain directory}"
export JIELI_TOOLCHAIN
[ -x "$JIELI_TOOLCHAIN/pi32v2/bin/clang" ] || { echo "PI32v2 compiler missing" >&2; exit 1; }
sh "$src/stage-sdk.sh" "$sdk"
(cd "$sdk" && ./build.sh galaxia_pro_dual)
od="$sdk/build/galaxia_pro_dual"
python3 "$src/sdk/native_report.py" "$od/galaxia_pro_dual.elf" "$od/galaxia_pro_dual.bin" > "$od/native-report.json"
cat "$od/native-report.json"
