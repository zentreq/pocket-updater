#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Offline verification of native ELF/report + SDK installer admission. Never open MIDI."""
import hashlib
import importlib.util
import json
import pathlib
import struct
import sys

sdk, package, app = map(pathlib.Path, sys.argv[1:4])
identity = sys.argv[4]
def need(ok, message):
    if not ok:
        raise ValueError(message)
def load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod
inspect = load_module("inspect_fwsc", pathlib.Path(__file__).with_name("inspect-fwsc.py"))
sys.path.insert(0, str(sdk / "tools"))
import gx_update
raw, native = package.read_bytes(), app.read_bytes()
embedded, record = inspect.parse(raw, identity)
need(embedded == native, "app bytes mismatch")
report = json.loads((app.parent / "native-report.json").read_text())
elf = app.with_suffix(".elf").read_bytes()
need(elf[:6] == b"\x7fELF\x01\x01" and struct.unpack_from("<HHII", elf, 16) == (2, 241, 1, 0x02000120),
     "native ELF must be PI32v2 executable at app entry")
need(report["app_sha256"] == hashlib.sha256(native).hexdigest() and report["elf_sha256"] == hashlib.sha256(elf).hexdigest()
     and report["app_bytes"] == len(native) and report["elf_machine_id"] == 241, "report mismatch")
product, image, kind = gx_update.load(package)
need(product == identity and len(image) == len(raw) - 20 and kind == "a Galaxia SDK package", "SDK load admission")
for model, version in (("Galaxia", 4), ("SDK-Galaxia", 900)):
    ident = gx_update.I.Identity(f"{model}_{version:03d}", model, version)
    need(gx_update.refusal(ident, identity) is None, "Galaxia SDK rejected known model")
need(gx_update.refusal(gx_update.I.Identity("Other_001", "Other", 1), identity) is not None, "unrelated model allowed")
# Negative controls exercise the independent inspector; no physical updater calls.
bad = bytearray(raw)
bad[1000] ^= 1  # UFW unchecksummed padding: inspector must require erased bytes.
payload = bytearray(raw)
payload[2048] ^= 1  # flash payload covered by entry CRC.
for case, data, identifier in (("wrong ID", raw, "SDK-Galaxia_999"), ("padding corruption", bytes(bad), identity), ("payload corruption", bytes(payload), identity), ("truncation", raw[:-1], identity)):
    try:
        inspect.parse(data, identifier)
    except (ValueError, UnicodeError, struct.error):
        print(f"Negative control rejected: {case}")
    else:
        raise ValueError(f"Negative control unexpectedly accepted: {case}")
print(f"PASS: {identity}: PI32v2 ELF/report, exact app, SDK loader model admission, wrong model rejected (offline only)")
