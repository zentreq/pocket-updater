/* SPDX-License-Identifier: MIT */
/* EBB: original rolling stereo microlooper, shared-buffer grains and dual effects.
 * Reuses OCCEAN ETHER and the GRAIN Long decimator coefficients.
 * Portable DSP core: no device I/O, allocation, or firmware packaging. */
#include "ebb.h"
#if defined(__PI32V2__)
extern void *memset(void *dst, int value, unsigned bytes);
#else
#include <string.h>
#endif
static float clip(float x,float a,float b){return x<a?a:x>b?b:x;}
static float sane(float x){return x==x?clip(x,-1.f,1.f):0.f;}
static float norm(uint32_t x){return (float)(x>1023u?1023u:x)/1023.f;}
static float lerp(float a,float b,float t){return a+(b-a)*t;}
static int16_t q16(float x){return (int16_t)(clip(x,-1.f,32767.f/32768.f)*32768.f);}
static float uq(int16_t q){return q*(1.f/32768.f);}
static uint32_t inc(uint32_t x,uint32_t n){return x+1u==n?0u:x+1u;}
static uint32_t ring_index(const Ebb *s,uint32_t p){
    uint32_t k=s->start+p; return k>=EBB_CAPTURE?k-EBB_CAPTURE:k;
}
static float abs1(float v){return v<0.f?-v:v;}
static float wrap(float x,float n){
    /* All callers advance or offset by at most one window. */
    if(x<0.f)x+=n;
    if(x>=n)x-=n;
    return x;
}
static float approach(float a,float b){float v=a+(b-a)*.004f;return v>b-.00001f&&v<b+.00001f?b:v;}
static void grains_reset(Ebb *s){
    for(uint32_t j=0;j<EBB_GRAIN_VOICES;j++)s->voices[j].len=0;
    s->grain_wait=0;
}
static uint32_t grain_rand(Ebb *s){
    uint32_t x=s->grain_rng;
    x^=x<<13;x^=x>>17;x^=x<<5;
    return s->grain_rng=x;
}
static float unipolar(Ebb *s){return (grain_rand(s)>>8)*(1.f/16777216.f);}
static void grain_spawn(Ebb *s,const EbbControl *c,float rate){
    uint32_t i;
    for(i=0;i<EBB_GRAIN_VOICES;i++)if(!s->voices[i].len)break;
    if(i==EBB_GRAIN_VOICES)return;
    const float z=norm(c->grain_size),n=(float)s->length;
    uint32_t len=882u+(uint32_t)(z*z*12348.f); /* 20..300 ms at audio rate */
    float position=norm(c->grain_position)*(n-1.f);
    float scatter=(unipolar(s)*2.f-1.f)*norm(c->grain_scatter)*.5f*n;
    EbbGrain *v=&s->voices[i];
    v->at=wrap(position+scatter,n);
    v->len=len;v->age=0;v->rate=rate;v->inv_len=1.f/(float)(len-1u);
    v->pan=(unipolar(s)*2.f-1.f)*norm(c->grain_spread);
    uint32_t overlap=2u+(uint32_t)(norm(c->grain_density)*4.f);
    s->grain_wait=len/overlap;
}
static void grain_render(Ebb *s,const EbbControl *c,float rate,float out[2]){
    out[0]=out[1]=0.f;
    if(!s->held||!s->length)return;
    if(!s->grain_wait && c->grain_mix)grain_spawn(s,c,rate);
    if(s->grain_wait)s->grain_wait--;
    float weights=0.f;
    for(uint32_t j=0;j<EBB_GRAIN_VOICES;j++){
        EbbGrain *v=&s->voices[j];
        if(!v->len)continue;
        float t=(float)v->age*v->inv_len;
        /* Smooth zero-ended parabolic-squared window. */
        float w=4.f*t*(1.f-t);
        w*=w;
        uint32_t p=(uint32_t)v->at,k=ring_index(s,p);
        uint32_t k2=ring_index(s,inc(p,s->length));
        float f=v->at-(float)p;
        /* Taper the captured seam even during a very short repeating grain. */
        float edge=v->at<(float)s->length-v->at?v->at:(float)s->length-v->at;
        float taper=clip(edge/clip((float)s->length*.25f,1.f,32.f),0.f,1.f);
        float gl=1.f-clip(v->pan,0.f,1.f)*.75f,gr=1.f+clip(v->pan,-1.f,0.f)*.75f;
        out[0]+=w*taper*gl*lerp(uq(s->ring[k][0]),uq(s->ring[k2][0]),f);
        out[1]+=w*taper*gr*lerp(uq(s->ring[k][1]),uq(s->ring[k2][1]),f);
        weights+=w;
        v->at=wrap(v->at+v->rate,(float)s->length);
        if(++v->age>=v->len)v->len=0;
    }
    /* Prevent overlapping voices from boosting peak level or amplifying a
       window's near-zero edges. Preserve stereo correlation at spread=0. */
    float denom=weights>1.f?weights:1.f;
    out[0]=sane(out[0]/denom);out[1]=sane(out[1]/denom);
}
/* Original OCCEAN HEAT cubic/antiderivative, adapted for a unity-bounded
 * parallel drive. First-order ADAA reduces, but does not eliminate, aliases. */
