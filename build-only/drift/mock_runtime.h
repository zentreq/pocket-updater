/* SPDX-License-Identifier: MIT */
#include <stdint.h>
enum { GX_KNOB_LEFT_BOTTOM,GX_KNOB_LEFT_TOP,GX_KNOB_RIGHT_BOTTOM,GX_KNOB_RIGHT_TOP,GX_KNOB_SELECTOR,GX_KNOB_MIDDLE_BOTTOM,GX_KNOBS };
enum { GX_SW_LEFT=1,GX_SW_RIGHT=2 };
static struct { uint16_t knob[GX_KNOBS];uint8_t switches; } gx_in;
static uint32_t red,green,mono;
static void gx_led(int a,int b){red=(uint32_t)a;green=(uint32_t)b;}
static int gx_mono_input(void){return (int)mono;}
static uint32_t gx_knob_steady(uint32_t *held,uint32_t raw){return *held=raw;}
static uint32_t gx_selector_position(uint32_t raw,uint32_t old){(void)old;return raw*9u/1024u;}
static void gx_putd(const char *s,uint32_t x){(void)s;(void)x;}
static void gx_puts(const char *s){(void)s;}
