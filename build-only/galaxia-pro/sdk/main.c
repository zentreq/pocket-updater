/* SPDX-License-Identifier: MIT */
/* Original experimental application for GalaxiaSDK 0.1.0.
 * SDK runtime is included from the installed upstream checkout. Its own
 * MPL-2.0 license applies to that runtime, not this new application source. */
#define GX_USB_PRODUCT "Galaxia Pro Lab"
#define GX_UPDATE_ID "SDK-Galaxia_901"
#ifdef GP_HOST_TEST
#include "gx_runtime.c"
#else
#include "gx_profile_runtime.inc"
#endif
#include "fx_dual.h"

static gp_dual graph;
/* Typed, disjoint, aligned BSS storage. No allocation in the interrupt. */
static int16_t delay_store[GP_ARENA_BYTES / sizeof(int16_t)] __attribute__((aligned(GP_ALIGN)));
static float reverb_store[GP_ARENA_BYTES / sizeof(float)] __attribute__((aligned(GP_ALIGN)));

enum { C_TIME, C_FEEDBACK, C_DELAY_LEVEL, C_DECAY, C_REVERB_LEVEL, C_COUNT };
static const uint8_t knob_of[C_COUNT] = {
    GX_KNOB_LEFT_TOP, GX_KNOB_LEFT_BOTTOM, GX_KNOB_MIDDLE_BOTTOM,
    GX_KNOB_RIGHT_TOP, GX_KNOB_RIGHT_BOTTOM
};

typedef struct {
    uint16_t knob[C_COUNT];
    uint8_t enabled, route;
} control_snapshot;
static control_snapshot snapshots[2];
static volatile uint32_t generation;
static uint32_t applied_generation;
static uint32_t enabled, step, held[C_COUNT], previous_switches, last_ms;
static int route_override = -1;
static int ready;
/* App callback (configuration + DSP + conversion), not entire SDK IRQ.
 * Single IRQ writer; reader/reset excludes interrupts. */
static volatile uint32_t dsp_max, dsp_calls, dsp_deadline, dsp_case_max[12];
static void profile_reset(void)
{
    uint32_t i, f=irq_save();
    dsp_max=dsp_calls=dsp_deadline=0;
    for(i=0;i<12u;i++) dsp_case_max[i]=0;
    gp_irq_max=gp_irq_deadline=gp_irq_blocks=gp_irq_late=0;
    irq_restore(f);
}
static void profile_report(void)
{
    uint32_t f=irq_save(), im=gp_irq_max, id=gp_irq_deadline,
        ib=gp_irq_blocks, il=gp_irq_late, dm=dsp_max, dc=dsp_calls, dd=dsp_deadline;
    irq_restore(f);
    gx_putd("budget_ticks=",BLOCK_TICKS);
    gx_putd("irq_max_ticks=",im); gx_putd("irq_deadline_hits=",id);
    gx_putd("irq_measured_blocks=",ib); gx_putd("irq_late_since_reset=",il);
    gx_putd("dsp_max_ticks=",dm); gx_putd("dsp_calls=",dc);
    gx_putd("dsp_deadline_hits=",dd);
}
static void memory_report(void)
{
    gx_putd("delay_reserved=",(uint32_t)graph.delay_mem.size);
    gx_putd("reverb_reserved=",(uint32_t)graph.reverb_mem.size);
    gx_putd("delay_peak_bytes=",(uint32_t)graph.delay_mem.peak);
    gx_putd("reverb_peak_bytes=",(uint32_t)graph.reverb_mem.peak);
    gx_putd("graph_bytes=",(uint32_t)sizeof graph);
#ifndef GP_HOST_TEST
    /* Linker-defined bounds, not heap or stack high water. */
    extern char _ustack_lo[], _ustack_top[], _sstack_lo[], _sstack_top[];
    gx_putd("linked_ram_bytes=",(uint32_t)((uintptr_t)_bss_end-0x01C08000u));
    gx_putd("linked_ram_free=",(uint32_t)(0x01C74000u-(uintptr_t)_bss_end));
    gx_putd("ram_text_bytes=",(uint32_t)((uintptr_t)_rt_end-(uintptr_t)_rt_start));
    gx_putd("ustack_reserved=",(uint32_t)((uintptr_t)_ustack_top-(uintptr_t)_ustack_lo));
    gx_putd("sstack_reserved=",(uint32_t)((uintptr_t)_sstack_top-(uintptr_t)_sstack_lo));
#endif
}

/* Single-core SDK: the main loop publishes integer-only snapshots to the
 * interrupt. The ISR preempts the writer, never the other way round. The
 * index is published last; no floats in the running main loop (SDK ISR
 * doesn't save FPU registers). This is not a multicore/thread-safe API. */
static void publish(void)
{
    uint32_t i, total = generation;
    control_snapshot next;
    const control_snapshot *cur = &snapshots[total & 1u];
    unsigned changed = 0;
    for (i=0; i<C_COUNT; ++i) {
        next.knob[i]=(uint16_t)gx_knob_steady(&held[i],gx_in.knob[knob_of[i]]);
        changed |= next.knob[i] != cur->knob[i];
    }
    next.enabled=(uint8_t)enabled;
    next.route=(uint8_t)(route_override >= 0 ? (uint32_t)route_override : step/3u);
    changed |= next.enabled != cur->enabled || next.route != cur->route;
    if (changed) {
        snapshots[(total+1u)&1u]=next;
        RING_PUBLISH();
        generation=total+1u;
    }
}