static float sat(float x){float t=clip(x,-1.f,1.f);return t-t*t*t*(1.f/3.f);}
static float primitive(float x){
    float t=abs1(x);return t>1.f?(2.f/3.f)*t-.25f:.5f*t*t-t*t*t*t*(1.f/12.f);
}
static float drive_sample(float x,float old){
    float d=x-old;return abs1(d)<.001f?sat((x+old)*.5f):(primitive(x)-primitive(old))/d;
}
static float quantise(float x,uint32_t levels){
    float y=sane(x)*(float)levels;
    int32_t q=(int32_t)(y+(y<0.f?-.5f:.5f));
    if(q>=(int32_t)levels)q=(int32_t)levels-1;
    return (float)q/(float)levels;
}
static void colour(EbbColour *s,float x[2],float clock,float crush,float drive){
    /* Virtual rate (1..16x slower); fixed hardware audio rate. The low-pass
       tracks the virtual clock and reduces folding ahead of sample/hold. */
    if(clock==0.f&&crush==0.f&&drive==0.f){
        s->phase=0.f;
        for(uint32_t ch=0;ch<2;ch++)s->low[ch]=s->filter[ch]=s->held[ch]=s->prev[ch]=x[ch];
        return; /* exact original return when all colour controls are off */
    }
    float step=1.f/(1.f+15.f*clock*clock);
    float coeff=clip(2.f*step,0.f,1.f);
    float blend=clip(4.f*clock,0.f,1.f);
    s->phase+=step;
    uint32_t update=clock==0.f||s->phase>=1.f;
    if(update)s->phase=clock==0.f?0.f:s->phase-1.f;
    uint32_t levels=32768u>>((uint32_t)(crush*11.f+.5f));
    float crush_mix=clip(8.f*crush,0.f,1.f);
    float gain=1.f+7.f*drive;
    for(uint32_t ch=0;ch<2;ch++){
        s->low[ch]=lerp(s->low[ch],x[ch],coeff);
        s->filter[ch]=lerp(s->filter[ch],s->low[ch],coeff);
        if(update)s->held[ch]=s->filter[ch];
        float v=lerp(x[ch],s->held[ch],blend);
        if(crush>0.f)v=lerp(v,quantise(v,levels),crush_mix);
        float driven=v*gain;
        float shaped=drive>0.f?sane(1.5f*drive_sample(driven,s->prev[ch])):v;
        s->prev[ch]=driven;
        x[ch]=sane(lerp(v,shaped,drive));
    }
}
int ebb_init(Ebb *s){
    if(!s)return -1;
    memset(s,0,sizeof(*s));s->delay_time=4411.8f;s->grain_rng=0x9e3779b9u;
    if(oc_init(&s->space,OC_ETHER,EBB_RATE,s->space_memory,OC_ETHER_WORDS))return -1;
    s->space.wet=1.f; return 0;
}
static void events(Ebb *s,const EbbControl *c){
    if(c->clear!=s->seen_clear){
        s->seen_clear=c->clear;s->seen_capture=c->capture;
        s->held=s->valid=s->length=0;s->at=0.f;grains_reset(s);
        s->half=0;s->fp=0;memset(s->filter,0,sizeof(s->filter));return;
    }
    if(c->capture==s->seen_capture)return;
    s->seen_capture=c->capture;
    if(s->held){s->held=0;s->valid=0;grains_reset(s);s->half=0;s->fp=0;
        memset(s->filter,0,sizeof(s->filter));return;}
    if(s->valid<64u)return;
    uint32_t n=64u+(uint32_t)(norm(c->length)*(EBB_CAPTURE-64u));
    if(n>s->valid)n=s->valid;
    s->length=n;s->start=s->write>=n?s->write-n:s->write+EBB_CAPTURE-n;
    s->at=c->rate<=EBB_REVERSE_HALF?(float)(n-1u):0.f;s->held=1;grains_reset(s);
}
static uint32_t decimate(Ebb *s,const float x[2],float y[2]){
    static const float taps[8]={-.00165263f,.00539232f,.01140531f,-.02048394f,
        -.06076804f,.04069050f,.30026763f,.45029773f};
    for(uint32_t ch=0;ch<2;ch++)s->filter[ch][s->fp]=x[ch];
    s->fp=inc(s->fp,15u);
    if((s->half^=1u))return 0;
    for(uint32_t ch=0;ch<2;ch++){
        float *d=s->filter[ch],v=0.f;
        for(uint32_t j=0;j<7;j++)v+=taps[j]*(d[(s->fp+j)%15u]+d[(s->fp+14u-j)%15u]);
        y[ch]=v+taps[7]*d[(s->fp+7u)%15u];
    }
    return 1;
}
static float delayed(const Ebb *s,uint32_t ago,uint32_t ch){
    if(!ago||ago>s->dv)return 0.f;
    return uq(s->delay[(s->dw-ago)&(EBB_DELAY-1u)][ch]);
}
int ebb_process(Ebb *s,const EbbControl *c,const float *in,float *out,uint32_t frames){
    static const float rates[5]={-.5f,-.25f,.25f,.5f,1.f};
    if(!s||!c||!in||!out||!frames||frames>OC_BLOCK||s->space.mem!=s->space_memory)return -1;
    events(s,c);
    uint32_t rate=c->rate<=EBB_DOUBLE?c->rate:EBB_FORWARD;
    uint32_t mode=c->wet_mode<=EBB_WASH?c->wet_mode:EBB_ECHO;
    /* Overdub only while forward at unity and the granular reader is off. */
    uint32_t dub=s->held&&c->overdub&&rate==EBB_FORWARD&&!c->grain_mix;
    OcControl room={c->decay,700u,0u,700u,1023u,2u,0u,c->wet_hold!=0u};
    float route=norm(c->cross)*.65f;
    float delay_time=EBB_RATE*(.025f+.325f*norm(c->time));
    if(c->wet_hold&&!s->hold_seen)s->hold_delay=(uint32_t)(s->delay_time+.5f);
    s->hold_seen=c->wet_hold!=0u;
    if(s->hold_seen)delay_time=(float)s->hold_delay;
    for(uint32_t i=0;i<frames;i++){
        float dry[2]={sane(in[2*i]),sane(in[2*i+1])},loop[2]={0,0},record[2],down[2],feed[2],echo[2],wet[2],space[2];
        s->lm=approach(s->lm,norm(c->loop_mix));s->wm=approach(s->wm,norm(c->wet_mix));
        s->route=approach(s->route,route);
        s->freeze=approach(s->freeze,s->hold_seen?1.f:0.f);
        s->pitch_mix=approach(s->pitch_mix,mode==EBB_WASH?norm(c->pitch_mix):0.f);
        s->active=approach(s->active,s->held?1.f:0.f);
        s->wet_select=approach(s->wet_select,mode==EBB_ECHO?0.f:1.f);
        s->wash_select=approach(s->wash_select,mode==EBB_WASH?1.f:0.f);
        float old_gm=s->gm;
        s->gm=approach(s->gm,norm(c->grain_mix));
        s->clock=approach(s->clock,norm(c->clock));s->crush=approach(s->crush,norm(c->crush));
        s->drive=approach(s->drive,norm(c->drive));
        s->dub_gain=approach(s->dub_gain,dub&&s->gm==0.f?.30f:0.f);
        for(uint32_t ch=0;ch<2;ch++)record[ch]=lerp(dry[ch],s->last_wet[ch],s->route);
        uint32_t sampled=decimate(s,record,down);
        if(!s->held){
            /* On release/clear, retain the final read value only for the fade. */
            for(uint32_t ch=0;ch<2;ch++)loop[ch]=s->last_loop[ch];
            if(sampled){
                for(uint32_t ch=0;ch<2;ch++)s->ring[s->write][ch]=q16(down[ch]);
                s->write=inc(s->write,EBB_CAPTURE);if(s->valid<EBB_CAPTURE)s->valid++;
            }
        }else{
            uint32_t p=(uint32_t)s->at,k=ring_index(s,p),k2=ring_index(s,inc(p,s->length));
            float f=s->at-(float)p;
            /* Bounded raised-ish edge taper rather than a hard discontinuity. */
            float edge=s->at<(float)s->length-s->at?s->at:(float)s->length-s->at;
            float fade=clip(edge/32.f,0.f,1.f);
            for(uint32_t ch=0;ch<2;ch++){
                float a=uq(s->ring[k][ch]),b=uq(s->ring[k2][ch]);
                loop[ch]=lerp(a,b,f)*fade;
                if(dub&&sampled&&s->gm==0.f)s->ring[k][ch]=q16(lerp(a,down[ch],s->dub_gain));
            }
            s->at=wrap(s->at+rates[rate],(float)s->length);
            if(s->gm>0.f){
                float grains[2];grain_render(s,c,rates[rate],grains);
                for(uint32_t ch=0;ch<2;ch++)loop[ch]=lerp(loop[ch],grains[ch],s->gm);
            }else if(old_gm>0.f)grains_reset(s);
            for(uint32_t ch=0;ch<2;ch++)s->last_loop[ch]=loop[ch];
        }
        colour(&s->colour[0],loop,s->clock,s->crush,s->drive);
        s->delay_time=lerp(s->delay_time,delay_time,.002f);
        if(abs1(s->delay_time-delay_time)<.005f)s->delay_time=delay_time;
        uint32_t ago=(uint32_t)s->delay_time;
        float frac=s->delay_time-(float)ago;
        for(uint32_t ch=0;ch<2;ch++){
            feed[ch]=lerp(dry[ch],loop[ch],s->route*s->active);
            echo[ch]=lerp(delayed(s,ago,ch),delayed(s,ago+1u,ch),frac);
            s->delay_lp[ch]=lerp(s->delay_lp[ch],echo[ch],.3f);
        }
        /* A complementary two-head reader transposes the echo up an octave.
         * Each head decreases its delay by one sample per sample, giving
         * 2x read rate; triangular windows crossfade every 1024 samples.
         * Both heads share the existing delay ring; neither enters feedback. */
        float pitched[2]={echo[0],echo[1]};
        if(s->pitch_mix>0.f){
            uint32_t p=s->pitch_phase, q=(p+1024u)&2047u;
            uint32_t base=ago>EBB_DELAY-2049u?EBB_DELAY-2049u:ago;
            uint32_t a=base+2048u-p,b=base+2048u-q;
            float w=1.f-abs1((float)p*(1.f/1024.f)-1.f);
            for(uint32_t ch=0;ch<2;ch++)
                pitched[ch]=lerp(echo[ch],lerp(delayed(s,b,ch),delayed(s,a,ch),w),s->pitch_mix);
        }
        s->pitch_phase=(s->pitch_phase+1u)&2047u;
        float feedback=lerp(.15f+.79f*norm(c->decay),.9995f,s->freeze);
        for(uint32_t ch=0;ch<2;ch++){
            float fb=lerp(s->delay_lp[ch],s->delay_lp[ch^1u],s->route);
            /* Freeze: close input, fade out crossfeed and damping, retain
             * a fixed integral delay. Finite PCM16 and subunity gain mean
             * it slowly decays; never promise mathematically infinite hold. */
            fb=lerp(fb,echo[ch],s->freeze);
            s->delay[s->dw][ch]=q16((1.f-s->freeze)*feed[ch]+feedback*fb);
            space[ch]=lerp(feed[ch],pitched[ch],s->wash_select);
        }
        s->dw=(s->dw+1u)&(EBB_DELAY-1u);if(s->dv<EBB_DELAY)s->dv++;
        (void)oc_process(&s->space,&room,space,space,1u);
        for(uint32_t ch=0;ch<2;ch++){
            float washed=lerp(space[ch],pitched[ch],.45f*s->pitch_mix);
            wet[ch]=lerp(echo[ch],washed,s->wet_select);
        }
        colour(&s->colour[1],wet,s->clock,s->crush,s->drive);
        for(uint32_t ch=0;ch<2;ch++){
            s->last_wet[ch]=sane(wet[ch]);
            /* Dry remains present; independent returns with conservative headroom. */
            float lm=s->lm*s->active;
            out[2*i+ch]=sane((dry[ch]+lm*loop[ch]+s->wm*wet[ch])/(1.f+lm+s->wm));
        }
    }
    return 0;
}
