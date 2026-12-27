/* SPDX-License-Identifier: MIT */
#ifndef OCCEAN_H
#define OCCEAN_H
#include <stdint.h>
#include <stddef.h>
#define OC_BLOCK 128u
#define OC_HEAT 0u
#define OC_ETHER 1u
#define OC_TAPE 2u
#define OC_PRISM 3u
#define OC_UTILITY 4u
#define OC_PROFILE_COUNT 5u
#define OC_ETHER_WORDS 24576u
#define OC_TAPE_WORDS 65536u
#define OC_PRISM_WORDS 8192u
/* a,b,c,d,mix: 0..1023, mode: 0..8; bypass/hold are Boolean. */
typedef struct { uint32_t a,b,c,d,mix,mode,bypass,hold; } OcControl;
typedef struct {
    float *mem;
    uint32_t words, rate, profile, cursor, pos[4], len[4];
    float p[5], wet, phase, env, z[2], prev[2], dc[2], dc_in[2], damp[4], tap;
} OcState;
uint32_t oc_words(uint32_t profile);
/* Rate 32000..48000; memory exclusively owned by this state. Startup/reset only. */
int oc_init(OcState *s, uint32_t profile, uint32_t rate, float *memory, uint32_t words);
/* Interleaved float stereo; up to 128 frames, in-place allowed. Controls are latched by caller. */
int oc_process(OcState *s, const OcControl *c, const float *in, float *out, uint32_t frames);
#endif
