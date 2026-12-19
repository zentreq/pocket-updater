/* SPDX-License-Identifier: MIT */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <math.h>
#include "texture.h"
static TxEngine s;
static int32_t in[TX_BLOCK*2u],out[TX_BLOCK*2u];
static TxControl defaults(void){
    TxControl c={{512,256,512,512,0,3,0,0,0},0,0,1023,0,1023,0,0,1,0};
    return c;
}
static void reset(void){memset(&s,0,sizeof s);memset(in,0,sizeof in);memset(out,0,sizeof out);tx_init(&s);}
static void block(TxControl *c){assert(tx_process(&s,c,in,out,TX_BLOCK,0)==0);}
static void silence(TxControl *c,unsigned blocks){memset(in,0,sizeof in);while(blocks--)block(c);}
int main(void){
    reset();TxControl c=defaults();
    assert(sizeof s<270000u);
    in[0]=-8388608;in[1]=8388607;
    assert(!tx_process(&s,&c,in,in,TX_BLOCK,0));assert(in[0]==-8388608&&in[1]==8388607);
    in[0]=123456;in[1]=-99999;assert(!tx_process(&s,&c,in,out,1,1));assert(out[0]==123456&&out[1]==123456);
    out[0]=4321;assert(tx_process(&s,&c,in,out,TX_BLOCK+1,0)==-1&&out[0]==4321);
    assert(tx_process(&s,&c,in,out,0,0)==-1);

    reset();c=defaults();c.bypass=0;silence(&c,100);
    float l,r;tx_lengths(&c,&l,&r);assert(l>1102.f&&l<1104.f&&l==r);
    int peak=0;uint32_t peak_at=0;in[0]=2097152;
    for(uint32_t b=0;b<24;b++){
        block(&c);memset(in,0,sizeof in);
        for(uint32_t i=0;i<TX_BLOCK;i++){assert(out[2u*i+1u]==0);if(out[2u*i]>peak){peak=out[2u*i];peak_at=b*TX_BLOCK+i;}}
    }
    assert(peak>1500000&&fabsf((float)peak_at-l)<2.f);
    c.tap_ms=500;c.mode=4;tx_lengths(&c,&l,&r);assert(fabsf(l-11029.5f)<.1f&&l==r);
    c.tap_ms=0;c.mode=0;c.time=1023;block(&c);assert(s.fade>0u);
    silence(&c,12);assert(s.fade==0&&s.current[0]>28000.f);

    reset();c=defaults();c.bypass=0;c.mode=1;c.spread=1023;c.feedback=900;silence(&c,100);
    in[0]=2097152;unsigned bounced=0;
    for(unsigned b=0;b<40;b++){block(&c);memset(in,0,sizeof in);for(unsigned i=0;i<TX_BLOCK;i++)if(out[2*i+1]>1000)bounced++;}
    assert(bounced>0);c.delay_clear++;block(&c);for(unsigned i=0;i<TX_BLOCK*2u;i++)assert(out[i]==0);
    printf("PASS DRIFT stereo delay isolation, measured sample %u (fractional target), tap division, tap fade, ping-pong and clear\n",peak_at);

    /* A real stereo capture: antiphase survives, and right-only silence survives.
     * Exercise full-size/full-pitch trajectories in all nine grain modes. */
    reset();c=defaults();c.bypass=0;c.mix=0;c.grain.mix=1023;
    c.grain.size=1023;c.grain.pitch=1023;c.grain.density=1023;
    for(unsigned b=0;b<GR_N/64u+10u;b++){
        for(unsigned j=0;j<TX_BLOCK;j++){int32_t v=(int32_t)(3000000.0*sin((b*TX_BLOCK+j)*.071));in[2u*j]=v;in[2u*j+1u]=-v;}
        block(&c);
    }
    assert(s.grain.valid==GR_N);unsigned count=0;
    for(unsigned i=0;i<GR_N;i++){assert(s.grain.ring[2u*i]+s.grain.ring[2u*i+1u]==0);count+=s.grain.ring[2u*i]!=0;}
    assert(count>GR_N/2u);c.grain.freeze=1;memset(in,0,sizeof in);
    uint32_t write=s.grain.write;
    for(unsigned mode=0;mode<9u;mode++){
        c.grain.mode=mode;unsigned wet=0,opposite=0;
        for(unsigned b=0;b<350;b++){block(&c);if(b>120u)for(unsigned j=0;j<TX_BLOCK;j++){
            if(out[2u*j]&&out[2u*j+1u]){wet++;opposite+=(out[2u*j]<0)!=(out[2u*j+1u]<0);}
        }}
        assert(wet>1000);if(mode==3u)assert(opposite*100u>wet*98u);
        assert(s.grain.write==write);
    }
    c.grain.clear++;block(&c);assert(s.grain.valid==0);

    c.grain.freeze=0;c.grain.mix=0;c.mix=1023;c.feedback=c.spread=c.tone=c.time=c.mode=c.tap_ms=UINT32_MAX;
    c.grain.position=c.grain.size=c.grain.pitch=c.grain.density=c.grain.mode=UINT32_MAX;
    s.write=UINT32_MAX-200u;
    for(unsigned b=0;b<550;b++){
        for(unsigned j=0;j<TX_BLOCK*2u;j++)in[j]=(j&1u)?INT32_MIN:INT32_MAX;
        block(&c);for(unsigned j=0;j<TX_BLOCK*2u;j++){assert(out[j]>=-8388608&&out[j]<=8388607);}
    }
    assert(s.write<100000u&&s.valid==TX_DELAY_N);
    printf("PASS DRIFT stereo freeze, all nine maximum-trajectory modes, bounds and wrap; engine bytes=%zu\n",sizeof s);
    return 0;
}
