/* SPDX-License-Identifier: MIT */
/* Original DSP; no vendor firmware code or tables. */
#include "fx_dual.h"
/* GalaxiaSDK is freestanding and supplies its own word-accelerated libc.
 * Do not include the toolchain's newlib headers on PI32v2. */
#if defined(__PI32V2__)
extern void *memset(void *dst, int value, unsigned bytes);
#else
#include <string.h>
#endif
#include <stdint.h>

/* Original Hamming-windowed halfband lowpass, cutoff Fs/4, 31 taps.
 * Off-centre taps normalized for unity DC, centre exactly 0.5.
 * Only these 16 even-index taps and the centre are nonzero. */
static const float hb_even[16] = {
    -0.0017031500f, 0.0029420873f, -0.0067409879f, 0.0141167069f, -0.0268284027f, 0.0491784553f, -0.0970952828f, 0.3161305738f, 0.3161305738f, -0.0970952828f, 0.0491784553f, -0.0268284027f, 0.0141167069f, -0.0067409879f, 0.0029420873f, -0.0017031500f
};

/* Original full-rate FDN: mutually distinct lengths, ~32..100 ms.
 * Normalized 8x8 Hadamard mixing, separate stereo input/output projections. */
static const unsigned fdn_len[GP_FDN_LINES] = {
    1429u, 1879u, 2287u, 2659u, 3083u, 3527u, 4001u, 4391u
};

static size_t aligned(size_t v) { return (v + GP_ALIGN - 1u) & ~(size_t)(GP_ALIGN - 1u); }

size_t gp_dual_delay_bytes(void)
{
    return aligned(GP_DELAY_RING * sizeof(int16_t)) + GP_DELAY_RING * sizeof(int16_t);
}

size_t gp_dual_reverb_bytes(void)
{
    size_t n = 0;
    unsigned i;
    for (i = 0; i < GP_FDN_LINES; ++i)
        n = aligned(n) + fdn_len[i] * sizeof(float);
    return n;
}

static int range_valid(const void *p, size_t n)
{
    return p && n && n <= UINTPTR_MAX - (uintptr_t)p;
}

static int overlap(const void *a, size_t an, const void *b, size_t bn)
{
    uintptr_t x = (uintptr_t)a, y = (uintptr_t)b;
    return x < y + bn && y < x + an;
}

gp_dual_params gp_dual_defaults(void)
{
    gp_dual_params p;
    p.route = GP_DELAY_REVERB;
    p.enabled = 0;
    p.delay_samples = 6618.0f; /* about 300 ms */
    p.delay_feedback = 0.35f;
    p.delay_level = 0.35f;
    p.ping_pong = 0;
    p.reverb_feedback = 0.78f;
    p.reverb_damping = 0.45f;
    p.reverb_level = 0.30f;
    return p;
}

int gp_dual_init(gp_dual *g, void *delay, size_t dn, void *reverb, size_t rn)
{
    gp_dual s;
    unsigned i;
    if (!range_valid(g, sizeof(*g)) || !range_valid(delay, dn) ||
        !range_valid(reverb, rn) || ((uintptr_t)delay & (GP_ALIGN-1u)) ||
        ((uintptr_t)reverb & (GP_ALIGN-1u)) || dn < gp_dual_delay_bytes() ||
        rn < gp_dual_reverb_bytes() || overlap(delay,dn,reverb,rn) ||
        overlap(g,sizeof(*g),delay,dn) || overlap(g,sizeof(*g),reverb,rn))
        return -1;
    /* Preflight checks guarantee every allocation below succeeds. */
    memset(&s, 0, sizeof s);
    gp_arena_init(&s.delay_mem, delay, dn);
    gp_arena_init(&s.reverb_mem, reverb, rn);
    for (i = 0; i < 2; ++i)
        s.delay.ring[i] = gp_arena_alloc(&s.delay_mem, GP_DELAY_RING * sizeof(int16_t), GP_ALIGN);
    for (i = 0; i < GP_FDN_LINES; ++i) {
        s.reverb.length[i] = fdn_len[i];
        s.reverb.line[i] = gp_arena_alloc(&s.reverb_mem, fdn_len[i] * sizeof(float), GP_ALIGN);
    }
    s.params = gp_dual_defaults();
    s.delay.delay_current = s.params.delay_samples;
    s.ready = 1;
    *g = s;
    return 0;
}

static int bounded(float x, float lo, float hi) { return x >= lo && x <= hi; }

int gp_dual_config(gp_dual *g, const gp_dual_params *p)
{
    if (!g || !g->ready || !p ||
        (p->route != GP_DELAY_REVERB && p->route != GP_REVERB_DELAY && p->route != GP_PARALLEL) ||
        (p->enabled & ~GP_BOTH_ON) || p->ping_pong > 1u ||
        !bounded(p->delay_samples, 1.0f, (float)(GP_DELAY_RING - 1u)) ||
        !bounded(p->delay_feedback, 0.0f, 0.95f) || !bounded(p->delay_level, 0.0f, 1.0f) ||
        !bounded(p->reverb_feedback, 0.0f, 0.96f) || !bounded(p->reverb_level, 0.0f, 1.0f) ||
        !bounded(p->reverb_damping, 0.05f, 1.0f))
        return -1;
    g->params = *p;
    if (!g->started) {
        g->delay.delay_current = p->delay_samples;
        g->delay_gain = (p->enabled & GP_DELAY_ON) ? p->delay_level : 0.0f;
        g->reverb_gain = (p->enabled & GP_REVERB_ON) ? p->reverb_level : 0.0f;
    }
    return 0;
}

