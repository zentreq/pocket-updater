/* SPDX-License-Identifier: MIT */
/* Desktop test double for the supplied SDK's application interface. */
#include <stdint.h>
#define RING_PUBLISH() __asm__ volatile("" ::: "memory")
enum {GX_KNOB_LEFT_BOTTOM,GX_KNOB_LEFT_TOP,GX_KNOB_RIGHT_BOTTOM,GX_KNOB_RIGHT_TOP,
      GX_KNOB_SELECTOR,GX_KNOB_MIDDLE_BOTTOM,GX_KNOBS};
enum {GX_SW_LEFT=1,GX_SW_RIGHT=2};
static struct { uint16_t knob[GX_KNOBS]; uint8_t switches; } gx_in;
static int mono;
static int gx_mono_input(void){return mono;}
static uint32_t gx_knob_steady(uint32_t *held,uint32_t raw){return *held=raw;}
static uint32_t gx_selector_position(uint32_t raw,uint32_t prev){(void)prev;return raw;}
static void gx_led(int red,int green){(void)red;(void)green;}
static void gx_midi_cc(uint32_t cc,uint32_t v){(void)cc;(void)v;}
static void gx_putd(const char *s,uint32_t v){(void)s;(void)v;}
static void gx_puts(const char *s){(void)s;}

#define BLOCK_TICKS 69631u
static volatile uint32_t gp_irq_max,gp_irq_deadline,gp_irq_blocks,gp_irq_late;
static uint32_t simulated_tick;
static uint32_t fm1_ticks(void){simulated_tick+=100;return simulated_tick;}
static uint32_t irq_save(void){return 0;}
static void irq_restore(uint32_t f){(void)f;}
