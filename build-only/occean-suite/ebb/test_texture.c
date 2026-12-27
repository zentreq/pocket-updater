/* SPDX-License-Identifier: MIT */
#include "ebb.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

static Ebb s,t;
static int16_t saved[EBB_CAPTURE][2];
static float input[256],output[256],other[256];
static void check(const float *out,unsigned frames){
    for(unsigned i=0;i<frames*2u;i++)assert(isfinite(out[i])&&fabsf(out[i])<=1.f);
}
static void tick(Ebb *e,EbbControl *c,unsigned n,float l,float r){
    for(unsigned i=0;i<n;i++){input[2*i]=l;input[2*i+1]=r;}
    assert(!ebb_process(e,c,input,output,n));check(output,n);
}
static unsigned voices(const Ebb *e){
    unsigned n=0;
    for(unsigned j=0;j<EBB_GRAIN_VOICES;j++)if(e->voices[j].len){
        assert(e->voices[j].at>=0.f&&e->voices[j].at<(float)e->length);
        assert(e->voices[j].age<e->voices[j].len);
        n++;
    }
    return n;
}
static void fill(Ebb *e,EbbControl *c,float l,float r,unsigned blocks){
    for(unsigned i=0;i<blocks;i++)tick(e,c,128,l,r);
}
static void capture(Ebb *e,EbbControl *c){
    c->capture++;tick(e,c,128,0,0);assert(e->held);
}
static float energy(void){
    float sum=0.f;
    for(unsigned i=0;i<256;i++)sum+=fabsf(output[i]);
    return sum;
}
static void read_only_grains(void){
    assert(!ebb_init(&s));
    EbbControl c={.rate=EBB_FORWARD,.length=1023};
    fill(&s,&c,.35f,-.35f,800);
    c.loop_mix=1023;c.grain_mix=1023;c.grain_size=200;
    c.grain_density=1023;c.grain_position=511;c.grain_scatter=1023;
    capture(&s,&c);assert(s.length==EBB_CAPTURE);
    memcpy(saved,s.ring,sizeof(saved));unsigned peak=0;float total=0.f;
    c.overdub=1;
    for(unsigned rate=0;rate<=EBB_DOUBLE;rate++){
        c.rate=rate;
        for(unsigned i=0;i<140;i++){
            tick(&s,&c,128,0,0);
            unsigned n=voices(&s);if(n>peak)peak=n;
            total+=energy();
            for(unsigned j=0;j<128;j++)assert(fabsf(output[2*j]+output[2*j+1])<.000002f);
        }
    }
    assert(total>100.f&&peak>=4u&&peak<=EBB_GRAIN_VOICES);
    assert(!memcmp(saved,s.ring,sizeof(saved))); /* all readers share the frozen capture */
    c.clear++;tick(&s,&c,128,0,0);assert(!s.held&&voices(&s)==0);
    c.overdub=0;fill(&s,&c,0,0,32);
    assert(energy()==0.f);
    printf("PASS shared-buffer grain pool: peak %u voices, stereo polarity, 5 speeds, read-only, clear/fade\n",peak);
}
static void short_window(void){
    assert(!ebb_init(&s));
    EbbControl c={.rate=EBB_FORWARD,.length=0,.loop_mix=1023,
        .grain_mix=1023,.grain_size=1023,.grain_density=1023,.grain_position=1023,
        .grain_scatter=1023,.grain_spread=1023};
    tick(&s,&c,128,.5f,0);capture(&s,&c);
    assert(s.length==64u);
    float e=0.f;
    for(unsigned i=0;i<200;i++){
        c.rate=i%5;tick(&s,&c,128,0,0);voices(&s);e+=energy();
        for(unsigned j=0;j<128;j++)assert(output[2*j+1]==0.f);
    }
    assert(e>1.f);
    c.capture++;tick(&s,&c,128,0,0);assert(!s.held&&voices(&s)==0);
    capture(&s,&c);
    assert(s.length==64u);
    for(unsigned i=0;i<32;i++)tick(&s,&c,128,0,0);
    c.grain_mix=0;
    for(unsigned i=0;i<32;i++)tick(&s,&c,128,0,0);
    assert(!voices(&s)&&s.gm==0.f);
    printf("PASS minimum capture wrap, stereo isolation with spread, release/recapture, grains off\n");
}
static void clock_and_crush(void){
    assert(!ebb_init(&s));
    EbbControl c={.rate=EBB_FORWARD,.length=1023};
    /* Non-musical alternating test stimulus. */
    for(unsigned i=0;i<256;i++){
        for(unsigned j=0;j<128;j++){
            float v=(float)((i*128+j)%101)/50.f-1.f;
            input[2*j]=.7f*v;input[2*j+1]=-.7f*v;
        }
        assert(!ebb_process(&s,&c,input,output,128));
    }
    c.loop_mix=1023;c.clock=1023;capture(&s,&c);
    fill(&s,&c,0,0,64);
    assert(s.clock==1.f&&s.active==1.f&&s.lm==1.f);
    unsigned repeated=0;
    for(unsigned j=1;j<128;j++)if(output[2*j]==output[2*j-2])repeated++;
    assert(repeated>=110u&&energy()>1.f); /* at most 1 update per 16 samples */
    for(unsigned j=0;j<128;j++)assert(fabsf(output[2*j]+output[2*j+1])<.000001f);
    c.clock=0;c.crush=1023;fill(&s,&c,0,0,64);
    assert(s.clock==0.f&&s.crush==1.f);
    unsigned varied=0;
    for(unsigned j=0;j<128;j++){
        float q=output[2*j]*32.f;
        assert(fabsf(q-roundf(q))<.000001f);
        if(j&&output[2*j]!=output[2*j-2])varied++;
    }
    assert(varied>10u&&energy()>1.f);
    printf("PASS virtual clock: %u/127 repeated sample pairs at /16; independent 5-bit quantisation\n",repeated);
}
static float drive_level(float level,uint32_t drive){
    EbbControl c={.rate=EBB_FORWARD,.length=1023};
    assert(!ebb_init(&s));fill(&s,&c,level,-level,256);c.loop_mix=1023;c.drive=drive;
    capture(&s,&c);fill(&s,&c,0,0,50);
    assert(fabsf(output[254]+output[255])<.00001f);
    return fabsf(output[254]);
}
static void saturation(void){
    float clean=drive_level(.1f,0), quiet=drive_level(.1f,1023);
    float loud=drive_level(.8f,1023);
    assert(clean>.045f&&clean<.055f);
    assert(quiet>clean*3.f&&quiet<loud&&loud<=.5f);
    assert(quiet/.1f>loud/.8f);
    printf("PASS bounded saturation: clean %.4f, driven quiet %.4f, driven loud %.4f\n",clean,quiet,loud);
}
static void wet_colour(void){
    assert(!ebb_init(&s)&&!ebb_init(&t));
    EbbControl c={.rate=EBB_FORWARD,.wet_mode=EBB_ECHO,.wet_mix=1023,.time=0};
    EbbControl d=c;d.clock=1023;d.crush=900;d.drive=700;
    unsigned different=0;float wet_energy=0.f;
    for(unsigned b=0;b<180;b++){
        for(unsigned j=0;j<128;j++){
            float v=b<100?((float)((128*b+j)%101)/50.f-1.f)*.4f:0.f;
            input[2*j]=v;input[2*j+1]=-v;
        }
        assert(!ebb_process(&s,&c,input,output,128));
        assert(!ebb_process(&t,&d,input,other,128));
        check(output,128);check(other,128);
        if(b>=100&&b<110)for(unsigned j=0;j<256;j++){
            if(fabsf(output[j]-other[j])>.001f)different++;
            wet_energy+=fabsf(other[j]);
        }
    }
    assert(!s.held&&!t.held&&different>256u&&wet_energy>1.f);
    printf("PASS wet-only echo return receives independent clock/crush/drive without capture\n");
}
static void parity_and_stress(void){
    assert(!ebb_init(&s)&&!ebb_init(&t));
    EbbControl c={.length=900,.rate=EBB_REVERSE_HALF,.wet_mode=EBB_WASH,
        .loop_mix=1023,.wet_mix=900,.cross=1023,.decay=1023,.time=1023,
        .grain_mix=1023,.grain_size=800,.grain_density=1023,.grain_position=1000,
        .grain_scatter=1023,.grain_spread=1023,.clock=920,.crush=700,.drive=600};
    /* Same event boundaries, different processing partitions and one exact in-place path. */
    for(unsigned b=0;b<600;b++){
        if(b==100||b==400||b==450)c.capture++;
        if(b==500)c.clear++;
        c.rate=(b/30)%5;c.wet_mode=(b/50)%3;
        for(unsigned i=0;i<256;i++)input[i]=other[i]=(i&1)?-.6f:.9f;
        assert(!ebb_process(&s,&c,input,output,128));
        assert(!ebb_process(&t,&c,other,other,31));
        assert(!ebb_process(&t,&c,other+62,other+62,97));
        check(output,128);assert(!memcmp(output,other,sizeof(output)));
    }
    assert(!memcmp(s.ring,t.ring,sizeof(s.ring)));
    c.grain_size=c.grain_position=c.grain_spread=c.grain_scatter=c.grain_density=
        c.grain_mix=c.clock=c.crush=c.drive=~0u;
    c.wet_hold=1;c.overdub=1;
    for(unsigned i=0;i<400;i++)tick(&s,&c,128,(i&1)?1.f:-1.f,(i&1)?-1.f:1.f);
    tick(&s,&c,128,NAN,INFINITY);
    /* All colour controls may be extreme, but a muted return must not colour dry. */
    assert(!ebb_init(&s));c.loop_mix=c.wet_mix=0;c.capture=0;c.clear=0;
    for(unsigned i=0;i<64;i++)tick(&s,&c,128,.1234f,-.6543f);
    assert(!memcmp(input,output,sizeof(input)));
    printf("PASS all-effects block/in-place parity, malformed controls, feedback stress and bit-exact clean dry\n");
}
int main(void){
    assert(sizeof(Ebb)<=365000u);
    read_only_grains();short_window();clock_and_crush();saturation();wet_colour();parity_and_stress();
    printf("PASS EBB expanded: %zu bytes; capture, echo and reverb buffers unchanged\n",sizeof(Ebb));
    return 0;
}
