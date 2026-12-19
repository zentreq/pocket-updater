/* SPDX-License-Identifier: MIT */
#include "texture.h"
#define GX_USB_PRODUCT "OCCEAN DRIFT"
#define GX_UPDATE_ID "SDK-Galaxia_910"
#include "gx_runtime.c"
static TxEngine engine;
/* Pages: grain and delay. Six saved positions per page; selector is field 5.
 * Only main-loop fields are mutable outside the audio IRQ. */
static uint32_t values[2][6]={{512,256,512,512,512,0},{512,384,512,256,256,0}};
static uint32_t page,bypass=1,frozen,grain_clear,delay_clear,tap_ms;
static uint32_t pickup_mask,previous[6],previous_valid;
static volatile TxControl banks[2];
static volatile uint32_t active;
static uint32_t tapped,last_tap;
static uint32_t limit(uint32_t x,uint32_t hi){return x>hi?hi:x;}
static void publish(void){
    TxControl c={{values[0][0],values[0][1],values[0][2],values[0][3],values[0][4],values[0][5],0,frozen,grain_clear},
      values[1][0],values[1][1],values[1][2],values[1][3],values[1][4],values[1][5],
      tap_ms,bypass,delay_clear};
    uint32_t next=active^1u;
    banks[next]=c;active=next;
}
static void select_page(uint32_t p){
    if(p==page)return;
    page=p;pickup_mask=0;previous_valid=0;tapped=0;
}
static void app_init(void){tx_init(&engine);publish();gx_led(0,0);}
static void app_audio(const int32_t *in,int32_t *out,uint32_t frames){
    uint32_t slot=active;TxControl c=banks[slot];uint32_t mono=(uint32_t)gx_mono_input();
    while(frames){
        uint32_t n=limit(frames,TX_BLOCK);
        (void)tx_process(&engine,&c,in,out,n,mono);
        in+=2u*n;out+=2u*n;frames-=n;
    }
}
static void app_poll(uint32_t now){
    static uint32_t last,prev_sw,left_down,right_down,held[GX_KNOBS],detent,started,chord;
    if(now-last<5u)return;
    last=now;
    uint32_t sw=gx_in.switches;
    if((sw&(GX_SW_LEFT|GX_SW_RIGHT))==(GX_SW_LEFT|GX_SW_RIGHT))chord=1;
    if(chord){
        prev_sw=0;
        if(!(sw&(GX_SW_LEFT|GX_SW_RIGHT)))chord=0;
        return;
    }
    if((sw&~prev_sw)&GX_SW_LEFT)left_down=now;
    if((sw&~prev_sw)&GX_SW_RIGHT)right_down=now;
    if((prev_sw&~sw)&GX_SW_LEFT){
        if(now-left_down>=700u)select_page(page^1u);
        else bypass^=1u;
    }
    if((prev_sw&~sw)&GX_SW_RIGHT){
        if(page==0u){
            if(now-right_down>=900u){grain_clear++;frozen=0;}
            else frozen^=1u;
        }else if(now-right_down>=900u){delay_clear++;tapped=0;}
        else {
            uint32_t interval=now-last_tap;
            if(tapped&&interval>=100u&&interval<=1800u)tap_ms=interval;
            tapped=1;last_tap=now;
        }
    }
    prev_sw=sw;
    uint32_t raw[GX_KNOBS];
    for(uint32_t i=0;i<GX_KNOBS;i++)raw[i]=limit(gx_knob_steady(&held[i],gx_in.knob[i]),1023u);
    detent=limit(gx_selector_position(raw[GX_KNOB_SELECTOR],detent),8u);
    uint32_t v[6]={raw[GX_KNOB_LEFT_TOP],raw[GX_KNOB_LEFT_BOTTOM],raw[GX_KNOB_MIDDLE_BOTTOM],raw[GX_KNOB_RIGHT_BOTTOM],raw[GX_KNOB_RIGHT_TOP],detent};
    /* First boot uses actual grain knob positions, with global bypass on.
     * On later page changes controls must cross the saved value to take over. */
    if(!started){if(page==0u)pickup_mask=63u;started=1;}
    for(uint32_t i=0;i<6u;i++){
        uint32_t old=values[page][i],a=v[i],tol=i<5u?12u:0u;
        uint32_t dist=a>old?a-old:old-a;
        if(!(pickup_mask&(1u<<i))&&(dist<=tol||(previous_valid&&
           ((previous[i]<=old&&a>=old)||(previous[i]>=old&&a<=old)))))pickup_mask|=1u<<i;
        if(pickup_mask&(1u<<i)){
            if(page==1u&&i==0u&&a!=old&&previous_valid&&
               (a>previous[i]?a-previous[i]:previous[i]-a)>2u){tap_ms=0;tapped=0;}
            values[page][i]=a;
        }
        previous[i]=a;
    }
    previous_valid=1;publish();
    gx_led(page?(int)((now/250u)&1u):(int)frozen,!bypass);
}
static int app_command(const char *line,uint32_t n){
    if(n!=1u)return 0;
    if(line[0]=='G'){select_page(0);return 1;}
    if(line[0]=='D'){select_page(1);return 1;}
    if(line[0]=='Q'){
        gx_putd("page=",page);gx_putd("freeze=",frozen);gx_putd("tap_ms=",tap_ms);
        gx_putd("grain_mode=",values[0][5]);gx_putd("delay_mode=",values[1][5]);return 1;
    }
    if(line[0]=='h'){
        gx_puts("DRIFT: left short bypass, long page; right grain freeze/clear or delay tap/clear. G/D page, Q query.\r\n");return 1;
    }
    return 0;
}
static void app_status(void){
    gx_putd("page=",page);gx_putd("bypass=",bypass);gx_putd("freeze=",frozen);
    gx_putd("tap_ms=",tap_ms);gx_putd("pickup=",pickup_mask);
    gx_putd("capture_bytes=",GR_N*GR_CHANNELS*2u);gx_putd("delay_bytes=",TX_DELAY_N*4u);
}
