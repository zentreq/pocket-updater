# SPDX-License-Identifier: MIT
CC ?= cc
CFLAGS ?= -O2 -g
WARN = -std=c99 -Wall -Wextra -Wpedantic -Werror
SRC = gp_arena.c fx_dual.c tests/test_dual.c
.PHONY: test sanitize clean
test: build/test_dual build/test_sdk
	./build/test_dual
	./build/test_sdk
build/test_dual: $(SRC) gp_arena.h fx_dual.h
	mkdir -p build
	$(CC) $(WARN) $(CFLAGS) -I. $(SRC) -lm -o $@
build/test_sdk: gp_arena.c fx_dual.c tests/test_sdk.c sdk/main.c tests/sdk_stub/gx_runtime.c gp_arena.h fx_dual.h
	mkdir -p build
	$(CC) $(WARN) $(CFLAGS) -I. -DGP_HOST_TEST -Itests/sdk_stub gp_arena.c fx_dual.c tests/test_sdk.c -o $@
sanitize:
	mkdir -p build
	$(CC) $(WARN) -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer -I. $(SRC) -lm -o build/test_dual_san
	./build/test_dual_san
	$(CC) $(WARN) -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer -I. -DGP_HOST_TEST -Itests/sdk_stub gp_arena.c fx_dual.c tests/test_sdk.c -o build/test_sdk_san
	./build/test_sdk_san
clean:
	rm -rf build
