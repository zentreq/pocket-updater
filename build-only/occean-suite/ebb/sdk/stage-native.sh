#!/bin/sh
# SPDX-License-Identifier: MIT
# Prepare a disposable, exact GalaxiaSDK tree. Build-only, no flash/package.
set -eu
[ "$#" -eq 1 ] || { echo 'usage: sh stage-native.sh /path/to/clean/GalaxiaSDK' >&2; exit 2; }
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
sdk=$(CDPATH= cd -- "$1" && pwd)
[ "$(git -C "$sdk" rev-parse HEAD)" = '60820d5780ee0cca42fa96f3a22906d60decc53b' ]
[ "$(git -C "$sdk/bsp" rev-parse HEAD)" = 'cd76d43ab4b94d6da9a8f1f24f3f4446135196b7' ]
[ "$(git -C "$sdk/tools/jl-uboot-tool" rev-parse HEAD)" = 'adb3f18889e88ac512ce0a3c4d8cc3d3cb30696a' ]
for d in "$sdk" "$sdk/bsp" "$sdk/tools/jl-uboot-tool"; do git -C "$d" diff --exit-code HEAD; done
out="$sdk/examples/occean_ebb_lab"
mkdir "$out" || { echo 'Refusing to overwrite an existing example' >&2; exit 1; }
cp "$here/main.c" "$out/main.c"
cp "$here/../ebb.c" "$out/fx_ebb.c"
cp "$here/../ebb.h" "$out/ebb.h"
cp "$here/../../src/fx_occean.c" "$here/../../src/occean.h" "$out/"
printf 'Staged %s; build with SDK build.sh occean_ebb_lab; never flash automatically.\n' "$out"
