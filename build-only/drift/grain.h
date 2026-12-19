/* SPDX-License-Identifier: MIT */
#ifndef OCCEAN_GRAIN_H
#define OCCEAN_GRAIN_H
#include <stdint.h>
#ifndef GR_N
#define GR_N 131072u
#endif
#ifndef GR_CHANNELS
#define GR_CHANNELS 1u
#endif
#if GR_CHANNELS != 1u && GR_CHANNELS != 2u
#error Unsupported capture channels
#endif
/* Power-of-two ring frames. Bound to 2^21 frames to keep position products in uint32. */
#if GR_N < 32768u || GR_N > 2097152u || (GR_N & (GR_N-1u))
#error Unsupported granular ring size
#endif
#define GR_MASK (GR_N-1u)
#define GR_VOICES 8u
#define GR_RATE 44118u
#ifndef GR_CAPTURE_DIV
#define GR_CAPTURE_DIV 1u
#endif
#if GR_CAPTURE_DIV != 1u && GR_CAPTURE_DIV != 2u
#error Unsupported capture divider
#endif

typedef struct { uint32_t position, size, pitch, density, mix, mode, bypass, freeze, clear; } GrControl;
typedef struct { uint32_t at, age, len; float frac, rate, pan, inv_len; } GrVoice;
typedef struct {
    int16_t ring[GR_N*GR_CHANNELS];
    GrVoice voice[GR_VOICES];
    uint32_t write, valid, wait, rng, seen_clear, serial;
    float wet;
#if GR_CAPTURE_DIV == 2u
    float decim[GR_CHANNELS*15u];
    uint32_t decim_pos, decim_phase;
#endif
} GrEngine;

void gr_init(GrEngine *g);
void gr_process(GrEngine *g,const GrControl *c,const int32_t *in,int32_t *out,uint32_t frames,uint32_t mono);
#endif
