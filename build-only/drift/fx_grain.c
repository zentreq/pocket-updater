/* SPDX-License-Identifier: MIT */
#include "grain.h"

static float gr_clip(float x,float lo,float hi) { return x<lo?lo:x>hi?hi:x; }
static uint32_t gr_min(uint32_t a,uint32_t b) { return a<b?a:b; }
static uint32_t gr_rand(GrEngine *g) {
    uint32_t x=g->rng; if(!x) x=0x9e3779b9u;
    x^=x<<13; x^=x>>17; x^=x<<5; return g->rng=x;
}
static void gr_reset(GrEngine *g) {
    uint32_t i; g->valid=0; g->wait=0;
    for(i=0;i<GR_VOICES;i++) g->voice[i].len=0;
#if GR_CAPTURE_DIV == 2u
    for(i=0;i<15u*GR_CHANNELS;i++) g->decim[i]=0.f;
    g->decim_pos=g->decim_phase=0;
#endif
}
/* Caller owns zero-initialized state. Clear invalidates history in O(voices), not O(buffer). */
void gr_init(GrEngine *g) { g->rng=0x13579bdu; gr_reset(g); }
static int gr_available(const GrEngine *g,uint32_t at) {
    uint32_t ago=g->write-at; return ago && ago<=g->valid;
}
static float gr_read(const GrEngine *g,uint32_t at,float frac,uint32_t ch) {
    if(!gr_available(g,at)) return 0.f;
    float a=(float)g->ring[(at&GR_MASK)*GR_CHANNELS+ch];
    float b=gr_available(g,at+1u)?(float)g->ring[((at+1u)&GR_MASK)*GR_CHANNELS+ch]:a;
    return (a+(b-a)*frac)*(1.f/32768.f);
}
static void gr_spawn(GrEngine *g,const GrControl *c) {
    uint32_t i, n, margin, span, ago, scatter, r;
    float p=(float)c->pitch*(1.f/1023.f), rate=p<.5f?.5f+p:2.f*p;
    /* Center is unity, endpoints half/double. Mode-specific rate and direction. */
    n=882u+(c->size*c->size/1023u)*7938u/1023u;
    if(c->mode==2u) rate*=2.f;
    if(c->mode==4u) n=gr_min(n,2205u);
    if(c->mode==5u) n=gr_min(n*2u,13230u);
    if(c->mode==8u) rate*=.5f;
    if(c->mode==1u || (c->mode==7u && (g->serial&1u))) rate=-rate;
    /* Reserve space for the complete read trajectory AND incoming writes. */
    rate*=1.f/(float)GR_CAPTURE_DIV;
#ifdef GR_LIMIT_TRAJECTORY
    /* Small combined-effect ring: shorten a requested grain if its full read
     * trajectory plus live writes would never fit even in a full buffer. */
    float movement=(rate<0.f?-rate:rate)+1.f/(float)GR_CAPTURE_DIV;
    uint32_t max_n=(uint32_t)((float)(GR_N/2u-8u)/movement);
    n=gr_min(n,max_n);
    if(n<2u)return;
#endif
    margin=(uint32_t)((rate<0.f?-rate:rate)*(float)n)+(n+GR_CAPTURE_DIV-1u)/GR_CAPTURE_DIV+4u;
    if(g->valid<=2u*margin) return;
    for(i=0;i<GR_VOICES;i++) if(!g->voice[i].len) break;
    if(i==GR_VOICES) return;
    span=g->valid-2u*margin;
    ago=margin+(span*c->position)/1023u;
    scatter=(c->mode==3u || c->mode==4u)?0u:span/(c->mode==6u?2u:8u);
    r=gr_rand(g);
    if(scatter) {
        int32_t a=(int32_t)ago+(int32_t)(r%(2u*scatter+1u))-(int32_t)scatter;
        ago=(uint32_t)(a<(int32_t)margin?(int32_t)margin:a>(int32_t)(margin+span)?(int32_t)(margin+span):a);
    }
    GrVoice *v=&g->voice[i];
    v->at=g->write-ago; v->frac=0.f; v->age=0; v->len=n; v->rate=rate; v->inv_len=1.f/(float)(n-1u);
    v->pan=(c->mode==3u)?0.f:((float)(gr_rand(g)&1023u)*(2.f/1023.f)-1.f)*.85f;
    g->serial++;
    g->wait=n/(1u+(c->density*7u)/1023u);
    if(g->wait<64u) g->wait=64u;
}
static int32_t gr_pcm24(float x) { return (int32_t)(gr_clip(x,-1.f,8388607.f/8388608.f)*8388608.f); }
/* Half-rate capture uses a 15-tap Hamming-windowed lowpass, cutoff 0.45 Nyquist.
 * It attenuates out-of-band audio before decimation; interpolation remains linear. */
