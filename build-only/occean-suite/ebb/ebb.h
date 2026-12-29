/* SPDX-License-Identifier: MIT */
#ifndef OC_EBB_H
#define OC_EBB_H
#include "occean.h"
#define EBB_RATE 44118u
#define EBB_CAPTURE 49152u
#define EBB_DELAY 16384u
#define EBB_GRAIN_VOICES 6u
enum { EBB_REVERSE, EBB_REVERSE_HALF, EBB_HALF, EBB_FORWARD, EBB_DOUBLE };
enum { EBB_ECHO, EBB_SPACE, EBB_WASH };
enum { EBB_FREE, EBB_GRID, EBB_SYNC, EBB_STUTTER, EBB_SCATTER, EBB_REACTIVE };
#define EBB_STEP_TICKS (EBB_RATE*15u) /* BPM increments -> sixteenth notes */
typedef struct {
    uint32_t length, loop_mix, wet_mix, time, decay, cross;
    uint32_t rate, wet_mode, overdub, wet_hold, capture, clear;
    uint32_t grain_mix, grain_size, grain_density, grain_position, grain_scatter, grain_spread;
    uint32_t clock, crush, drive, pitch_mix;
    /* Independent transport multiplier (Q10; 0 means unity for old callers),
       rhythmic tempo in BPM, equal slice count, pattern and input sensitivity. */
    uint32_t transport_q10, rhythm_bpm, rhythm_slices, rhythm_pattern, rhythm_react;
} EbbControl; /* knobs 0..1023, switches Boolean, capture/clear event counters */
/* Small state only. The voices read the held window in ring; no extra audio buffer. */
typedef struct {
    float at, rate, inv_len, pan;
    uint32_t age, len, begin, span;
} EbbGrain;
typedef struct {
    float phase, low[2], filter[2], held[2], prev[2];
} EbbColour;
typedef struct {
    int16_t ring[EBB_CAPTURE][2], delay[EBB_DELAY][2];
    float space_memory[OC_ETHER_WORDS];
    OcState space;
    uint32_t write, valid, start, length, held, seen_capture, seen_clear, dw, dv;
    float at, filter[2][15], last_wet[2], last_loop[2], delay_lp[2], delay_time;
    uint32_t fp, half;
    float lm, wm, route, active, wet_select, wash_select, dub_gain;
    EbbGrain voices[EBB_GRAIN_VOICES];
    uint32_t grain_rng, grain_wait;
    float gm, clock, crush, drive, pitch_mix, freeze;
    uint32_t pitch_phase, hold_seen, hold_delay;
    EbbColour colour[2]; /* loop and wet returns, independent filter history */
    /* No new PCM storage: all slice and grain readers use the same ring. */
    uint32_t rhythm_mode, rhythm_count, rhythm_step, rhythm_phase;
    uint32_t slice, slice_begin, slice_span, slice_fade, rhythm_open;
    uint32_t reaction_phase, reaction_cooldown, reaction_armed, reaction_hits;
    float slice_at, rhythm_gate, onset_fast, onset_slow, slice_previous[2];
} Ebb;
typedef char ebb_state_fits[(sizeof(Ebb)<=365000u)?1:-1];
/* Stationary caller-owned state, startup/reset only; no copying after init. */
int ebb_init(Ebb *s);
/* Normalised stereo float; 1..128 frames; exact in-place or disjoint. */
int ebb_process(Ebb *s,const EbbControl *c,const float *in,float *out,uint32_t frames);
#endif
