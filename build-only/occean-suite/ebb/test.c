/* SPDX-License-Identifier: MIT */
#include "ebb.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
static Ebb s,t;
static float in[256],out[256],other[256];
static void tick(Ebb *e,EbbControl *c,unsigned n,float l,float r){
    for(unsigned i=0;i<n;i++){in[2*i]=l;in[2*i+1]=r;}
    assert(!ebb_process(e,c,in,out,n));
    for(unsigned i=0;i<2*n;i++)assert(isfinite(out[i])&&fabsf(out[i])<=1.f);
}
int main(void){
    EbbControl c={.length=1023,.rate=EBB_FORWARD};
    assert(!ebb_init(&s));assert(sizeof(s)<=365000u);
    assert(ebb_process(&s,&c,in,out,129)==-1);
    c.capture++;tick(&s,&c,128,.25f,-.25f);assert(!s.held&&s.valid==64u);
    for(int i=0;i<800;i++)tick(&s,&c,128,.25f,-.25f);
    assert(s.valid==EBB_CAPTURE);
    for(int i=0;i<256;i++)assert(out[i]==in[i]);
    c.capture++;c.loop_mix=1023;tick(&s,&c,128,0,0);
    assert(s.held&&s.length==EBB_CAPTURE);
    uint32_t wr=s.write;
    for(int i=0;i<20;i++)tick(&s,&c,128,0,0);
    assert(s.write==wr&&out[254]>.09f&&out[255]<-.09f);
    /* Reverse/varispeed playback and bounded wrap. */
    for(unsigned rate=0;rate<=EBB_DOUBLE;rate++){
        c.rate=rate;s.at=rate<2?.1f:(float)s.length-.1f;
        tick(&s,&c,128,0,0);assert(s.at>=0&&s.at<s.length);
    }
    /* Overdub never alters memory in reverse; at forward unity updates it. */
    c.rate=EBB_REVERSE;c.overdub=1;
    int16_t preserved=s.ring[s.start][0];s.at=0;
    tick(&s,&c,128,1,1);assert(s.ring[s.start][0]==preserved);
    c.rate=EBB_FORWARD;s.at=0;s.half=0;
    for(int i=0;i<64;i++)tick(&s,&c,128,-.9f,.9f);
    s.at=0;tick(&s,&c,128,-.9f,.9f);
    assert(s.ring[s.start][0]!=preserved);
    c.overdub=0;c.capture++;tick(&s,&c,128,0,0);assert(!s.held&&s.valid==64);
    c.clear++;c.capture++;tick(&s,&c,1,0,0);assert(!s.held&&s.valid==0);
    /* Fresh delay should return signal and preserve stereo polarity. */
    assert(!ebb_init(&s));c=(EbbControl){.rate=EBB_FORWARD,.wet_mix=1023,.time=0,.decay=800};
    for(int i=0;i<60;i++)tick(&s,&c,128,0,0);
    tick(&s,&c,128,.6f,-.6f);float energy=0;
    for(int k=0;k<200;k++){tick(&s,&c,128,0,0);for(int i=0;i<256;i++)energy+=fabsf(out[i]);}
    assert(energy>1.f);
    /* Test every rate/mode, routing, wet hold, event edges, out-of-range controls, stress. */
    for(unsigned mode=0;mode<3;mode++)for(unsigned rate=0;rate<5;rate++){
        c.wet_mode=mode;c.rate=rate;c.cross=1023;c.wet_hold=mode==1;
        c.capture++;c.loop_mix=1023;c.length=800;
        for(int i=0;i<200;i++)tick(&s,&c,128,(i&1)?1:-1,(i&1)?-1:1);
    }
    c.rate=999;c.wet_mode=999;c.time=~0u;c.length=~0u;tick(&s,&c,128,NAN,INFINITY);
    /* Exact in-place and split block parity: same initial history and inputs. */
    assert(!ebb_init(&s)&&!ebb_init(&t));c=(EbbControl){.rate=EBB_FORWARD,.cross=300,.wet_mix=800,.wet_mode=EBB_WASH};
    for(unsigned i=0;i<256;i++)in[i]=other[i]=(i&1)?-.3f:.3f;
    assert(!ebb_process(&s,&c,in,out,128));
    assert(!ebb_process(&t,&c,other,other,31));
    assert(!ebb_process(&t,&c,other+62,other+62,97));
    assert(!memcmp(out,other,sizeof(out)));
    printf("PASS EBB sizeof(Ebb)=%zu; rolling stereo, capture/release/clear, rates, overdub, echo, cross/hold stress, PCM bounds, in-place/block parity\n",sizeof(s));
    return 0;
}
