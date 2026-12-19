/* SPDX-License-Identifier: MIT */
#include <assert.h>
#include <stdio.h>
#include "main.c"
static int32_t in[256],out[256];
static void sw(uint32_t state,uint32_t now){gx_in.switches=(uint8_t)state;app_poll(now);}
int main(void){
    gx_in.knob[GX_KNOB_LEFT_TOP]=100;
    gx_in.knob[GX_KNOB_LEFT_BOTTOM]=200;
    app_init();app_poll(5);assert(bypass&&page==0&&values[0][0]==100);
    in[0]=-8388608;in[1]=8388607;app_audio(in,out,128);assert(out[0]==in[0]&&out[1]==in[1]);
    sw(GX_SW_LEFT,10);sw(0,100);assert(!bypass&&green);
    sw(GX_SW_RIGHT,110);sw(0,150);assert(frozen&&red);
    uint32_t w=engine.grain.write;app_audio(in,out,128);assert(engine.grain.write==w);
    sw(GX_SW_RIGHT,160);sw(0,1160);assert(!frozen&&grain_clear==1u);
    sw(GX_SW_LEFT,1170);sw(0,1970);assert(page==1u&&!bypass);
    assert(values[1][0]==512u&&!(pickup_mask&1u));
    gx_in.knob[GX_KNOB_LEFT_TOP]=300;app_poll(1980);assert(values[1][0]==512u);
    gx_in.knob[GX_KNOB_LEFT_TOP]=600;app_poll(1990);assert(values[1][0]==600u&&(pickup_mask&1u));
    sw(GX_SW_RIGHT,2000);sw(0,2030);sw(GX_SW_RIGHT,2500);sw(0,2530);
    assert(tap_ms==500u);
    gx_in.knob[GX_KNOB_LEFT_TOP]=605;app_poll(2540);assert(tap_ms==0u);
    sw(GX_SW_RIGHT,2550);sw(0,3600);assert(delay_clear==1u);
    sw(GX_SW_LEFT|GX_SW_RIGHT,3610);sw(0,3700);assert(page==1u&&!bypass&&delay_clear==1u);
    sw(GX_SW_LEFT,3710);sw(0,4510);assert(page==0u&&values[0][0]==100u);
    assert(app_command("D",1));app_poll(4520);assert(page==1u&&values[1][0]==605u);
    assert(app_command("Q",1)&&app_command("h",1)&&!app_command("V",1));
    app_status();app_audio(in,out,128);
    printf("PASS DRIFT dual-page pickup, bypass, freeze, clear, tap tempo, chord isolation and query\n");
    return 0;
}
