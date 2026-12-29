#!/bin/sh
# SPDX-License-Identifier: MIT
set -eu
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
: "${CC:=cc}"
: "${SANITIZERS:=-fsanitize=address,undefined,float-cast-overflow}"
"$CC" -std=c99 -O1 -g -Wall -Wextra -Werror $SANITIZERS -I../src \
    ebb.c ../src/fx_occean.c test.c -o "$out/ebb"
"$out/ebb"

"$CC" -std=c99 -O1 -g -Wall -Wextra -Werror $SANITIZERS -I../src \
    ebb.c ../src/fx_occean.c test_texture.c -lm -o "$out/texture"
"$out/texture"

"$CC" -std=c99 -O1 -g -Wall -Wextra -Werror $SANITIZERS -I. -I../src \
    ebb.c ../src/fx_occean.c sdk/test_adapter.c -o "$out/adapter"
"$out/adapter"

"$CC" -std=c99 -O1 -g -Wall -Wextra -Werror $SANITIZERS -I../src \
    ebb.c ../src/fx_occean.c test_921.c -lm -o "$out/ebb921"
"$out/ebb921"

"$CC" -std=c99 -O1 -g -Wall -Wextra -Werror $SANITIZERS -I../src \
    ebb.c ../src/fx_occean.c test_922.c -lm -o "$out/ebb922"
"$out/ebb922"