static void gr_capture(GrEngine *g,int32_t il,int32_t ir) {
#if GR_CAPTURE_DIV == 2u
    static const float taps[8]={-.00165263f,.00539232f,.01140531f,-.02048394f,-.06076804f,.04069050f,.30026763f,.45029773f};
#if GR_CHANNELS == 2u
    g->decim[g->decim_pos]=(float)il*(1.f/8388608.f);
    g->decim[15u+g->decim_pos]=(float)ir*(1.f/8388608.f);
#else
    g->decim[g->decim_pos]=(float)(il+ir)*(1.f/16777216.f);
#endif
    if(++g->decim_pos==15u) g->decim_pos=0;
    if((g->decim_phase^=1u)) return;
    for(uint32_t ch=0;ch<GR_CHANNELS;ch++){
        float *d=g->decim+15u*ch,y=0.f;
        for(uint32_t j=0;j<7u;j++) y+=taps[j]*(d[(g->decim_pos+j)%15u]+d[(g->decim_pos+14u-j)%15u]);
        y+=taps[7]*d[(g->decim_pos+7u)%15u];
        g->ring[(g->write&GR_MASK)*GR_CHANNELS+ch]=(int16_t)(gr_clip(y,-1.f,32767.f/32768.f)*32768.f);
    }
#else
#if GR_CHANNELS == 2u
    g->ring[(g->write&GR_MASK)*2u]=(int16_t)(il/256);
    g->ring[(g->write&GR_MASK)*2u+1u]=(int16_t)(ir/256);
#else
    g->ring[g->write&GR_MASK]=(int16_t)((il+ir)/512);
#endif
#endif
    g->write++; if(g->valid<GR_N) g->valid++;
}
/* Signed 24-bit samples in int32, interleaved stereo. Call from audio context only. */
void gr_process(GrEngine *g,const GrControl *c,const int32_t *in,int32_t *out,uint32_t frames,uint32_t mono) {
    uint32_t i,j;
    if(!g||!c||!in||!out)return;
    GrControl bounded=*c;
    bounded.position=gr_min(bounded.position,1023u);bounded.size=gr_min(bounded.size,1023u);
    bounded.pitch=gr_min(bounded.pitch,1023u);bounded.density=gr_min(bounded.density,1023u);
    bounded.mix=gr_min(bounded.mix,1023u);bounded.mode=gr_min(bounded.mode,8u);
    c=&bounded;
    if(c->clear!=g->seen_clear) { gr_reset(g); g->seen_clear=c->clear; }
    float target=c->bypass?0.f:(float)c->mix*(1.f/1023.f);
    for(i=0;i<frames;i++) {
        int32_t il=in[2u*i], ir=mono?il:in[2u*i+1u];
        if(il>8388607)il=8388607;else if(il< -8388608)il=-8388608;
        if(ir>8388607)ir=8388607;else if(ir< -8388608)ir=-8388608;
        float l=(float)il*(1.f/8388608.f), r=(float)ir*(1.f/8388608.f);
        if(!c->freeze) gr_capture(g,il,ir);
        if(g->wait) g->wait--; else { gr_spawn(g,c); if(!g->wait) g->wait=64u; }
        float wl=0.f,wr=0.f,sum=0.f;
        for(j=0;j<GR_VOICES;j++) {
            GrVoice *v=&g->voice[j]; if(!v->len) continue;
            float t=(float)v->age*v->inv_len, w=4.f*t*(1.f-t);
#if GR_CHANNELS == 2u
            float xl=gr_read(g,v->at,v->frac,0)*w,xr=gr_read(g,v->at,v->frac,1)*w;
            wl+=xl*(v->pan>0.f?1.f-v->pan:1.f);
            wr+=xr*(v->pan<0.f?1.f+v->pan:1.f);
#else
            float x=gr_read(g,v->at,v->frac,0)*w;
            wl+=x*(.5f-.5f*v->pan); wr+=x*(.5f+.5f*v->pan);
#endif
            sum+=w;
            float f=v->frac+v->rate; int32_t d=(int32_t)f;
            if(f<(float)d) d--;
            v->at+=(uint32_t)d; v->frac=f-(float)d;
            if(++v->age>=v->len) v->len=0;
        }
        float norm=sum>1.f?1.f/sum:1.f;
        g->wet+=(target-g->wet)*.004f;
        out[2u*i]=gr_pcm24(l*(1.f-g->wet)+wl*norm*g->wet);
        out[2u*i+1u]=gr_pcm24(r*(1.f-g->wet)+wr*norm*g->wet);
    }
}
