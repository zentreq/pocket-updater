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
    const uint32_t begin=s->rhythm_mode?s->slice_begin:0u;
    const uint32_t span=s->rhythm_mode?s->slice_span:s->length;
    const float z=norm(c->grain_size),n=(float)span;
    uint32_t len=882u+(uint32_t)(z*z*12348.f); /* 20..300 ms at audio rate */
    float position=norm(c->grain_position)*(n-1.f);
    float scatter=(unipolar(s)*2.f-1.f)*norm(c->grain_scatter)*.5f*n;
    EbbGrain *v=&s->voices[i];
    v->at=wrap(position+scatter,n);v->begin=begin;v->span=span;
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
        uint32_t p=(uint32_t)v->at,k=ring_index(s,v->begin+p);
        uint32_t k2=ring_index(s,v->begin+inc(p,v->span));
        float f=v->at-(float)p;
        /* Taper the captured seam even during a very short repeating grain. */
        float edge=v->at<(float)v->span-v->at?v->at:(float)v->span-v->at;
        float taper=clip(edge/clip((float)v->span*.25f,1.f,32.f),0.f,1.f);
        float gl=1.f-clip(v->pan,0.f,1.f)*.75f,gr=1.f+clip(v->pan,-1.f,0.f)*.75f;
        out[0]+=w*taper*gl*lerp(uq(s->ring[k][0]),uq(s->ring[k2][0]),f);
        out[1]+=w*taper*gr*lerp(uq(s->ring[k][1]),uq(s->ring[k2][1]),f);
        weights+=w;
        v->at=wrap(v->at+v->rate,(float)v->span);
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
    s->space.wet=1.f;s->rhythm_gate=1.f; return 0;
}
/* Equal divisions of the captured window, triggered by an independent
 * sample-counted sixteenth-note clock or by the live input envelope.
 * This is not a beat detector, clocked resampler, or automatic transient
 * segmentation of the recorded phrase. No extra sample buffer or scan. */
static void rhythm_reset(Ebb *s){
    s->rhythm_mode=s->rhythm_count=s->rhythm_step=s->rhythm_phase=0u;
    s->slice=s->slice_begin=s->slice_span=s->slice_fade=0u;
    s->rhythm_open=1u;s->rhythm_gate=1.f;
    s->reaction_phase=s->reaction_cooldown=0u;s->reaction_armed=1u;
    s->onset_fast=s->onset_slow=0.f;
}
static uint32_t slice_count(uint32_t n){
    return n>=16u?16u:n>=8u?8u:n>=4u?4u:2u;
}
static void slice_select(Ebb *s,uint32_t index,float rate){
    s->slice=index&(s->rhythm_count-1u);
    s->slice_begin=s->length*s->slice/s->rhythm_count;
    s->slice_span=s->length*(s->slice+1u)/s->rhythm_count-s->slice_begin;
    s->slice_at=rate<0.f?(float)(s->slice_span-1u):0.f;
    s->slice_previous[0]=s->last_loop[0];s->slice_previous[1]=s->last_loop[1];
    s->slice_fade=96u;
}
static void grid_step(Ebb *s,float rate){
    static const uint8_t order[16]={0,5,2,7,1,6,3,4,8,13,10,15,9,14,11,12};
    uint32_t step=s->rhythm_step,index=step,mask=0xffffu;
    if(s->rhythm_mode==EBB_SYNC)mask=0xb6d5u; /* accents + rests */
    if(s->rhythm_mode==EBB_STUTTER){index=(step/4u)*(s->rhythm_count>=4u?s->rhythm_count/4u:1u);mask=0x7777u;}
    if(s->rhythm_mode==EBB_SCATTER){index=order[step];mask=0xededU;}
    s->rhythm_open=(mask>>step)&1u;
    slice_select(s,index,rate);
}
/* Called once per audio frame only for an active held-loop rhythm.
 * One input onset per refractory window; envelope is dry only, so
 * feedback/cross cannot self-trigger. Clock phase is never reset by onsets. */
