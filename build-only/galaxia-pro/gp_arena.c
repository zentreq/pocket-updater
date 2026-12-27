/* SPDX-License-Identifier: MIT */
#include "gp_arena.h"
#include <stdint.h>
/* GalaxiaSDK is freestanding and supplies its own word-accelerated libc.
 * Do not include the toolchain's newlib headers on PI32v2. */
#if defined(__PI32V2__)
extern void *memset(void *dst, int value, unsigned bytes);
#else
#include <string.h>
#endif

int gp_arena_init(gp_arena *a, void *memory, size_t bytes)
{
    if (!a || !memory || !bytes || bytes > UINTPTR_MAX - (uintptr_t)memory)
        return -1;
    a->base = memory;
    a->size = bytes;
    a->used = a->peak = 0;
    return 0;
}

void *gp_arena_alloc(gp_arena *a, size_t bytes, size_t alignment)
{
    size_t padding, start;
    uintptr_t addr;
    if (!a || !a->base || !bytes || !alignment ||
        (alignment & (alignment - 1)) || alignment > UINTPTR_MAX ||
        a->used > a->size)
        return NULL;
    addr = (uintptr_t)a->base + a->used;
    padding = (size_t)((-(uintptr_t)addr) & (alignment - 1));
    if (padding > a->size - a->used)
        return NULL;
    start = a->used + padding;
    if (bytes > a->size - start)
        return NULL;
    memset(a->base + start, 0, bytes);
    a->used = start + bytes;
    if (a->used > a->peak)
        a->peak = a->used;
    return a->base + start;
}

void gp_arena_clear(gp_arena *a)
{
    if (a && a->base && a->used <= a->size)
        memset(a->base, 0, a->used);
}
