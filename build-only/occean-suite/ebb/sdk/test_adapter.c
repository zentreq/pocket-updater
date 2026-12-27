/* SPDX-License-Identifier: MIT */
#include <assert.h>
#include <stdio.h>
#define EBB_HOST_TEST 1
#include "main.c"
int main(void){
    int32_t in[256],out[256];uint32_t i;
    gx_in.knob[GX_KNOB_LEFT_TOP]=1023u;gx_in.knob[GX_KNOB_RIGHT_TOP]=1023u;
    gx_in.knob[GX_KNOB_LEFT_BOTTOM]=1023u;gx_in.knob[GX_KNOB_MIDDLE_BOTTOM]=512u;
    app_init();assert(ready&&wet_enabled==0u);
    for(i=0;i<256u;i++)in[i]=(int32_t)(i*32768u)-4194304;
    in[0]=-8388608;in[1]=8388607;
    app_audio(in,out,128u);assert(engine.valid==64u);
    for(i=0;i<256u;i++)assert(in[i]==out[i]);
    mono=1;app_audio(in,out,128u);for(i=0;i<128u;i++)assert(out[2u*i]==in[2u*i]&&out[2u*i+1u]==in[2u*i]);mono=0;
    gx_in.switches=GX_SW_RIGHT;app_poll(5u);app_audio(in,out,128u);assert(held_state&&engine.held);
    gx_in.switches=0;app_poll(10u);gx_in.switches=GX_SW_LEFT;app_poll(15u);assert(wet_enabled);
    assert(app_command("G",1u));app_audio(in,out,128u);assert(grain&&control[generation&1u].grain_mix==1023u);
    gx_in.knob[GX_KNOB_SELECTOR]=8u;app_poll(20u);assert(control[generation&1u].wet_mode==EBB_WASH&&control[generation&1u].rate==EBB_HALF);
    assert(app_command("C",1u));app_audio(in,out,128u);assert(!held_state&&!engine.held);
    assert(peak_ticks&&blocks);assert(app_command("P",1u));assert(!blocks&&!peak_ticks);
    assert(app_command("M",1u));puts("PASS EBB adapter: PCM24 dry/mono, capture/clear, wet/grain, selector, callback counters");return 0;
}
