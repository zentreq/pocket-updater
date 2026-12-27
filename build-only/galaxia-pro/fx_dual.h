/* SPDX-License-Identifier: MIT */
#ifndef GP_FX_DUAL_H
#define GP_FX_DUAL_H
#include <stdint.h>
#include <stddef.h>
#include "gp_arena.h"

#define GP_RATE 44118u
#define GP_DELAY_RATE (GP_RATE / 2u)
#define GP_ARENA_BYTES (128u * 1024u)
#define GP_ALIGN 16u
#define GP_DELAY_RING 26472u /* two PCM16 rings; 1.2 s plus read guard */
#define GP_FDN_LINES 8u
#define GP_HB_TAPS 31u

enum gp_route { GP_DELAY_REVERB, GP_REVERB_DELAY, GP_PARALLEL };
enum { GP_DELAY_ON = 1u, GP_REVERB_ON = 2u, GP_BOTH_ON = 3u };

typedef struct {
    enum gp_route route;
    unsigned enabled;
    float delay_samples; /* at 22059 Hz, 1..26471 (filter latency extra) */
    float delay_feedback; /* 0..0.95 */
    float delay_level; /* wet return 0..1 */
    unsigned ping_pong; /* 0 or 1 */
    float reverb_feedback; /* 0..0.96; not calibrated RT60 */
    float reverb_damping; /* lowpass smoothing coefficient 0.05..1 */
    float reverb_level; /* wet return 0..1 */
} gp_dual_params;

typedef struct {
    int16_t *ring[2];
    unsigned pos, phase, analysis_pos, synthesis_pos;
    float analysis[2][GP_HB_TAPS], synthesis[2][GP_HB_TAPS];
    float delay_current;
} gp_dual_delay;

typedef struct {
    float *line[GP_FDN_LINES];
    unsigned length[GP_FDN_LINES], pos[GP_FDN_LINES];
    float lowpass[GP_FDN_LINES];
} gp_dual_reverb;

typedef struct {
    gp_arena delay_mem, reverb_mem;
    gp_dual_delay delay;
    gp_dual_reverb reverb;
    gp_dual_params params;
    float delay_gain, reverb_gain;
    unsigned started, ready;
} gp_dual;

typedef struct {
    size_t delay_used, delay_reserved, reverb_used, reverb_reserved, graph_bytes;
} gp_dual_memory;

/* Caller supplies disjoint, 16-byte-aligned buffers (delay: PCM16 storage,
 * reverb: float storage, or malloc-backed bytes). Never copy an initialized
 * object or overlap it with its arenas. Failure leaves graph and backing
 * storage unchanged. No malloc, and no allocations in process(). */
size_t gp_dual_delay_bytes(void);
size_t gp_dual_reverb_bytes(void);
int gp_dual_init(gp_dual *g, void *delay, size_t delay_bytes,
                 void *reverb, size_t reverb_bytes);
gp_dual_params gp_dual_defaults(void);
/* Call on the audio owner thread, or while audio is stopped. Invalid parameters
 * leave state unchanged. Enabled effects with zero wet level still receive input. */
int gp_dual_config(gp_dual *g, const gp_dual_params *p);
gp_dual_memory gp_dual_usage(const gp_dual *g);
/* Selective clear; audio MUST be stopped. Retains allocation layout and params. */
int gp_dual_clear(gp_dual *g, unsigned mask);
/* Interleaved float audio, normalized +/-1 nominal; exact in==out supported.
 * Out can exceed unity (additive wet sends); board adapter saturates PCM24.
 * No processing for frames==0. Arbitrary frame counts, including odd blocks. */
void gp_dual_process(gp_dual *g, const float *in, float *out, size_t frames);
/* Native board samples, signed 24-bit values in int32; in==out supported.
 * mono duplicates the left input. Clips only at final conversion. */
void gp_dual_process_pcm24(gp_dual *g, const int32_t *in, int32_t *out,
                            size_t frames, int mono);
#endif
