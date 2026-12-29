/* SPDX-License-Identifier: MIT */
/* EBB native bench adapter. Experimental; not a qualified installer. */
#define GX_USB_PRODUCT "Galaxia EBB Lab 922"
#define GX_UPDATE_ID "SDK-Galaxia_922"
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
static uint32_t wet_enabled, capture, clear, previous_switches, selector, last_ms;
static uint32_t page, wet_hold, picked, press_ms[2], long_done, armed;
/* Rhythm: 8 slices, Free, sensitivity 50%, 120 BPM, unity. */
static uint32_t knobs[5], bank[3][5]={{0},{350u,0u,0u,512u,0u},{512u,0u,512u,394u,512u}};
#define PICKUP 24u
#define LONG_MS 600u
static int ready;
static const uint8_t knob_index[5]={GX_KNOB_LEFT_TOP,GX_KNOB_RIGHT_TOP,GX_KNOB_LEFT_BOTTOM,GX_KNOB_MIDDLE_BOTTOM,GX_KNOB_RIGHT_BOTTOM};

/* Each bank keeps its values while inactive. After changing pages a knob
 * must reach/cross its stored value (or be within 24 ADC codes). No jumps
 * across pages. Selector is always live, as are both short footswitch taps. */
static void read_knobs(void){
    for(uint32_t i=0;i<5u;i++){
        uint32_t before=knobs[i], bit=1u<<i;
        (void)gx_knob_steady(&knobs[i],gx_in.knob[knob_index[i]]);
        if(knobs[i]>1023u)knobs[i]=1023u;
        uint32_t v=knobs[i],target=bank[page][i];
        uint32_t dist=v>target?v-target:target-v;
        if((picked&bit)||dist<=PICKUP||
           (before<=target&&v>=target)||(before>=target&&v<=target)){
            picked|=bit;bank[page][i]=v;
        }
    }
}
/* Single core: main publishes integer-only snapshots; the ISR may preempt
 * main, but main cannot preempt the ISR. No float work in app_poll. */
