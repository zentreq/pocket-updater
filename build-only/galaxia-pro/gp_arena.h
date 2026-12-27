/* SPDX-License-Identifier: MIT */
#ifndef GP_ARENA_H
#define GP_ARENA_H
#include <stddef.h>

typedef struct {
    unsigned char *base;
    size_t size, used, peak;
} gp_arena;

/* Initialization/reset/allocation are not audio-callback operations. Backing
 * storage is caller-owned, writable, and must outlive the arena. */
int gp_arena_init(gp_arena *a, void *memory, size_t bytes);
void *gp_arena_alloc(gp_arena *a, size_t bytes, size_t alignment);
void gp_arena_clear(gp_arena *a);  /* zero live allocation contents, retain layout */
#endif