static void app_init(void)
{
    ready=gp_dual_init(&graph,delay_store,sizeof delay_store,reverb_store,sizeof reverb_store)==0;
    enabled=0; /* safe dry boot */
    previous_switches=gx_in.switches;
    publish();
}

static void app_audio(const int32_t *in,int32_t *out,uint32_t frames)
{
    uint32_t start=fm1_ticks(), now=generation, ticks, key;
    RING_PUBLISH();
    if (!ready) {
        uint32_t i;
        for (i=0;i<frames;++i) {
            int32_t l=in[2*i], r=in[2*i+1];
            out[2*i]=l; out[2*i+1]=gx_mono_input()?l:r;
        }
        return;
    }
    if (now!=applied_generation) {
        const control_snapshot *c=&snapshots[now&1u];
        gp_dual_params p=gp_dual_defaults();
        p.enabled=c->enabled; p.route=(enum gp_route)c->route;
        p.delay_samples=(float)(441u + ((GP_DELAY_RING-1u-441u)*(uint32_t)c->knob[C_TIME])/1023u);
        p.delay_feedback=0.95f*(float)c->knob[C_FEEDBACK]/1023.0f;
        p.delay_level=(float)c->knob[C_DELAY_LEVEL]/1023.0f;
        p.reverb_feedback=0.25f+0.71f*(float)c->knob[C_DECAY]/1023.0f;
        /* Clamp rounding at maximum feedback, since config validates range. */
        if (p.reverb_feedback>0.96f) p.reverb_feedback=0.96f;
        if (p.delay_feedback>0.95f) p.delay_feedback=0.95f;
        p.reverb_level=(float)c->knob[C_REVERB_LEVEL]/1023.0f;
        (void)gp_dual_config(&graph,&p);
        applied_generation=now;
    }
    gp_dual_process_pcm24(&graph,in,out,frames,gx_mono_input());
    ticks=fm1_ticks()-start; /* unsigned wrap-safe for a short block */
    key=(unsigned)graph.params.route*4u+graph.params.enabled;
    if(ticks>dsp_max) dsp_max=ticks;
    if(key<12u && ticks>dsp_case_max[key]) dsp_case_max[key]=ticks;
    if(ticks>=BLOCK_TICKS) dsp_deadline++;
    dsp_calls++;
}

static void app_poll(uint32_t now)
{
    uint32_t s=gx_in.switches, pressed=s&~previous_switches;
    if (now-last_ms<5u) return;
    last_ms=now;
    previous_switches=s;
    if (pressed&GX_SW_LEFT) { enabled^=GP_DELAY_ON; gx_midi_cc(80,enabled&GP_DELAY_ON?127u:0u); }
    if (pressed&GX_SW_RIGHT) { enabled^=GP_REVERB_ON; gx_midi_cc(81,enabled&GP_REVERB_ON?127u:0u); }
    step=gx_selector_position(gx_in.knob[GX_KNOB_SELECTOR],step);
    publish();
    gx_led((enabled&GP_REVERB_ON)!=0,(enabled&GP_DELAY_ON)!=0);
}

static int app_command(const char *s,uint32_t n)
{
    if (!n) return 0;
    if (s[0]=='h') {
        gx_puts("dual: A0 delay>reverb, A1 reverb>delay, A2 parallel; D delay toggle, V reverb toggle, K selector control; P reset timing; M memory and route peaks\r\n");
        return 0;
    }
    if(n==1 && s[0]=='P') { profile_reset(); return 1; }
    if(n==1 && s[0]=='M') {
        uint32_t i, f, cases[12];
        profile_report(); memory_report();
        f=irq_save();
        for(i=0;i<12u;i++) cases[i]=dsp_case_max[i];
        irq_restore(f);
        gx_puts("dsp_case_ticks(route*4+mask)=");
        for(i=0;i<12u;i++) gx_putd("",cases[i]);
        gx_puts("\r\n"); return 1;
    }
    if (n==2 && s[0]=='A' && s[1]>='0' && s[1]<='2') route_override=s[1]-'0';
    else if (n==1 && s[0]=='D') enabled^=GP_DELAY_ON;
    else if (n==1 && s[0]=='V') enabled^=GP_REVERB_ON;
    else if (n==1 && s[0]=='K') route_override=-1;
    else return 0;
    publish();
    gx_led((enabled&GP_REVERB_ON)!=0,(enabled&GP_DELAY_ON)!=0);
    return 1;
}

static void app_status(void)
{
    /* Integer-only status from main context; memory layout is immutable after init. */
    gx_putd("dual_ready=",(uint32_t)ready);
    gx_putd("delay_enabled=",enabled&GP_DELAY_ON?1u:0u);
    gx_putd("reverb_enabled=",enabled&GP_REVERB_ON?1u:0u);
    gx_putd("route=",snapshots[generation&1u].route);
    gx_putd("delay_bytes=",(uint32_t)graph.delay_mem.used);
    gx_putd("reverb_bytes=",(uint32_t)graph.reverb_mem.used);
    profile_report();
}
