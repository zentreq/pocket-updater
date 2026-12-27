/* SPDX-License-Identifier: MIT */
#include <assert.h>
#include <stdio.h>
#include "../sdk/main.c"
int main(void)
{
    int32_t in[4]={-8388608,8388607,1,-1},out[4];
    unsigned i;
    for(i=0;i<GX_KNOBS;++i)gx_in.knob[i]=1023;
    gx_in.knob[GX_KNOB_SELECTOR]=0;
    app_init(); assert(ready);
    app_audio(in,out,2);
    for(i=0;i<4;i++)assert(in[i]==out[i]); /* dry boot at full scale */
    gx_in.switches=GX_SW_LEFT|GX_SW_RIGHT;
    gx_in.knob[GX_KNOB_SELECTOR]=8;
    app_poll(5);
    app_audio(in,out,2);
    assert(graph.params.enabled==GP_BOTH_ON && graph.params.route==GP_PARALLEL);
    assert(graph.params.delay_samples==GP_DELAY_RING-1u && graph.params.reverb_feedback<=0.96f);
    assert(app_command("A1",2)); assert(app_command("D",1));
    app_audio(in,out,2);
    assert(graph.params.enabled==GP_REVERB_ON && graph.params.route==GP_REVERB_DELAY);
    assert(app_command("K",1)); app_audio(in,out,2); assert(graph.params.route==GP_PARALLEL);
    assert(!app_command("A9",2)); assert(!app_command("",0));
    assert(dsp_max==100 && dsp_calls>0 && dsp_case_max[GP_PARALLEL*4+GP_BOTH_ON]==100);
    gp_irq_max=1234; gp_irq_late=2; gp_irq_blocks=10;
    assert(app_command("M",1));
    assert(app_command("P",1)); assert(!dsp_calls && !gp_irq_max && !gp_irq_late && !gp_irq_blocks);
    app_audio(in,out,2); assert(dsp_calls==1 && dsp_max==100);
    app_status();
    puts("PASS: SDK adapter dry boot, toggles, route, max knobs, command handoff");
    return 0;
}
