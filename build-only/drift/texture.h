/* SPDX-License-Identifier: MIT */
#ifndef OCCEAN_TEXTURE_H
#define OCCEAN_TEXTURE_H
#include "grain.h"
#if GR_CHANNELS != 2u || GR_CAPTURE_DIV != 2u || GR_N != 32768u || !defined(GR_LIMIT_TRAJECTORY)
#error Texture requires the bounded 32k-frame half-rate stereo capture profile
#endif
#define TX_DELAY_N 32768u
#define TX_BLOCK 128u
#define TX_DELAY_MASK (TX_DELAY_N-1u)
typedef struct {
    GrControl grain;
    uint32_t time, feedback, tone, spread, mix, mode;
    uint32_t tap_ms, bypass, delay_clear;
} TxControl;
typedef struct {
    GrEngine grain;
    int16_t delay[TX_DELAY_N*2u];
    int32_t scratch[TX_BLOCK*2u];
    uint32_t write,valid,seen_clear,fade;
    float current[2],next[2],lp[2],mix,feedback,tone,cross,wet;
} TxEngine;
/* Caller provides zero-initialized memory; no allocation or I/O in audio. */
void tx_init(TxEngine *s);
/* Signed PCM24, interleaved stereo, 1..128 frames; in-place supported.
 * Returns -1 on invalid pointers/block length without touching output. */
int tx_process(TxEngine *s,const TxControl *c,const int32_t *in,int32_t *out,uint32_t frames,uint32_t mono);
/* Target delay lengths in samples, used by DSP and offline timing tests. */
void tx_lengths(const TxControl *c,float *left,float *right);
#endif
