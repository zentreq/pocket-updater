/* SPDX-License-Identifier: MIT */
#include "fx_dual.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <stdlib.h>

#define N 16384u
typedef struct {
    uint32_t pre[4];
    int16_t delay[GP_ARENA_BYTES/sizeof(int16_t)];
    uint32_t middle[4];
    float rv[GP_ARENA_BYTES/sizeof(float)];
    uint32_t post[4];
} banks;
static banks a __attribute__((aligned(16))), b __attribute__((aligned(16)));
static gp_dual g, h;
static float x[2*N], y[2*N], d[2*N], r[2*N], par[2*N], ser[2*N], rev[2*N];
static uint32_t random_state = 1;

static void guards(banks *s)
{
    size_t i;
    for (i=0;i<4;i++) s->pre[i]=s->middle[i]=s->post[i]=0x1234abcdu;
}
static void check_guards(const banks *s)
{
    size_t i;
    for (i=0;i<4;i++) assert(s->pre[i]==0x1234abcdu && s->middle[i]==0x1234abcdu && s->post[i]==0x1234abcdu);
}
static void init(gp_dual *p, banks *s)
{
    guards(s);
    assert(gp_dual_init(p,s->delay,sizeof s->delay,s->rv,sizeof s->rv)==0);
}
static gp_dual_params params(enum gp_route route, unsigned enabled)
{
    gp_dual_params p=gp_dual_defaults();
    p.route=route; p.enabled=enabled; p.delay_samples=512.0f;
    p.delay_feedback=0.0f; p.delay_level=0.8f;
    p.reverb_feedback=0.72f; p.reverb_level=0.6f;
    return p;
}
static void render(float *out, enum gp_route route, unsigned enabled)
{
    gp_dual_params p=params(route,enabled);
    init(&g,&a);
    assert(!gp_dual_config(&g,&p));
    gp_dual_process(&g,x,out,N);
    check_guards(&a);
}
static float energy(const float *z, size_t start, size_t end)
{
    float s=0; size_t i;
    for(i=2*start;i<2*end;i++) s+=z[i]*z[i];
    return s;
}
static float diff(const float *z,const float *w,size_t n)
{
    float s=0; size_t i;
    for(i=0;i<n;i++) s+=fabsf(z[i]-w[i]);
    return s;
}