static void advance_page(void){page=page==2u?0u:page+1u;picked=0u;}
static uint32_t transport(uint32_t raw){
    /* 0..50..100% -> 0.25..1..2x; middle pickup lands at exact unity. */
    if(raw<=512u)return 256u+raw*768u/512u;
    return 1024u+(raw-512u)*1024u/511u;
}
static void publish(void){
    EbbControl c={0};
    uint32_t n=generation;
    c.length=bank[0][0]; c.wet_mix=wet_enabled?bank[0][1]:0u;
    c.loop_mix=bank[0][2]; c.time=bank[0][3]; c.cross=bank[0][4];
    c.decay=bank[1][3];c.wet_hold=wet_hold;
    c.wet_mode=selector%3u;
    c.rate=selector/3u==0u?EBB_FORWARD:selector/3u==1u?EBB_REVERSE:EBB_HALF;
    c.capture=capture; c.clear=clear;
    c.grain_mix=bank[1][1];c.grain_size=bank[1][0];c.grain_density=512u;
    c.grain_position=512u;c.grain_scatter=768u;c.grain_spread=512u;
    c.drive=bank[1][2];c.clock=bank[1][4];c.crush=bank[1][4];
    c.rhythm_slices=2u<<(bank[2][0]/256u);
    c.rhythm_pattern=bank[2][1]*6u/1024u;
    c.rhythm_react=bank[2][2];c.rhythm_bpm=45u+(195u*bank[2][3]+511u)/1023u;
    c.transport_q10=transport(bank[2][4]);
    c.pitch_mix=768u; /* Wash column: harmonic haze, unlike 920's plain wash. */
    control[(n+1u)&1u]=c;
    RING_PUBLISH(); generation=n+1u;
}
static void app_init(void){
    ready=ebb_init(&engine)==0; previous_switches=gx_in.switches;
    armed=0u;page=0u;picked=31u;wet_hold=0u;long_done=0u;
    selector=gx_selector_position(gx_in.knob[GX_KNOB_SELECTOR],0u);
    if(selector>8u)selector=8u;
    wet_enabled=0u;read_knobs();publish();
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
    uint32_t sw=gx_in.switches,pressed=sw&~previous_switches,released=previous_switches&~sw;
    if(now-last_ms<5u)return;
    last_ms=now;previous_switches=sw;
    /* Scan knobs in the current page before any page change. */
    read_knobs();
    for(uint32_t i=0;i<2u;i++){
        uint32_t mask=i?GX_SW_RIGHT:GX_SW_LEFT,bit=1u<<i;
        if(pressed&mask){armed|=bit;long_done&=~bit;press_ms[i]=now;}
        if((armed&bit)&&!(long_done&bit)&&(sw&mask)&&now-press_ms[i]>=LONG_MS){
            long_done|=bit;
            if(i){advance_page();}else{wet_enabled=1u;wet_hold^=1u;}
        }
        if((released&mask)&&(armed&bit)){
            /* A poll may skip the exact threshold; classify on release too. */
            if(!(long_done&bit)){
                if(now-press_ms[i]>=LONG_MS){
                    if(i){advance_page();}else{wet_enabled=1u;wet_hold^=1u;}
                }else if(i)capture++;
                else {wet_enabled^=1u;if(!wet_enabled)wet_hold=0u;}
            }
            armed&=~bit;long_done&=~bit;
        }
    }
    selector=gx_selector_position(gx_in.knob[GX_KNOB_SELECTOR],selector);
    if(selector>8u)selector=8u;
    publish();
    /* Red: Play steady; Texture one pulse/dip; Rhythm two per 750 ms.
     * The base red state still indicates capture. Green pulses on freeze. */
    uint32_t phase=now%750u;
    uint32_t page_blink=page==1u?(now%500u<125u):
        page==2u?(phase<80u||(phase>=160u&&phase<240u)):0u;
    gx_led((held_state!=0u)^page_blink,
           (wet_enabled!=0u)&&(!wet_hold||now%500u>=125u));
}
static void app_status(void){
    uint32_t f=irq_save(),n=blocks,peak=peak_ticks,late=deadline_hits;
    uint32_t step=engine.rhythm_step,slice=engine.slice,hits=engine.reaction_hits;
    uint32_t open=engine.rhythm_open;
    irq_restore(f);
    gx_putd("ebb_ready=",(uint32_t)ready);gx_putd("ebb_bytes=",(uint32_t)sizeof engine);
    gx_putd("held=",held_state);gx_putd("wet=",wet_enabled);gx_putd("selector=",selector);
    gx_putd("control_page=",page);gx_putd("texture_page=",page==1u);gx_putd("pickup_mask=",picked);
    gx_putd("rhythm_pattern=",bank[2][1]*6u/1024u);
    gx_putd("rhythm_slices=",2u<<(bank[2][0]/256u));
    gx_putd("rhythm_bpm=",45u+(195u*bank[2][3]+511u)/1023u);
    gx_putd("transport_q10=",transport(bank[2][4]));
    gx_putd("rhythm_step=",step);gx_putd("rhythm_slice=",slice);
    gx_putd("rhythm_gate=",open);gx_putd("reaction_hits=",hits);
    gx_putd("grain=",bank[1][1]);gx_putd("freeze=",wet_hold);
    gx_putd("callback_budget_ticks=",BLOCK_TICKS);
    gx_putd("callback_blocks=",n);gx_putd("callback_peak_ticks=",peak);gx_putd("callback_deadline_hits=",late);
}
static int app_command(const char *s,uint32_t n){
    if(n==1u&&s[0]=='h'){gx_puts("EBB: C clear, G grain toggle, F freeze toggle, T cycle control page, M report, P reset callback counters\r\n");return 0;}
    if(n!=1u)return 0;
    switch(s[0]){
        case 'C':clear++;break;
        case 'G':bank[1][1]=bank[1][1]?0u:1023u;if(page==1u)picked&=~2u;break;
        case 'F':wet_enabled=1u;wet_hold^=1u;break;
        case 'T':advance_page();break;
        case 'M':app_status();return 1;
        case 'P':{uint32_t f=irq_save();peak_ticks=blocks=deadline_hits=0u;irq_restore(f);return 1;}
        default:return 0;
    }
    publish();return 1;
}
