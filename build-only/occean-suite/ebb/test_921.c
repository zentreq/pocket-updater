/* SPDX-License-Identifier: MIT */
#include "ebb.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
static Ebb e[3];
static float in[256],out[3][256],plain[256];
static void stimulus(unsigned b,unsigned active){
    for(unsigned i=0;i<128;i++){
        float x=b<active?.32f*sinf((float)(b*128u+i)*(6.28318530718f*220.f/44118.f)):0.f;
        in[2*i]=x;in[2*i+1]=-.7f*x;
    }
}
static void run(Ebb *s,EbbControl *c,float *dest){
    assert(!ebb_process(s,c,in,dest,128));
    for(unsigned i=0;i<256;i++)assert(isfinite(dest[i])&&fabsf(dest[i])<=1.f);
}
int main(void){
    EbbControl c={.rate=EBB_FORWARD,.wet_mix=1023,.time=512,.decay=650,.pitch_mix=768};
    float energy[3]={0},diff[3]={0},pd=0;
    for(unsigned k=0;k<3;k++)assert(!ebb_init(&e[k]));
    for(unsigned b=0;b<400;b++){
        stimulus(b,40);
        for(unsigned k=0;k<3;k++){c.wet_mode=k;run(&e[k],&c,out[k]);}
        if(b>=40){
            for(unsigned k=0;k<3;k++)for(unsigned i=0;i<256;i++){
                energy[k]+=fabsf(out[k][i]);diff[k]+=fabsf(out[k][i]-out[(k+1)%3][i]);
            }
        }
    }
    for(unsigned k=0;k<3;k++)assert(energy[k]>5.f&&diff[k]>5.f);
    printf("PASS independent wet tails: energy %g %g %g adjacent difference %g %g %g\n",energy[0],energy[1],energy[2],diff[0],diff[1],diff[2]);
    assert(!ebb_init(&e[0])&&!ebb_init(&e[1]));c.wet_mode=EBB_WASH;
    EbbControl d=c;d.pitch_mix=0;
    for(unsigned b=0;b<360;b++){
        stimulus(b,230);
        run(&e[0],&c,out[0]);run(&e[1],&d,plain);
        if(b>100u)for(unsigned i=0;i<256;i++)pd+=fabsf(out[0][i]-plain[i]);
    }
    assert(pd>30.f&&e[0].pitch_mix>.7f&&e[1].pitch_mix==0);
    printf("PASS octave reader changes Wash output, cumulative abs difference %g\n",pd);
    /* Identical independent engines freeze the same delay. Once the input
     * gate settles, new input must not enter the frozen ring, even with CROSS. */
    c=(EbbControl){.rate=EBB_FORWARD,.wet_mix=1023,.time=350,.decay=650,.cross=800};
    assert(!ebb_init(&e[0])&&!ebb_init(&e[1])&&!ebb_init(&e[2]));
    for(unsigned b=0;b<130;b++){
        stimulus(b,130);for(unsigned k=0;k<3;k++)run(&e[k],&c,out[k]);
    }
    c.wet_hold=1;d=c;d.wet_hold=0;
    float frozen=0,unfrozen=0;
    for(unsigned b=0;b<900;b++){
        memset(in,0,sizeof(in));run(&e[0],&c,out[0]);
        if(b>80)for(unsigned i=0;i<256;i++)in[i]=.6f;
        run(&e[1],&c,out[1]);memset(in,0,sizeof(in));run(&e[2],&d,out[2]);
        if(b>700)for(unsigned i=0;i<256;i++){frozen+=fabsf(out[0][i]);unfrozen+=fabsf(out[2][i]);}
    }
    assert(e[0].freeze==1.f&&e[1].freeze==1.f);
    assert(e[0].hold_delay==e[1].hold_delay);
    assert(!memcmp(e[0].delay,e[1].delay,sizeof e[0].delay));
    assert(frozen>1.f&&frozen>unfrozen*3.f);
    printf("PASS fixed delay freeze rejects fresh input; late energy held=%g normal=%g\n",frozen,unfrozen);
    c.wet_hold=0;for(unsigned b=0;b<50;b++){stimulus(b,50);run(&e[0],&c,out[0]);}
    assert(e[0].freeze==0.f);
    /* Rate rows: same held history, predictable phase advances across all
     * nine selections (wet mix zero), and half-speed/reverse differ. */
    for(unsigned k=0;k<3;k++){
        assert(!ebb_init(&e[k]));c=(EbbControl){.rate=EBB_FORWARD,.length=900};
        for(unsigned b=0;b<200;b++){stimulus(b,200);run(&e[k],&c,out[k]);}
        c.capture=1;c.loop_mix=1023;c.rate=k==0?EBB_FORWARD:k==1?EBB_REVERSE:EBB_HALF;
        memset(in,0,sizeof in);run(&e[k],&c,out[k]);assert(e[k].held);
        for(unsigned m=0;m<3;m++){
            c.wet_mode=m;e[k].at=300.f;
            run(&e[k],&c,out[k]);
            assert(e[k].at==(k==0?364.f:k==1?236.f:332.f));
        }
    }
    puts("PASS all nine combinations: expected rate advance, separate wet tails; host tests only");
    return 0;
}
