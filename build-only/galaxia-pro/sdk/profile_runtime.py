#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Patch a *copy* of the pinned SDK runtime; original SDK remains untouched.
Generated runtime retains upstream MPL-2.0 header. Fail on changed anchors."""
from pathlib import Path
import sys

def instrument(source: str) -> str:
    def replace(src, old, new):
        if src.count(old) != 1:
            raise ValueError(f"SDK runtime anchor missing or ambiguous: {old!r}")
        return src.replace(old, new, 1)
    source = replace(source,
        "volatile uint32_t blocks, late, sum, count, peak; } load;",
        "volatile uint32_t blocks, late, sum, count, peak; } load;\n"
        "/* GP lab: maxima since explicit P reset; timer ticks at 24 MHz. */\n"
        "static volatile uint32_t gp_irq_max, gp_irq_deadline, gp_irq_blocks, gp_irq_late;")
    source = replace(source,
        "    if (gx_audio_free_half() != half)\n        load.late++;",
        "    if (gx_audio_free_half() != half) {\n"
        "        gp_irq_late++;\n        load.late++;\n    }")
    source = replace(source,
        "    if (used > load.peak)\n        load.peak = used;",
        "    if (used > load.peak)\n        load.peak = used;\n"
        "    if (used > gp_irq_max) gp_irq_max = used;\n"
        "    if (used >= BLOCK_TICKS) gp_irq_deadline++;\n"
        "    gp_irq_blocks++;")
    # Include existing interval peak in raw timer ticks. Snapshot before reset.
    source = replace(source,
        '    gx_putd("load_peak_pm=", (uint32_t)((uint64_t)peak * 1000u / BLOCK_TICKS));',
        '    gx_putd("load_peak_pm=", (uint32_t)((uint64_t)peak * 1000u / BLOCK_TICKS));\n'
        '    gx_putd("irq_window_peak_ticks=", peak);')
    return source

if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("usage: profile_runtime.py input_runtime.c output.inc")
    inp, out = map(Path, sys.argv[1:])
    if inp.resolve() == out.resolve():
        sys.exit("refusing to modify upstream runtime")
    out.write_text(instrument(inp.read_text()))
