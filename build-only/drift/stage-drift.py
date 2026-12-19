#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Stage only the original DRIFT example into a pinned public SDK."""
import pathlib, subprocess, sys
sdk = pathlib.Path(sys.argv[1]).resolve()
pin = '60820d5780ee0cca42fa96f3a22906d60decc53b'
assert subprocess.check_output(['git','-C',str(sdk),'rev-parse','HEAD'],text=True).strip() == pin
status = subprocess.check_output(['git','-C',str(sdk),'submodule','status','--recursive'],text=True)
assert not any(x.startswith(('-','+','U')) for x in status.splitlines())
assert (sdk/'bsp/chip/crt0.S').is_file()
root = pathlib.Path(__file__).resolve().parent
dst = sdk/'examples'/'occean_drift'
dst.mkdir(exist_ok=False)
for f in ('main.c','texture.h','fx_texture.c','grain.h','fx_grain.c'):
    b = (root/f).read_bytes()
    if f == 'grain.h':
        b = b'#define GR_CHANNELS 2u\n#define GR_N 32768u\n#define GR_CAPTURE_DIV 2u\n#define GR_LIMIT_TRAJECTORY 1u\n' + b
    (dst/f).write_bytes(b)
