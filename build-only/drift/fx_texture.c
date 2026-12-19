/* SPDX-License-Identifier: MIT */
#include "texture.h"
static uint32_t umin(uint32_t a,uint32_t b){return a<b?a:b;}
static float clip(float x,float a,float b){return x<a?a:x>b?b:x;}
static float absf(float x){return x<0.f?-x:x;}
static float norm(uint32_t x){return (float)umin(x,1023u)*(1.f/1023.f);}
static float sample(int32_t x){
    if(x>8388607)x=8388607;
    if(x< -8388608)x=-8388608;
    return (float)x*(1.f/8388608.f);
}
static int32_t pcm24(float x){return (int32_t)(clip(x,-1.f,8388607.f/8388608.f)*8388608.f);}
static int16_t pcm16(float x){return (int16_t)(clip(x,-1.f,32767.f/32768.f)*32768.f);}
void tx_init(TxEngine *s){if(s)gr_init(&s->grain);}
void tx_lengths(const TxControl *c,float *left,float *right){
    static const float ratios[9]={1.f,1.f,.75f,1.25f,1.f,.667f,1.f,.875f,1.125f};
    static const float division[9]={1.f,1.f,1.f,.75f,.5f,.667f,1.f,.5f,.75f};
    uint32_t mode=umin(c->mode,8u);
    float ms=25.f+615.f*norm(c->time);
    if(c->tap_ms>=100u && c->tap_ms<=1800u)ms=(float)c->tap_ms*division[mode];
    float d=ms*((float)GR_RATE/1000.f);
    *left=clip(d,1.f,(float)(TX_DELAY_N-2u));
    *right=clip(d*ratios[mode],1.f,(float)(TX_DELAY_N-2u));
}
static float at(const TxEngine *s,uint32_t ago,uint32_t ch){
    if(!ago || ago>s->valid)return 0.f;
    return (float)s->delay[((s->write-ago)&TX_DELAY_MASK)*2u+ch]*(1.f/32768.f);
}
static float read_tap(const TxEngine *s,float delay,uint32_t ch){
    uint32_t a=(uint32_t)delay;
    float f=delay-(float)a;
    return at(s,a,ch)*(1.f-f)+at(s,a+1u,ch)*f;
}
static void reset_delay(TxEngine *s){
    s->valid=0;s->fade=0;s->current[0]=s->current[1]=0.f;
    s->lp[0]=s->lp[1]=0.f;
}
int tx_process(TxEngine *s,const TxControl *c,const int32_t *in,int32_t *out,uint32_t frames,uint32_t mono){
    if(!s||!c||!in||!out||!frames||frames>TX_BLOCK)return -1;
    GrControl grain=c->grain;grain.bypass=0;
    gr_process(&s->grain,&grain,in,s->scratch,frames,mono);
    if(c->delay_clear!=s->seen_clear){reset_delay(s);s->seen_clear=c->delay_clear;}
    float wanted[2];tx_lengths(c,&wanted[0],&wanted[1]);
    if(s->current[0]==0.f){s->current[0]=wanted[0];s->current[1]=wanted[1];}
    uint32_t mode=umin(c->mode,8u);
    float wantfb=.9f*norm(c->feedback),wanttone=.025f+.575f*norm(c->tone);
    if(mode==6u)wanttone*=.25f;
    float wantcross=norm(c->spread);
    if(mode==1u)wantcross=.9f+.1f*wantcross;
    if(mode==8u)wantcross=.5f+.5f*wantcross;
    float wantmix=norm(c->mix),wantwet=c->bypass?0.f:1.f;
    for(uint32_t i=0;i<frames;i++){
        /* A tap transition never jumps a read position in one sample.
         * Coalesce control changes while the fixed-duration fade completes. */
        if(!s->fade && (absf(wanted[0]-s->current[0])>=2.f||absf(wanted[1]-s->current[1])>=2.f)){
            s->next[0]=wanted[0];s->next[1]=wanted[1];s->fade=1024u;
        }
        float blend=s->fade?(float)(1024u-s->fade)*(1.f/1024.f):0.f;
        float echo[2],x[2],dry[2];
        dry[0]=sample(in[2u*i]);dry[1]=sample(mono?in[2u*i]:in[2u*i+1u]);
        for(uint32_t ch=0;ch<2u;ch++){
            float a=read_tap(s,s->current[ch],ch);
            echo[ch]=s->fade?a+(read_tap(s,s->next[ch],ch)-a)*blend:a;
            x[ch]=sample(s->scratch[2u*i+ch]);
        }
        if(s->fade && !--s->fade){s->current[0]=s->next[0];s->current[1]=s->next[1];}
        s->feedback+=(wantfb-s->feedback)*.002f;
        s->tone+=(wanttone-s->tone)*.002f;
        s->cross+=(wantcross-s->cross)*.002f;
        s->mix+=(wantmix-s->mix)*.004f;
        s->wet+=(wantwet-s->wet)*.004f;
        for(uint32_t ch=0;ch<2u;ch++)s->lp[ch]+=(echo[ch]-s->lp[ch])*s->tone;
        for(uint32_t ch=0;ch<2u;ch++){
            float fb=s->lp[ch]*(1.f-s->cross)+s->lp[ch^1u]*s->cross;
            s->delay[(s->write&TX_DELAY_MASK)*2u+ch]=pcm16(x[ch]+fb*s->feedback);
            float wet=x[ch]*(1.f-s->mix)+echo[ch]*s->mix;
            out[2u*i+ch]=pcm24(dry[ch]*(1.f-s->wet)+wet*s->wet);
        }
        s->write++;if(s->valid<TX_DELAY_N)s->valid++;
    }
    return 0;
}
