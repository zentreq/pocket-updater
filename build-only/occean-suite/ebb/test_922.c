/* SPDX-License-Identifier: MIT */
#include "ebb.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

static Ebb s,t;
static int16_t saved[EBB_CAPTURE][2];
static float in[256],out[256],other[256];
static void safe(const Ebb *e,const float *x,uint32_t frames){
    for(uint32_t i=0;i<frames*2u;i++)assert(isfinite(x[i])&&fabsf(x[i])<=1.f);
    if(e->held){
        assert(e->at>=0.f&&e->at<(float)e->length);
        if(e->rhythm_mode){
            assert(e->slice<e->rhythm_count&&e->slice_span>=4u);
            assert(e->slice_begin+e->slice_span<=e->length);
            assert(e->slice_at>=0.f&&e->slice_at<(float)e->slice_span);
            assert(e->rhythm_phase<EBB_STEP_TICKS&&e->rhythm_step<16u);
        }
        for(uint32_t j=0;j<EBB_GRAIN_VOICES;j++)if(e->voices[j].len){
            const EbbGrain *v=&e->voices[j];
            assert(v->span>=4u&&v->begin+v->span<=e->length);
            assert(v->at>=0.f&&v->at<(float)v->span&&v->age<v->len);
        }
    }
}
static float advance(Ebb *e,EbbControl *c,uint32_t frames,float l,float r){
    float energy=0.f;
    while(frames){
        uint32_t n=frames>128u?128u:frames;
        for(uint32_t i=0;i<n;i++){in[2*i]=l;in[2*i+1]=r;}
        assert(!ebb_process(e,c,in,out,n));safe(e,out,n);
        for(uint32_t i=0;i<n;i++)energy+=fabsf(out[2u*i]);
        frames-=n;
    }
    return energy;
}
static void prime(Ebb *e,EbbControl *c){
    assert(!ebb_init(e));
    for(uint32_t i=0;i<800u;i++){
        /* A different amplitude/polarity in each region, no music material. */
        float v=.08f+.04f*(float)((i/50u)%8u);
        if((i/100u)&1u)v=-v;
        advance(e,c,128u,v,-v);
    }
    c->capture++;c->loop_mix=1023u;advance(e,c,1u,0,0);
    assert(e->held&&e->length==EBB_CAPTURE);
}
static uint32_t frames_to_step(const Ebb *e,uint32_t bpm){
    return (EBB_STEP_TICKS-e->rhythm_phase+bpm-1u)/bpm;
}
static void patterns(void){
    static const uint32_t mask[]={0u,0xffffu,0xb6d5u,0x7777u,0xedu|0xed00u};
    static const uint8_t order[16]={0,5,2,7,1,6,3,4,8,13,10,15,9,14,11,12};
    float total[5]={0},rests=0.f;
    for(uint32_t m=EBB_GRID;m<=EBB_SCATTER;m++){
        EbbControl c={.rate=EBB_FORWARD,.length=1023u,.rhythm_slices=16u,.rhythm_bpm=120u,.rhythm_pattern=m};
        prime(&s,&c);memcpy(saved,s.ring,sizeof saved);
        for(uint32_t step=0;step<16u;step++){
            assert(s.rhythm_step==step);
            uint32_t expected=m==EBB_STUTTER?(step/4u)*4u:m==EBB_SCATTER?order[step]:step;
            assert(s.slice==expected&&s.rhythm_open==((mask[m]>>step)&1u));
            uint32_t n=frames_to_step(&s,120u);assert(n>3000u);
            advance(&s,&c,3000u,0,0);
            float e=advance(&s,&c,n-3000u,0,0);
            if((mask[m]>>step)&1u){assert(e>1.f);total[m]+=e;}
            else {assert(e<.01f);rests+=e;}
            assert(s.rhythm_step==((step+1u)&15u));
        }
        assert(!memcmp(saved,s.ring,sizeof saved));
    }
    assert(fabsf(total[EBB_GRID]-total[EBB_SYNC])>10.f);
    assert(fabsf(total[EBB_STUTTER]-total[EBB_SCATTER])>1.f);
    printf("PASS 922 sequence: 16 exact step transitions, slice orders and gated rests (%.6f); audible return energies %.2f %.2f %.2f %.2f\n",rests,total[1],total[2],total[3],total[4]);
}
static void reactive(void){
    EbbControl c={.rate=EBB_FORWARD,.length=1023u,.rhythm_slices=8u,.rhythm_bpm=120u,
        .rhythm_pattern=EBB_REACTIVE,.rhythm_react=1023u};
    prime(&s,&c);advance(&s,&c,9000u,0,0);
    assert(!s.rhythm_open&&s.reaction_hits==0u);
    uint32_t phase=s.rhythm_phase, old=s.slice;
    advance(&s,&c,128u,.55f,0.f);
    assert(s.reaction_hits==1u&&s.rhythm_open&&s.slice==((old+1u)&7u));
    assert(s.rhythm_phase==(phase+128u*120u)%EBB_STEP_TICKS);
    advance(&s,&c,9000u,.55f,0.f);
    assert(s.reaction_hits==1u&&!s.rhythm_open); /* sustain does not re-trigger */
    advance(&s,&c,12000u,0,0);
    old=s.slice;advance(&s,&c,128u,0.f,-.6f);
    assert(s.reaction_hits==2u&&s.slice==((old+1u)&7u)&&s.rhythm_open);
    c.rhythm_react=0u;advance(&s,&c,12000u,0,0);advance(&s,&c,2000u,.9f,.9f);
    assert(s.reaction_hits==2u&&!s.rhythm_open);
    /* Active wet and loop feedback cannot self-trigger a dry-only detector. */
    c.rhythm_react=1023u;c.wet_mix=c.cross=1023u;c.wet_hold=1u;
    advance(&s,&c,22000u,0,0);assert(s.reaction_hits==2u);
    printf("PASS 922 reactive: L/R transient slice advance, refractory and sustained rejection, independent phase, sensitivity off, dry-only detector\n");
}
static void independent(void){
    EbbControl c={.rate=EBB_FORWARD,.length=1023u},d=c;
    prime(&s,&c);prime(&t,&d);
    c.transport_q10=512u;d.transport_q10=2048u;d.clock=1023u;d.crush=900u;
    float a=s.at,b=t.at;
    advance(&s,&c,256u,0,0);advance(&t,&d,256u,0,0);
    assert(s.at-a==64.f&&t.at-b==256.f);
    c.rhythm_pattern=d.rhythm_pattern=EBB_GRID;c.rhythm_slices=d.rhythm_slices=8u;
    c.rhythm_bpm=d.rhythm_bpm=120u;
    advance(&s,&c,128u,0,0);advance(&t,&d,128u,0,0);
    assert(s.rhythm_phase==t.rhythm_phase&&s.slice==t.slice&&s.slice_at!=t.slice_at);
    advance(&s,&c,35000u,0,0);advance(&t,&d,35000u,0,0);
    assert(s.rhythm_phase==t.rhythm_phase&&s.rhythm_step==t.rhythm_step&&s.slice==t.slice);
    c.rhythm_bpm=60u;d.rhythm_bpm=240u;a=s.at;b=t.at;
    /* Different tempo does not affect continuous source pointer advance. */
    advance(&s,&c,256u,0,0);advance(&t,&d,256u,0,0);
    assert(s.at-a==64.f&&t.at-b==256.f&&s.rhythm_phase!=t.rhythm_phase);
    printf("PASS 922 independent transport: 0.5x and 2x pointer rates, virtual colour clock does not change tempo, BPM does not change read rate\n");
}
static void stress(void){
    assert(!ebb_init(&s)&&!ebb_init(&t));
    EbbControl c={.length=0,.rate=EBB_FORWARD,.loop_mix=1023u,.wet_mix=800u,
        .decay=1023u,.cross=1023u,.time=1023u,.grain_mix=1023u,.grain_size=1023u,
        .grain_density=1023u,.grain_position=1023u,.grain_scatter=1023u,.grain_spread=1023u,
        .clock=1023u,.crush=1023u,.drive=1023u,.pitch_mix=768u,.rhythm_react=1023u};
    advance(&s,&c,128u,.6f,-.5f);advance(&t,&c,128u,.6f,-.5f);
    c.capture++;
    for(uint32_t b=0;b<900u;b++){
        if(b==600u||b==750u)c.capture++;
        if(b==850u)c.clear++;
        c.rate=(b/9u)%5u;c.wet_mode=(b/27u)%3u;c.wet_hold=(b/20u)&1u;
        c.rhythm_pattern=(b/11u)%6u;c.rhythm_slices=2u<<((b/15u)%4u);
        c.transport_q10=(b&1u)?256u:2048u;c.rhythm_bpm=(b&2u)?45u:240u;
        if(b==720u){c.rhythm_pattern=c.rhythm_slices=c.transport_q10=c.rhythm_bpm=~0u;}
        for(uint32_t i=0;i<256u;i++)in[i]=other[i]=(i&1u)?-.2f:(b&8u)?.7f:0.f;
        assert(!ebb_process(&s,&c,in,out,128u));safe(&s,out,128u);
        assert(!ebb_process(&t,&c,other,other,17u));
        assert(!ebb_process(&t,&c,other+34,other+34,111u));safe(&t,other,128u);
        assert(!memcmp(out,other,sizeof out));
        if(s.held)assert(s.length==64u);
    }
    assert(!memcmp(s.ring,t.ring,sizeof s.ring));
    puts("PASS 922 minimum window: all patterns, rates, small slices, slice-local grains, malformed values, in-place/block parity, bounded all-effects stress");
}
int main(void){
    assert(sizeof(Ebb)<=365000u);
    patterns();reactive();independent();stress();
    printf("PASS 922 EBB state %zu bytes; no added audio buffers\n",sizeof(Ebb));
    return 0;
}
