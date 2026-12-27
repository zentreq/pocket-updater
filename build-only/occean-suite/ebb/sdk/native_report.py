#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Adapted from the OCCEAN native ELF report parser (MIT).
"""Read the SDK ELF (32-bit little endian) without host objdump dependencies."""
import hashlib
import json
import struct
import sys
from pathlib import Path

def report(elf, app):
    data = elf.read_bytes()
    if data[:6] != b"\x7fELF\x01\x01":
        raise ValueError("expected ELF32 little endian from native SDK build")
    header = struct.unpack_from("<16sHHIIIIIHHHHHH", data)
    if header[1] != 2:
        raise ValueError("not a linked ELF executable")
    if header[2] != 241:  # verified with the pinned JieLi objdump: ELF32-pi32v2
        raise ValueError("not a PI32v2 ELF (expected machine ID 241)")
    shoff, shentsize, shnum = header[6], header[11], header[12]
    if shentsize < 40 or shoff + shentsize*shnum > len(data):
        raise ValueError("invalid section table")
    sections = [struct.unpack_from("<10I", data, shoff+i*shentsize) for i in range(shnum)]
    symbols = {}
    for sec in sections:
        if sec[1] != 2:  # SHT_SYMTAB
            continue
        _, _, _, _, off, size, link, _, _, entsize = sec
        if entsize < 16 or off+size > len(data) or size % entsize or link >= shnum:
            raise ValueError("bad symbol table")
        strings = sections[link]
        names = data[strings[4]:strings[4]+strings[5]]
        for pos in range(off, off+size, entsize):
            name, addr, nbytes, _, _, ndx = struct.unpack_from("<IIIBBH", data, pos)
            if not name or not ndx or name >= len(names):
                continue
            end = names.find(b"\0", name)
            if end < 0:
                raise ValueError("bad symbol name")
            symbols[names[name:end].decode("utf-8", "replace")] = (addr, nbytes)
    def val(name):
        return symbols[name][0]
    def length(a,b):
        n = val(b)-val(a)
        if n < 0: raise ValueError(f"invalid bounds {a}/{b}")
        return n
    origin,limit = 0x01C08000,0x01C74000
    static_ram = val("_bss_end")-origin
    ram_code = length("_rt_start","_rt_end")
    assert val("_start") == 0x02000120
    assert val("_data_start") == origin and 0 <= static_ram <= limit-origin
    assert 0 <= ram_code <= 0x6000 and val("_rt_start") == 0x01C00000
    image = app.read_bytes()
    assert image and len(image)%4 == 0 and len(image) <= 0x8DFBC
    return {
        "elf_machine_id": header[2], "app_bytes": len(image),
        "app_sha256": hashlib.sha256(image).hexdigest(),
        "elf_sha256": hashlib.sha256(data).hexdigest(),
        "static_ram_bytes": static_ram, "static_ram_region_bytes": limit-origin,
        "static_ram_remaining_bytes": limit-val("_bss_end"),
        "data_bytes": length("_data_start","_data_end"),
        "bss_bytes": length("_bss_start","_bss_end"),
        "ram_code_bytes": ram_code,
        "user_stack_reserved_bytes": length("_ustack_lo","_ustack_top"),
        "supervisor_stack_reserved_bytes": length("_sstack_lo","_sstack_top"),
        "symbols": {n:{"address":hex(symbols[n][0]),"size":symbols[n][1]}
                    for n in ("engine","audio_in","audio_out","control") if n in symbols},
        "note": "Static link accounting only. Stack high water and cycles require hardware."
    }

if __name__ == "__main__":
    if len(sys.argv)!=3:
        sys.exit("usage: native_report.py linked.elf app.bin")
    print(json.dumps(report(Path(sys.argv[1]),Path(sys.argv[2])),indent=2))