static void rhythm_tick(Ebb *s,const EbbControl *c,const float dry[2],float rate,uint32_t bpm){
    const uint32_t mode=c->rhythm_pattern<=EBB_REACTIVE?c->rhythm_pattern:EBB_FREE;
    const uint32_t count=slice_count(c->rhythm_slices);
    if(mode!=s->rhythm_mode||(mode&&count!=s->rhythm_count)){
        s->rhythm_mode=mode;s->rhythm_count=count;
        s->rhythm_step=s->rhythm_phase=s->reaction_phase=0u;
        s->reaction_cooldown=0u;s->reaction_armed=1u;
        s->onset_fast=s->onset_slow=abs1(dry[0])>abs1(dry[1])?abs1(dry[0]):abs1(dry[1]);
        if(mode){
            if(mode==EBB_REACTIVE){s->rhythm_open=1u;slice_select(s,0u,rate);}
            else grid_step(s,rate);
        }else{
            s->rhythm_open=1u;
            s->slice_previous[0]=s->last_loop[0];s->slice_previous[1]=s->last_loop[1];s->slice_fade=96u;
        }
    }
    if(!mode)return;
    s->rhythm_phase+=bpm;
    if(s->rhythm_phase>=EBB_STEP_TICKS){
        s->rhythm_phase-=EBB_STEP_TICKS;s->rhythm_step=(s->rhythm_step+1u)&15u;
        if(mode!=EBB_REACTIVE)grid_step(s,rate);
    }
    if(mode==EBB_REACTIVE&&s->rhythm_open){
        s->reaction_phase+=bpm;
        if(s->reaction_phase>=EBB_STEP_TICKS)s->rhythm_open=0u;
    }
    if(!c->rhythm_react)return;
    float v=abs1(dry[0]),r=abs1(dry[1]);if(r>v)v=r;
    s->onset_fast=lerp(s->onset_fast,v,.04f);
    s->onset_slow=lerp(s->onset_slow,v,.00045f);
    float threshold=.10f-.085f*norm(c->rhythm_react);
    float novelty=s->onset_fast-s->onset_slow;
    if(s->reaction_cooldown)s->reaction_cooldown--;
    if(novelty<threshold*.45f)s->reaction_armed=1u;
    if(s->reaction_armed&&!s->reaction_cooldown&&novelty>threshold){
        s->reaction_armed=0u;s->reaction_cooldown=EBB_RATE*8u/100u;
        s->reaction_hits++;s->reaction_phase=0u;s->rhythm_open=1u;
        slice_select(s,s->slice+1u,rate);
    }
}
static void events(Ebb *s,const EbbControl *c){
    if(c->clear!=s->seen_clear){
        s->seen_clear=c->clear;s->seen_capture=c->capture;
        s->held=s->valid=s->length=0;s->at=0.f;grains_reset(s);rhythm_reset(s);
        s->half=0;s->fp=0;memset(s->filter,0,sizeof(s->filter));return;
    }
    if(c->capture==s->seen_capture)return;
    s->seen_capture=c->capture;
    if(s->held){s->held=0;s->valid=0;grains_reset(s);rhythm_reset(s);s->half=0;s->fp=0;
        memset(s->filter,0,sizeof(s->filter));return;}
    if(s->valid<64u)return;
    uint32_t n=64u+(uint32_t)(norm(c->length)*(EBB_CAPTURE-64u));
    if(n>s->valid)n=s->valid;
    s->length=n;s->start=s->write>=n?s->write-n:s->write+EBB_CAPTURE-n;
    s->at=c->rate<=EBB_REVERSE_HALF?(float)(n-1u):0.f;s->held=1;grains_reset(s);rhythm_reset(s);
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
    uint32_t speed=c->transport_q10?c->transport_q10:1024u;
    if(speed<256u)speed=256u;
    if(speed>2048u)speed=2048u;
    float read_rate=rates[rate]*(float)speed*(1.f/1024.f);
    uint32_t bpm=c->rhythm_bpm?c->rhythm_bpm:120u;
    if(bpm<45u)bpm=45u;
    if(bpm>240u)bpm=240u;
    /* Do not write while using shifted transport, grains, or slice readers. */
    uint32_t dub=s->held&&c->overdub&&rate==EBB_FORWARD&&!c->grain_mix&&
        speed==1024u&&!c->rhythm_pattern;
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
            if(c->rhythm_pattern||s->rhythm_mode)rhythm_tick(s,c,dry,read_rate,bpm);
            uint32_t begin=s->rhythm_mode?s->slice_begin:0u;
            uint32_t span=s->rhythm_mode?s->slice_span:s->length;
            float at=s->rhythm_mode?s->slice_at:s->at;
            uint32_t p=(uint32_t)at,k=ring_index(s,begin+p),k2=ring_index(s,begin+inc(p,span));
            float f=at-(float)p;
            /* Taper seams, including a 4-sample minimum slice. */
            float edge=at<(float)span-at?at:(float)span-at;
            float fade=clip(edge/(s->rhythm_mode?clip((float)span*.25f,1.f,32.f):32.f),0.f,1.f);
            for(uint32_t ch=0;ch<2;ch++){
                float a=uq(s->ring[k][ch]),b=uq(s->ring[k2][ch]);
                loop[ch]=lerp(a,b,f)*fade;
                if(dub&&sampled&&s->gm==0.f)s->ring[k][ch]=q16(lerp(a,down[ch],s->dub_gain));
            }
            s->at=wrap(s->at+read_rate,(float)s->length);
            if(s->rhythm_mode)s->slice_at=wrap(s->slice_at+read_rate,(float)span);
            if(s->gm>0.f){
                float grains[2];grain_render(s,c,read_rate,grains);
                for(uint32_t ch=0;ch<2;ch++)loop[ch]=lerp(loop[ch],grains[ch],s->gm);
            }else if(old_gm>0.f)grains_reset(s);
            if(s->rhythm_mode||s->rhythm_gate!=1.f){
                s->rhythm_gate=approach(s->rhythm_gate,s->rhythm_open?1.f:0.f);
                for(uint32_t ch=0;ch<2;ch++)loop[ch]*=s->rhythm_gate;
            }
            if(s->slice_fade){
                float mix=(float)s->slice_fade*(1.f/96.f);
                for(uint32_t ch=0;ch<2;ch++)loop[ch]=lerp(loop[ch],s->slice_previous[ch],mix);
                s->slice_fade--;
            }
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
