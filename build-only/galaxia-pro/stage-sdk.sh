#!/bin/sh
# SPDX-License-Identifier: MIT
# Stage a new SDK example without overwriting an existing example.
set -eu
[ "$#" -eq 1 ] || { echo "usage: sh stage-sdk.sh /path/to/GalaxiaSDK" >&2; exit 2; }
src=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
sdk=$(CDPATH= cd -- "$1" && pwd)
[ -f "$sdk/runtime/gx_runtime.c" ] && [ -f "$sdk/build.sh" ] || {
    echo "Not a GalaxiaSDK checkout" >&2; exit 1;
}
dest="$sdk/examples/galaxia_pro_dual"
# No overwrite, even if the build would fail later.
mkdir "$dest" || { echo "Example already exists; choose a fresh SDK checkout" >&2; exit 1; }
python3 "$src/sdk/profile_runtime.py" "$sdk/runtime/gx_runtime.c" "$dest/gx_profile_runtime.inc" || { rmdir "$dest"; exit 1; }
cp "$src/sdk/main.c" "$dest/main.c"
cp "$src/gp_arena.c" "$src/gp_arena.h" "$src/fx_dual.c" "$src/fx_dual.h" "$dest/"
printf 'Staged %s\n' "$dest"
printf 'Build only with SDK BSP initialized and JIELI_TOOLCHAIN set: cd "%s" && ./build.sh galaxia_pro_dual\n' "$sdk"