static void test_arena(void)
{
    unsigned char mem[100] __attribute__((aligned(16)));
    gp_arena ar;
    void *p;
    memset(mem,0x55,sizeof mem);
    assert(!gp_arena_init(&ar,mem+1,80));
    p=gp_arena_alloc(&ar,3,16);
    assert(p==mem+16 && ar.used==18 && ar.peak==18);
    assert(mem[16]==0 && mem[18]==0 && mem[19]==0x55);
    assert(!gp_arena_alloc(&ar,80,16) && ar.used==18);
    assert(!gp_arena_alloc(&ar,SIZE_MAX,16) && ar.used==18);
    assert(!gp_arena_alloc(&ar,1,3) && ar.used==18);
    p=gp_arena_alloc(&ar,62,1); assert(p==mem+19 && ar.used==80);
    assert(!gp_arena_alloc(&ar,1,1));
    gp_arena_clear(&ar);
    assert(ar.used==80 && mem[0]==0x55 && mem[81]==0x55);

    init(&g,&a);
    gp_dual_memory m=gp_dual_usage(&g);
    assert(m.delay_used==gp_dual_delay_bytes() && m.reverb_used==gp_dual_reverb_bytes());
    assert(m.delay_used<GP_ARENA_BYTES && m.reverb_used<GP_ARENA_BYTES);
    a.delay[0]=123; a.rv[0]=0.5f; gp_dual saved=g;
    assert(gp_dual_init(&g,a.delay,m.delay_used-1,a.rv,sizeof a.rv)<0);
    assert(gp_dual_init(&g,a.delay,sizeof a.delay,a.rv,m.reverb_used-1)<0);
    assert(gp_dual_init(&g,a.delay,sizeof a.delay,a.delay,sizeof a.delay)<0);
    assert(gp_dual_init(&g,(unsigned char*)a.delay+1,sizeof a.delay-1,a.rv,sizeof a.rv)<0);
    assert(a.delay[0]==123 && a.rv[0]==0.5f && memcmp(&g,&saved,sizeof g)==0);
    assert(!gp_dual_init(&h,b.delay,m.delay_used,b.rv,m.reverb_used));
    printf("arena: delay=%zu reverb=%zu state=%zu reserved=%zu\n",m.delay_used,m.reverb_used,m.graph_bytes,m.delay_reserved+m.reverb_reserved);
}
static void test_graph(void)
{
    size_t i, peak=0; float max=0;
    memset(x,0,sizeof x); x[0]=0.5f;
    render(y,GP_PARALLEL,0);
    assert(!memcmp(x,y,sizeof x));
    render(d,GP_DELAY_REVERB,GP_DELAY_ON);
    render(r,GP_REVERB_DELAY,GP_REVERB_ON);
    render(par,GP_PARALLEL,GP_BOTH_ON);
    render(ser,GP_DELAY_REVERB,GP_BOTH_ON);
    render(rev,GP_REVERB_DELAY,GP_BOTH_ON);
    for(i=0;i<2*N;i++) assert(fabsf(par[i]-(d[i]+r[i]-x[i]))<1e-6f);
    assert(diff(ser,par,2*N)>0.01f);
    /* Without delay saturation, linear serial effects can nearly commute;
     * PCM16 quantization makes the two routes distinct. Check both produce
     * the cascaded response, not an accidental dry or parallel branch. */
    assert(diff(rev,par,2*N)>0.01f);
    /* Independent engine cascades are a reference for exact route order. */
    gp_dual_params p=params(GP_PARALLEL,GP_REVERB_ON);
    init(&h,&b); assert(!gp_dual_config(&h,&p));
    gp_dual_process(&h,d,y,N);
    assert(diff(y,ser,2*N)<0.00001f);
    p=params(GP_PARALLEL,GP_DELAY_ON);
    init(&h,&b); assert(!gp_dual_config(&h,&p));
    gp_dual_process(&h,r,y,N);
    assert(diff(y,rev,2*N)<0.00001f);
    for(i=1;i<N;i++) {
        assert(d[2*i+1]==0.0f);
        if(fabsf(d[2*i])>max) { max=fabsf(d[2*i]); peak=i; }
    }
    assert(peak==2*512+30 && max>0.1f);
    assert(energy(r,1,1429)==0);
    assert(energy(r,1429,N)>0.001f);
    printf("routing: delay peak at %zu frames; both serial paths differ from parallel\n",peak);
}
static void test_stream(void)
{
    gp_dual_params p=params(GP_PARALLEL,GP_BOTH_ON);
    size_t i,at=0;
    p.delay_samples=512.75f; p.delay_feedback=0.7f; p.ping_pong=1;
    init(&g,&a); init(&h,&b);
    assert(!gp_dual_config(&g,&p) && !gp_dual_config(&h,&p));
    for(i=0;i<2*N;i++) {
        random_state=random_state*1664525u+1013904223u;
        x[i]=((float)(random_state>>16)-32768.0f)*(0.1f/32768.0f);
    }
    gp_dual_process(&g,x,y,N);
    memcpy(d,x,sizeof d);
    while(at<N) {
        size_t n=1+(at%129);
        if(n>N-at)n=N-at;
        gp_dual_process(&h,d+2*at,d+2*at,n);
        at+=n;
    }
    assert(!memcmp(y,d,sizeof y));
    assert(g.delay.phase==h.delay.phase && g.delay.pos==h.delay.pos);
    gp_dual_params bad=p; bad.delay_feedback=NAN;
    assert(gp_dual_config(&g,&bad)<0 && g.params.delay_feedback==p.delay_feedback);
    /* Snapshot one arena, clear the other and confirm the untouched history. */
    memcpy(b.rv,a.rv,sizeof a.rv);
    assert(!gp_dual_clear(&g,GP_DELAY_ON));
    assert(!memcmp(a.rv,b.rv,sizeof a.rv) && g.delay.pos==0);
    for(i=0;i<GP_DELAY_RING*2u;i++) assert(a.delay[i]==0);
    a.delay[0]=123;
    assert(!gp_dual_clear(&g,GP_REVERB_ON) && a.delay[0]==123);
    for(i=0;i<g.reverb_mem.used/sizeof(float);i++) assert(a.rv[i]==0.0f);
    check_guards(&a); check_guards(&b);
    puts("stream: odd blocks, in-place, invalid config, isolated clear");
}
static void test_resampler(void)
{
    size_t i; float max=0;
    gp_dual_params p=params(GP_PARALLEL,GP_DELAY_ON);
    p.delay_samples=64; p.delay_level=1;
    init(&g,&a); assert(!gp_dual_config(&g,&p));
    for(i=0;i<N;i++) x[2*i]=x[2*i+1]=0.2f;
    gp_dual_process(&g,x,y,N);
    assert(fabsf(y[2*(N-1)]-0.4f)<0.00005f);
    init(&g,&a); assert(!gp_dual_config(&g,&p));
    for(i=0;i<N;i++) x[2*i]=x[2*i+1]=(i&1)?-0.2f:0.2f;
    gp_dual_process(&g,x,y,N);
    for(i=1000;i<2*N;i++) {
        float e=fabsf(y[i]-x[i]); if(e>max) max=e;
    }
    assert(max<0.0001f);
    printf("halfband: DC gain correct; Nyquist residual %.7f\n",max);
}
static void test_pingpong(void)
{
    size_t i; float cross=0;
    gp_dual_params p=params(GP_PARALLEL,GP_DELAY_ON);
    p.ping_pong=1; p.delay_feedback=0.7f;
    init(&g,&a); assert(!gp_dual_config(&g,&p));
    memset(x,0,sizeof x); x[0]=0.5f;
    gp_dual_process(&g,x,y,N);
    for(i=0;i<1024;i++)assert(y[2*i+1]==0.0f);
    for(i=2048;i<2110;i++)cross+=fabsf(y[2*i+1]);
    assert(cross>0.1f);
    p.ping_pong=0;
    init(&g,&a); assert(!gp_dual_config(&g,&p));
    gp_dual_process(&g,x,y,N);
    for(i=0;i<N;i++)assert(y[2*i+1]==0.0f);
    puts("ping-pong: feedback crosses channels only when selected");
}
static void test_pcm_and_tails(void)
{
    int32_t pcm[8]={-8388608,8388607,8388606,-8388607,0,1,-1,1234567}, orig[8];
    float e1,e2; size_t i,j;
    init(&g,&a);
    memcpy(orig,pcm,sizeof pcm);
    gp_dual_process_pcm24(&g,pcm,pcm,4,0);
    assert(!memcmp(pcm,orig,sizeof pcm));
    gp_dual_process_pcm24(&g,pcm,pcm,4,1);
    for(i=0;i<4;i++) assert(pcm[i*2]==pcm[i*2+1]);
    gp_dual_params p=params(GP_PARALLEL,GP_BOTH_ON);
    p.delay_feedback=0.75f; p.ping_pong=1;
    init(&g,&a); assert(!gp_dual_config(&g,&p));
    memset(x,0,sizeof x); x[0]=0.5f;
    gp_dual_process(&g,x,y,N);
    e1=energy(y,1,N); memset(x,0,sizeof x);
    for(j=0;j<20;j++) gp_dual_process(&g,x,y,N);
    e2=energy(y,0,N);
    assert(e1>0.001f && e2<e1*0.0001f);
    /* Max-feedback stress, then toggle/route without resetting positions. */
    p.delay_feedback=0.95f; p.reverb_feedback=0.96f; p.enabled=GP_BOTH_ON;
    assert(!gp_dual_config(&g,&p));
    for(i=0;i<N;i++) x[2*i]=x[2*i+1]=(i&128)?-0.9f:0.9f;
    for(j=0;j<10;j++) {
        gp_dual_process(&g,x,y,N);
        for(i=0;i<2*N;i++) assert(isfinite(y[i]) && fabsf(y[i])<64.0f);
    }
    unsigned dp=g.delay.pos, rp=g.reverb.pos[0];
    p.enabled=0; p.route=GP_REVERB_DELAY;
    assert(!gp_dual_config(&g,&p) && g.delay.pos==dp && g.reverb.pos[0]==rp);
    gp_dual_process(&g,x,y,N);
    assert(!memcmp(x+2*(N-10),y+2*(N-10),20*sizeof(float)));
    check_guards(&a);
    puts("PCM24: exact dry/mono; tails decay; max-feedback finite; bypass/route retain state");
}
int main(void)
{
    test_arena(); test_graph(); test_stream(); test_resampler(); test_pingpong(); test_pcm_and_tails();
    puts("PASS: dual DSP tests");
    return 0;
}