gp_dual_memory gp_dual_usage(const gp_dual *g)
{
    gp_dual_memory m = {0, 0, 0, 0, 0};
    if (g && g->ready) {
        m.delay_used = g->delay_mem.used;
        m.delay_reserved = g->delay_mem.size;
        m.reverb_used = g->reverb_mem.used;
        m.reverb_reserved = g->reverb_mem.size;
        m.graph_bytes = sizeof(*g);
    }
    return m;
}

int gp_dual_clear(gp_dual *g, unsigned mask)
{
    if (!g || !g->ready || (mask & ~GP_BOTH_ON))
        return -1;
    if (mask & GP_DELAY_ON) {
        gp_arena_clear(&g->delay_mem);
        memset(g->delay.analysis, 0, sizeof g->delay.analysis);
        memset(g->delay.synthesis, 0, sizeof g->delay.synthesis);
        g->delay.pos = g->delay.phase = g->delay.analysis_pos = g->delay.synthesis_pos = 0;
        g->delay.delay_current = g->params.delay_samples;
    }
    if (mask & GP_REVERB_ON) {
        gp_arena_clear(&g->reverb_mem);
        memset(g->reverb.pos, 0, sizeof g->reverb.pos);
        memset(g->reverb.lowpass, 0, sizeof g->reverb.lowpass);
    }
    return 0;
}

typedef struct { float l, r; } stereo;
static stereo stereo_add(stereo a, stereo b, float gain)
{
    stereo s = {a.l + gain*b.l, a.r + gain*b.r};
    return s;
}

static float finite_input(float f)
{
    /* Exclude NaN/Inf and bound external samples; normalized nominal input. */
    if (!(f <= 8.0f)) return f > 8.0f ? 8.0f : 0.0f;
    return f < -8.0f ? -8.0f : f;
}

static int16_t pcm16(float f)
{
    if (f >= 32767.0f / 32768.0f) return 32767;
    if (f <= -1.0f) return -32768;
    f *= 32768.0f;
    return (int16_t)(f >= 0.0f ? f + 0.5f : f - 0.5f);
}

/* Full rate analysis uses symmetric even taps only on the decimation phase.
 * p is the index of the most recently written sample. */
static float halfband(const float *h, unsigned p)
{
    unsigned i, a = p, b = p + 1u;
    float s = 0.0f;
    if (b == GP_HB_TAPS) b = 0;
    for (i = 0; i < 8; ++i) {
        s += hb_even[i] * (h[a] + h[b]);
        a = a < 2u ? a + GP_HB_TAPS - 2u : a - 2u;
        b += 2u;
        if (b >= GP_HB_TAPS) b -= GP_HB_TAPS;
    }
    a = p >= 15u ? p - 15u : p + GP_HB_TAPS - 15u;
    return s + 0.5f*h[a];
}

static float fractional(const int16_t *ring, unsigned write, float offset)
{
    unsigned n = (unsigned)offset;
    float frac = offset - (float)n;
    unsigned a = write >= n ? write - n : write + GP_DELAY_RING - n;
    unsigned b = a ? a - 1u : GP_DELAY_RING-1u;
    float x = (float)ring[a], y = (float)ring[b];
    return (x + frac*(y-x)) * (1.0f/32768.0f);
}

static stereo delay_tick(gp_dual *g, stereo in, unsigned enabled)
{
    gp_dual_delay *d = &g->delay;
    const gp_dual_params *p = &g->params;
    stereo echo = {0.0f, 0.0f}, out;
    unsigned ap = d->analysis_pos, sp = d->synthesis_pos;
    d->analysis[0][ap] = enabled ? in.l : 0.0f;
    d->analysis[1][ap] = enabled ? in.r : 0.0f;
    if (!d->phase) {
        float l = halfband(d->analysis[0], ap), r = halfband(d->analysis[1], ap);
        d->delay_current += (p->delay_samples - d->delay_current)*0.004f;
        echo.l = fractional(d->ring[0], d->pos, d->delay_current);
        echo.r = fractional(d->ring[1], d->pos, d->delay_current);
        d->ring[0][d->pos] = pcm16(l + p->delay_feedback*(p->ping_pong ? echo.r : echo.l));
        d->ring[1][d->pos] = pcm16(r + p->delay_feedback*(p->ping_pong ? echo.l : echo.r));
        if (++d->pos == GP_DELAY_RING) d->pos = 0;
    }
    /* Zero-stuff then interpolate with gain two. Only one polyphase
     * branch contributes on any sample (the centre tap on odd phases). */
    d->synthesis[0][sp] = echo.l;
    d->synthesis[1][sp] = echo.r;
    if (!d->phase) {
        out.l = 2.0f*halfband(d->synthesis[0], sp);
        out.r = 2.0f*halfband(d->synthesis[1], sp);
    } else {
        unsigned a = sp >= 15u ? sp - 15u : sp + GP_HB_TAPS - 15u;
        out.l = d->synthesis[0][a];
        out.r = d->synthesis[1][a];
    }
    d->phase ^= 1u;
    d->analysis_pos = ap+1u == GP_HB_TAPS ? 0u : ap+1u;
    d->synthesis_pos = sp+1u == GP_HB_TAPS ? 0u : sp+1u;
    return out;
}

