/* SPDX-License-Identifier: MIT */
/* EBB native bench adapter. Experimental; not a qualified installer. */
#define GX_USB_PRODUCT "Occean Ebb Lab"
#define GX_UPDATE_ID "SDK-OcceanEBB_Lab"
#ifdef EBB_HOST_TEST
#include "gx_test_stub.inc"
#else
#include "gx_runtime.c"
#endif
#include "ebb.h"

static Ebb engine;
static float audio_in[2u*OC_BLOCK], audio_out[2u*OC_BLOCK];
static EbbControl control[2];
static volatile uint32_t generation, held_state, peak_ticks, blocks, deadline_hits;
static uint32_t wet_enabled, capture, clear, grain, previous_switches, selector, last_ms;
static uint32_t knobs[5];
static int ready;
static const uint8_t knob_index[5]={GX_KNOB_LEFT_TOP,GX_KNOB_RIGHT_TOP,GX_KNOB_LEFT_BOTTOM,GX_KNOB_MIDDLE_BOTTOM,GX_KNOB_RIGHT_BOTTOM};

/* Single core: main publishes integer-only snapshots; the ISR may preempt
 * main, but main cannot preempt the ISR. No float work in app_poll. */
static void publish(void){
    EbbControl c={0};
    uint32_t i,n=generation;
    for(i=0;i<5u;i++) (void)gx_knob_steady(&knobs[i],gx_in.knob[knob_index[i]]);
    c.length=knobs[0]; c.wet_mix=wet_enabled?knobs[1]:0u;
    c.loop_mix=knobs[2]; c.time=knobs[3]; c.cross=knobs[4]; c.decay=512u;
    c.wet_mode=selector%3u;
    c.rate=selector/3u==0u?EBB_FORWARD:selector/3u==1u?EBB_REVERSE:EBB_HALF;
    c.capture=capture; c.clear=clear;
    c.grain_mix=grain?1023u:0u; c.grain_size=512u; c.grain_density=512u;
    c.grain_position=256u; c.grain_scatter=256u; c.grain_spread=512u;
    control[(n+1u)&1u]=c;
    RING_PUBLISH(); generation=n+1u;
}
static void app_init(void){
    ready=ebb_init(&engine)==0; previous_switches=gx_in.switches;
    selector=gx_selector_position(gx_in.knob[GX_KNOB_SELECTOR],0u);
    wet_enabled=0u; publish();
}
static int32_t pcm24(float x){
    if(x>=8388607.f/8388608.f)return 8388607;
    if(x<=-1.f)return -8388608;
    if(!(x==x))return 0;
    return (int32_t)(x*8388608.f);
}
static void app_audio(const int32_t *in,int32_t *out,uint32_t frames){
    uint32_t i, n=generation, start=fm1_ticks(), ticks, mono=(uint32_t)gx_mono_input();
    RING_PUBLISH();
    if(ready&&frames&&frames<=OC_BLOCK){
        for(i=0;i<frames;i++){
            audio_in[2u*i]=(float)in[2u*i]*(1.f/8388608.f);
            audio_in[2u*i+1u]=(float)in[2u*i+(mono?0u:1u)]*(1.f/8388608.f);
        }
        if(ebb_process(&engine,&control[n&1u],audio_in,audio_out,frames)==0){
            for(i=0;i<2u*frames;i++)out[i]=pcm24(audio_out[i]);
            held_state=engine.held;
            goto profile;
        }
    }
    for(i=0;i<frames;i++){
        int32_t l=in[2u*i],r=in[2u*i+1u];out[2u*i]=l;out[2u*i+1u]=mono?l:r;
    }
profile:
    ticks=fm1_ticks()-start;if(ticks>peak_ticks)peak_ticks=ticks;
    if(ticks>=BLOCK_TICKS)deadline_hits++;
    blocks++;
}
static void app_poll(uint32_t now){
    uint32_t sw=gx_in.switches,pressed=sw&~previous_switches;
    if(now-last_ms<5u)return;
    last_ms=now;previous_switches=sw;
    if(pressed&GX_SW_LEFT)wet_enabled^=1u;
    if(pressed&GX_SW_RIGHT)capture++;
    selector=gx_selector_position(gx_in.knob[GX_KNOB_SELECTOR],selector);
    if(selector>8u)selector=8u;
    publish();gx_led(held_state!=0u,wet_enabled!=0u);
}
static void app_status(void){
    uint32_t f=irq_save(),n=blocks,peak=peak_ticks,late=deadline_hits;
    irq_restore(f);
    gx_putd("ebb_ready=",(uint32_t)ready);gx_putd("ebb_bytes=",(uint32_t)sizeof engine);
    gx_putd("held=",held_state);gx_putd("wet=",wet_enabled);gx_putd("selector=",selector);
    gx_putd("grain=",grain);gx_putd("callback_budget_ticks=",BLOCK_TICKS);
    gx_putd("callback_blocks=",n);gx_putd("callback_peak_ticks=",peak);gx_putd("callback_deadline_hits=",late);
}
static int app_command(const char *s,uint32_t n){
    if(n==1u&&s[0]=='h'){gx_puts("EBB: C clear, G grain toggle, M report, P reset callback counters\r\n");return 0;}
    if(n!=1u)return 0;
    switch(s[0]){
        case 'C':clear++;break;
        case 'G':grain^=1u;break;
        case 'M':app_status();return 1;
        case 'P':{uint32_t f=irq_save();peak_ticks=blocks=deadline_hits=0u;irq_restore(f);return 1;}
        default:return 0;
    }
    publish();return 1;
}
