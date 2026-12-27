/* SPDX-License-Identifier: MIT */
#include "occean.h"
static float clip(float x,float lo,float hi) { return x<lo?lo:x>hi?hi:x; }
static float clean(float x) { return x==x?clip(x,-1.f,1.f):0.f; }
static float absf(float x) { return x<0.f?-x:x; }
static float maxf(float a,float b) { return a>b?a:b; }
static float unit(uint32_t x) { return (float)(x>1023u?1023u:x)*(1.f/1023.f); }
uint32_t oc_words(uint32_t p) {
    return p==OC_ETHER?OC_ETHER_WORDS:p==OC_TAPE?OC_TAPE_WORDS:p==OC_PRISM?OC_PRISM_WORDS:0u;
}
int oc_init(OcState *s,uint32_t profile,uint32_t rate,float *mem,uint32_t words) {
    uint32_t n=oc_words(profile), i;
    static const uint32_t lengths[4]={1423u,1867u,2657u,3659u};
    if(!s || profile>=OC_PROFILE_COUNT || rate<32000u || rate>48000u || words<n || (n && !mem)) return -1;
    *s=(OcState){0}; s->profile=profile; s->rate=rate; s->mem=mem; s->words=n;
    for(i=0;i<n;i++) mem[i]=0.f;
    for(i=0;i<4;i++) s->len[i]=lengths[i]*rate/44118u;
    for(i=0;i<5;i++) s->p[i]=.5f;
    s->tap=(float)rate*.18f;
    return 0;
}
/* Continuous cubic soft clip and its exact antiderivative. First-order ADAA
 * reduces aliasing of this static nonlinearity; not a brickwall anti-aliaser. */
