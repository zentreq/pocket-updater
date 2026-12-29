/* SPDX-License-Identifier: MIT */
#include <assert.h>
#include <stdio.h>
#define EBB_HOST_TEST 1
#include "main.c"
#define SNAP control[generation&1u]
static void poll(uint32_t now,uint32_t sw){gx_in.switches=sw;app_poll(now);}
int main(void){
    int32_t in[256],out[256];uint32_t i;
    gx_in.knob[GX_KNOB_LEFT_TOP]=1023u;gx_in.knob[GX_KNOB_RIGHT_TOP]=1023u;
    gx_in.knob[GX_KNOB_LEFT_BOTTOM]=1023u;gx_in.knob[GX_KNOB_MIDDLE_BOTTOM]=512u;
    gx_in.switches=GX_SW_RIGHT;app_init();assert(ready&&wet_enabled==0u);
    poll(5u,GX_SW_RIGHT);poll(10u,0);assert(!capture&&!page); /* release boot-held switch */
    for(i=0;i<256u;i++)in[i]=(int32_t)(i*32768u)-4194304;
    in[0]=-8388608;in[1]=8388607;
    app_audio(in,out,128u);assert(engine.valid==64u);
    for(i=0;i<256u;i++)assert(in[i]==out[i]);
    mono=1;app_audio(in,out,128u);for(i=0;i<128u;i++)assert(out[2u*i]==in[2u*i]&&out[2u*i+1u]==in[2u*i]);mono=0;
    poll(20u,GX_SW_RIGHT);assert(!capture);poll(75u,0);app_audio(in,out,128u);assert(capture==1&&held_state);
    poll(80u,GX_SW_LEFT);assert(!wet_enabled);poll(130u,0);assert(wet_enabled);
    for(i=0;i<9u;i++){
        gx_in.knob[GX_KNOB_SELECTOR]=i;poll(135u+5u*i,0);
        assert(SNAP.rate==(i<3?EBB_FORWARD:i<6?EBB_REVERSE:EBB_HALF));
        assert(SNAP.wet_mode==i%3&&SNAP.pitch_mix==768u);
    }
    poll(190u,GX_SW_RIGHT);poll(795u,GX_SW_RIGHT);assert(page&&capture==1&&picked==0);
    poll(800u,0);assert(page&&capture==1&&SNAP.grain_mix==0&&SNAP.wet_mix==1023);
    /* Unpicked physical knobs cannot overwrite the inactive or new bank. */
    gx_in.knob[GX_KNOB_RIGHT_TOP]=500;poll(805u,0);assert(!SNAP.grain_mix&&SNAP.wet_mix==1023);
    gx_in.knob[GX_KNOB_RIGHT_TOP]=0;poll(810u,0);assert(picked&2u);
    gx_in.knob[GX_KNOB_RIGHT_TOP]=900;poll(815u,0);assert(SNAP.grain_mix==900&&SNAP.wet_mix==1023);
    gx_in.knob[GX_KNOB_LEFT_TOP]=350;poll(820u,0);assert(picked&1u);
    gx_in.knob[GX_KNOB_LEFT_TOP]=100;poll(825u,0);assert(SNAP.grain_size==100&&SNAP.length==1023);
    gx_in.knob[GX_KNOB_LEFT_BOTTOM]=0;poll(830u,0);gx_in.knob[GX_KNOB_LEFT_BOTTOM]=600;poll(835u,0);
    gx_in.knob[GX_KNOB_RIGHT_BOTTOM]=900;poll(840u,0);
    gx_in.knob[GX_KNOB_MIDDLE_BOTTOM]=950;poll(845u,0);
    assert(SNAP.drive==600&&SNAP.clock==900&&SNAP.crush==900&&SNAP.decay==950);
    /* Long release without intermediate poll still changes page, not capture. */
    poll(850u,GX_SW_RIGHT);poll(1455u,0);assert(page==2u&&capture==1&&picked==0);
    assert(SNAP.rhythm_slices==8u&&SNAP.rhythm_pattern==EBB_FREE&&SNAP.rhythm_bpm==120u&&SNAP.transport_q10==1024u);
    /* The Rhythm bank changes transport and pattern, not the existing colour or capture length. */
    gx_in.knob[GX_KNOB_RIGHT_TOP]=0u;poll(1460u,0);
    gx_in.knob[GX_KNOB_RIGHT_TOP]=1023u;poll(1465u,0);assert(SNAP.rhythm_pattern==EBB_REACTIVE);
    gx_in.knob[GX_KNOB_RIGHT_BOTTOM]=512u;poll(1470u,0);
    gx_in.knob[GX_KNOB_RIGHT_BOTTOM]=1023u;poll(1475u,0);
    assert(SNAP.transport_q10==2048u&&SNAP.clock==900u&&SNAP.length==1023u);
    gx_in.knob[GX_KNOB_MIDDLE_BOTTOM]=394u;poll(1480u,0);
    gx_in.knob[GX_KNOB_MIDDLE_BOTTOM]=1023u;poll(1485u,0);
    assert(SNAP.rhythm_bpm==240u&&SNAP.decay==950u);
    poll(1490u,GX_SW_RIGHT);poll(2095u,0);assert(!page&&capture==1&&picked==0);
    poll(2100u,0);assert(SNAP.loop_mix==1023&&SNAP.grain_mix==900&&SNAP.cross==0);
    gx_in.knob[GX_KNOB_LEFT_BOTTOM]=1023;poll(2105u,0);gx_in.knob[GX_KNOB_LEFT_BOTTOM]=500;poll(2110u,0);
    assert(SNAP.loop_mix==500&&SNAP.drive==600);
    poll(2115u,GX_SW_LEFT);poll(2720u,GX_SW_LEFT);assert(wet_hold&&wet_enabled&&SNAP.wet_hold);
    poll(2730u,0);assert(wet_hold);
    poll(2740u,GX_SW_LEFT);poll(2800u,0);assert(!wet_enabled&&!wet_hold&&!SNAP.wet_mix);
    assert(app_command("G",1u));assert(SNAP.grain_mix==0);
    assert(app_command("F",1u));assert(SNAP.wet_hold&&wet_enabled);
    assert(app_command("T",1u));assert(page);
    poll(2810u,GX_SW_RIGHT);poll(2860u,0);app_audio(in,out,128u);assert(capture==2&&!held_state);
    assert(app_command("C",1u));app_audio(in,out,128u);assert(!held_state&&!engine.held);
    assert(peak_ticks&&blocks);assert(app_command("P",1u));assert(!blocks&&!peak_ticks);
    assert(app_command("M",1u));puts("PASS 922 adapter: PCM24 dry/mono, all nine positions, short/long presses, boot-held release, three-bank pickup, independent rhythm/transport/colour, independent levels, freeze, console and timing counters");return 0;
}