static stereo reverb_tick(gp_dual *g, stereo in, unsigned enabled)
{
    gp_dual_reverb *r = &g->reverb;
    const gp_dual_params *p = &g->params;
    float v[GP_FDN_LINES], m[GP_FDN_LINES];
    unsigned i, step, j;
    stereo out = {0.0f, 0.0f};
    const float norm = 0.3535533905932738f;
    for (i = 0; i < GP_FDN_LINES; ++i) {
        const float y = r->line[i][r->pos[i]];
        r->lowpass[i] += p->reverb_damping*(y - r->lowpass[i]);
        /* Prevent float subnormals on decayed tails. */
        if (r->lowpass[i] < 1e-20f && r->lowpass[i] > -1e-20f) r->lowpass[i] = 0.0f;
        v[i] = r->lowpass[i];
        m[i] = v[i];
        out.l += (i & 4u) ? -y : y;
        out.r += ((i ^ (i >> 1u) ^ (i >> 2u)) & 1u) ? -y : y;
    }
    for (step = 1; step < GP_FDN_LINES; step <<= 1)
        for (i = 0; i < GP_FDN_LINES; i += step*2u)
            for (j = i; j < i+step; ++j) {
                float a = m[j], b = m[j+step];
                m[j] = a+b; m[j+step] = a-b;
            }
    for (i = 0; i < GP_FDN_LINES; ++i) {
        float feed = 0.0f;
        if (enabled)
            feed = 0.25f*((i & 1u ? -in.l : in.l) + (i & 2u ? -in.r : in.r));
        r->line[i][r->pos[i]] = feed + p->reverb_feedback*norm*m[i];
        if (++r->pos[i] == r->length[i]) r->pos[i] = 0;
    }
    out.l *= norm;
    out.r *= norm;
    return out;
}

static float approach(float now, float target)
{
    float d = target-now;
    if (d < 1e-6f && d > -1e-6f) return target;
    return now + d*(1.0f/64.0f);
}

static stereo graph_tick(gp_dual *g, stereo x)
{
    const gp_dual_params *p = &g->params;
    const unsigned de = p->enabled & GP_DELAY_ON, re = p->enabled & GP_REVERB_ON;
    stereo d, r, mixed;
    g->delay_gain = approach(g->delay_gain, de ? p->delay_level : 0.0f);
    g->reverb_gain = approach(g->reverb_gain, re ? p->reverb_level : 0.0f);
    switch (p->route) {
    case GP_REVERB_DELAY:
        r = reverb_tick(g, x, re);
        mixed = stereo_add(x, r, g->reverb_gain);
        d = delay_tick(g, mixed, de);
        return stereo_add(mixed, d, g->delay_gain);
    case GP_PARALLEL:
        d = delay_tick(g, x, de);
        r = reverb_tick(g, x, re);
        return stereo_add(stereo_add(x, d, g->delay_gain), r, g->reverb_gain);
    case GP_DELAY_REVERB:
    default:
        d = delay_tick(g, x, de);
        mixed = stereo_add(x, d, g->delay_gain);
        r = reverb_tick(g, mixed, re);
        return stereo_add(mixed, r, g->reverb_gain);
    }
}

void gp_dual_process(gp_dual *g, const float *in, float *out, size_t frames)
{
    if (!g || !g->ready || !in || !out || frames > SIZE_MAX/2u) return;
    if (frames) g->started = 1;
    while (frames--) {
        stereo x = {finite_input(in[0]), finite_input(in[1])};
        stereo y = graph_tick(g, x);
        out[0] = y.l; out[1] = y.r;
        in += 2; out += 2;
    }
}

static int32_t pcm24(float f)
{
    if (!(f <= 8388607.0f/8388608.0f)) return f > 0.0f ? 8388607 : 0;
    if (f <= -1.0f) return -8388608;
    return (int32_t)(f * 8388608.0f); /* exact PCM24 dry round trip */
}

void gp_dual_process_pcm24(gp_dual *g, const int32_t *in, int32_t *out,
                            size_t frames, int mono)
{
    if (!g || !g->ready || !in || !out || frames > SIZE_MAX/2u) return;
    if (frames) g->started = 1;
    while (frames--) {
        stereo x = {finite_input(in[0]*(1.0f/8388608.0f)),
                    finite_input(in[mono ? 0 : 1]*(1.0f/8388608.0f))};
        stereo y = graph_tick(g, x);
        out[0] = pcm24(y.l); out[1] = pcm24(y.r);
        in += 2; out += 2;
    }
}