static float sat(float x) { float t=clip(x,-1.f,1.f); return t-t*t*t*(1.f/3.f); }
static float primitive(float x) { float t=absf(x); return t>1.f? (2.f/3.f)*t-.25f : .5f*t*t-t*t*t*t*(1.f/12.f); }
static float adaa(float x,float old) { float d=x-old; return absf(d)<.001f?sat((x+old)*.5f):(primitive(x)-primitive(old))/d; }
static void heat(OcState *s,uint32_t mode,uint32_t hold,float l,float r,float *wl,float *wr) {
    float a=s->p[0], b=s->p[1], c=s->p[2], d=s->p[3];
    float input[2]={l,r}, *dst[2]={wl,wr};
    float pre=.25f+1.75f*a, peak=maxf(absf(l),absf(r))*pre;
    float atk=1.f/(1.f+(float)s->rate*(mode==2u?.001f:.008f));
    float rel=1.f/(1.f+(float)s->rate*(mode==3u?.4f:.09f));
    s->env+=(peak-s->env)*(peak>s->env?atk:rel);
    float threshold=.95f-.8f*b, ratio=1.f+b*(mode==4u?19.f:7.f);
    float gain=s->env>threshold?(threshold+(s->env-threshold)/ratio)/s->env:1.f;
    if(mode==8u) gain=1.f;
    float drive=1.f+c*(mode==5u?12.f:5.f)+(hold?1.f:0.f), bias=mode==1u?.22f:mode==6u?-.18f:0.f;
    for(uint32_t j=0;j<2;j++) {
        float x=input[j]*pre*gain*drive+bias;
        float y=adaa(x,s->prev[j]); s->prev[j]=x;
        float dc=y-s->dc_in[j]+.997f*s->dc[j]; s->dc_in[j]=y; s->dc[j]=dc;
        s->z[j]+=(.02f+.85f*d)*(dc-s->z[j]);
        *dst[j]=clean((mode==7u?dc-s->z[j]*.5f:s->z[j])*(1.f+b*.45f));
    }
}
/* Ring reads use integer cursor + fractional backwards distance; no large float cursor. */
static float readtap(const float *m,uint32_t cursor,uint32_t mask,float delay) {
    uint32_t d=(uint32_t)delay; float f=delay-(float)d;
    float x=m[(cursor-d)&mask], y=m[(cursor-d-1u)&mask]; return x+(y-x)*f;
}
static void ether(OcState *s,uint32_t mode,uint32_t hold,float l,float r,float *wl,float *wr) {
    float y[4], v[4], h[4], *pd=s->mem+16384u;
    uint32_t k=s->cursor&4095u;
    uint32_t pre=(uint32_t)(s->p[2]*(float)s->rate*.08f);
    float il=pre?pd[(k-pre)&4095u]:l, ir=pre?pd[4096u+((k-pre)&4095u)]:r;
    pd[k]=l; pd[4096u+k]=r; s->cursor++;
    float g=.35f+.62f*s->p[0], tone=.03f+.75f*s->p[1];
    if(mode==0u) g*=.82f; else if(mode==1u) g*=.93f;
    if(mode==3u) tone*=.3f;
    if(mode==4u) tone=.85f;
    if(mode==7u) g=.985f;
    if(mode==8u || hold) { g=.999f; tone=1.f; il=ir=0.f; }
    for(uint32_t j=0;j<4;j++) { y[j]=s->mem[j*4096u+s->pos[j]]; s->damp[j]+=tone*(y[j]-s->damp[j]); v[j]=s->damp[j]; }
    h[0]=.5f*(v[0]+v[1]+v[2]+v[3]); h[1]=.5f*(v[0]-v[1]+v[2]-v[3]);
    h[2]=.5f*(v[0]+v[1]-v[2]-v[3]); h[3]=.5f*(v[0]-v[1]-v[2]+v[3]);
    float inject[4]={il*.3f,ir*.3f,-il*.3f,-ir*.3f};
    for(uint32_t j=0;j<4;j++) { s->mem[j*4096u+s->pos[j]]=clip(inject[j]+g*h[j],-1.f,1.f); if(++s->pos[j]>=s->len[j]) s->pos[j]=0; }
    float a=.5f*(y[0]+y[1]-y[2]-y[3]), b=.5f*(y[0]-y[1]-y[2]+y[3]);
    float mid=.5f*(a+b), side=.5f*(a-b)*s->p[3]*(mode==5u?2.f:mode==6u?.25f:1.5f);
    *wl=clean(mid+side); *wr=clean(mid-side);
}
static float triangle(float p) { return 1.f-4.f*absf(p-.5f); }
static void step_phase(OcState *s,float hz,uint32_t hold) { if(!hold) { s->phase+=hz/(float)s->rate; if(s->phase>=1.f) s->phase-=1.f; } }
static void tape(OcState *s,uint32_t mode,uint32_t hold,float l,float r,float *wl,float *wr) {
    uint32_t k=s->cursor&32767u; float *ml=s->mem,*mr=ml+32768u;
    step_phase(s,.25f+1.5f*s->p[2],hold);
    float target=clip((.02f+.68f*s->p[0])*(float)s->rate,2.f,32760.f);
    s->tap+=(target-s->tap)*.0005f;
    float wob=triangle(s->phase)*s->p[2]*30.f;
    float dl=clip(s->tap+wob,2.f,32760.f), dr=clip(s->tap-wob,2.f,32760.f);
    if(mode==3u || mode==4u) dr*=mode==3u?.75f:.667f;
    float a=readtap(ml,k,32767u,dl), b=readtap(mr,k,32767u,dr);
    if(mode==2u) a=b=.5f*(a+b);
    if(mode==5u) { a=.65f*a+.35f*readtap(ml,k,32767u,dl*.5f); b=.65f*b+.35f*readtap(mr,k,32767u,dr*.5f); }
    float tone=.04f+.9f*s->p[3]; if(mode==6u) tone*=.3f;
    s->z[0]+=tone*(a-s->z[0]); s->z[1]+=tone*(b-s->z[1]);
    float fb=hold?.999f:.93f*s->p[1]; if(mode==7u && !hold) fb*=.45f;
    float x=mode==1u?s->z[1]:s->z[0], y=mode==1u?s->z[0]:s->z[1];
    if(mode==8u) { x=.5f*(s->z[0]+s->z[1]); y=x; }
    ml[k]=clip((hold?0.f:l)+fb*x,-1.f,1.f); mr[k]=clip((hold?0.f:r)+fb*y,-1.f,1.f); s->cursor++;
    *wl=a; *wr=b;
}
static void prism(OcState *s,uint32_t mode,uint32_t hold,float l,float r,float *wl,float *wr) {
    uint32_t k=s->cursor&4095u; float *ml=s->mem,*mr=ml+4096u;
    step_phase(s,.08f+7.f*s->p[0]*s->p[0],hold);
    float pr=s->phase+.5f*s->p[3]; if(pr>=1.f) pr-=1.f;
    float a=triangle(s->phase), b=triangle(pr), depth=s->p[1], fb=.75f*s->p[2];
    float base=mode==1u?2.f:mode==7u?50.f:mode==8u?1000.f:300.f;
    float excursion=mode==1u?100.f:mode==7u?220.f:mode==8u?500.f:450.f;
    float dl=base+excursion*depth*(.5f+.5f*a), dr=base+excursion*depth*(.5f+.5f*b);
    float x=readtap(ml,k,4095u,dl), y=readtap(mr,k,4095u,dr);
    ml[k]=clip(l+((mode==1u || mode==7u)?fb*x:0.f),-1.f,1.f);
    mr[k]=clip(r+((mode==1u || mode==7u)?fb*y:0.f),-1.f,1.f); s->cursor++;
    switch(mode) {
    case 0: *wl=.5f*(l+x); *wr=.5f*(r+y); break;
    case 1: case 7: *wl=.6f*l+.4f*x; *wr=.6f*r+.4f*y; break;
    case 2: *wl=x; *wr=y; break;
    case 3: *wl=.5f*x+.5f*readtap(ml,k,4095u,dl+400.f); *wr=.5f*y+.5f*readtap(mr,k,4095u,dr+400.f); break;
    case 4: *wl=l*(1.f-depth*(.5f+.5f*a)); *wr=r*(1.f-depth*(.5f+.5f*a)); break;
    case 5: *wl=l*(1.f-depth*(.5f+.5f*a)); *wr=r*(1.f-depth*(.5f-.5f*a)); break;
    case 6: *wl=x*(1.f-depth*(.5f+.5f*a)); *wr=y*(1.f-depth*(.5f-.5f*b)); break;
    default: *wl=.55f*l+.45f*x; *wr=.55f*r+.45f*y; break;
    }
}
static void utility(OcState *s,uint32_t mode,uint32_t hold,float l,float r,float *wl,float *wr) {
    float mid=.5f*(l+r), side=.5f*(l-r)*s->p[1]*2.f;
    float a=mid+side,b=mid-side;
    switch(mode) { case 1:a=b=mid;break; case 2:a=mid;b=side;break; case 3:a=side;b=-side;break;
    case 4:a=r;b=l;break;case 5:a=b=l;break;case 6:a=b=r;break;case 7:b=-b;break;default:break; }
    float peak=maxf(absf(l),absf(r)); s->env+=(peak-s->env)*(peak>s->env?.05f:.001f);
    float gate=s->p[3]*.12f, g=gate>0.f?clip(s->env/gate,0.f,1.f):1.f;
    float trim=.25f+1.75f*s->p[0];
    s->z[0]+=.025f*(a-s->z[0]);s->z[1]+=.025f*(b-s->z[1]);
    float tone=2.f*s->p[2]-1.f; if(mode==8u) tone=0.f;
    *wl=hold?0.f:clean((a+tone*(a-2.f*s->z[0])*.5f)*trim*g);
    *wr=hold?0.f:clean((b+tone*(b-2.f*s->z[1])*.5f)*trim*g);
}
int oc_process(OcState *s,const OcControl *c,const float *in,float *out,uint32_t frames) {
    if(!s || !c || !in || !out || frames>OC_BLOCK || s->profile>=OC_PROFILE_COUNT || !s->rate || s->words!=oc_words(s->profile)) return -1;
    float target[5]={unit(c->a),unit(c->b),unit(c->c),unit(c->d),unit(c->mix)};
    uint32_t mode=c->mode>8u?8u:c->mode;
    float mix=c->bypass?0.f:target[4];
    for(uint32_t i=0;i<frames;i++) {
        float l=clean(in[2*i]),r=clean(in[2*i+1]),wl=0.f,wr=0.f;
        for(uint32_t j=0;j<5;j++) s->p[j]+=(target[j]-s->p[j])*.004f;
        s->wet+=(mix-s->wet)*.004f; if(absf(mix-s->wet)<.00001f) s->wet=mix;
        switch(s->profile) {
        case OC_HEAT:heat(s,mode,c->hold,l,r,&wl,&wr);break;
        case OC_ETHER:ether(s,mode,c->hold,l,r,&wl,&wr);break;
        case OC_TAPE:tape(s,mode,c->hold,l,r,&wl,&wr);break;
        case OC_PRISM:prism(s,mode,c->hold,l,r,&wl,&wr);break;
        default:utility(s,mode,c->hold,l,r,&wl,&wr);break;
        }
        out[2*i]=clean(l*(1.f-s->wet)+wl*s->wet); out[2*i+1]=clean(r*(1.f-s->wet)+wr*s->wet);
    }
    return 0;
}
