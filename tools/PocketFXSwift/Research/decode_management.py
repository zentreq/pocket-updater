#!/usr/bin/env python3
"""Local PacketLogger SINCO extractor. No transmissions or key extraction."""
import argparse
import collections
import json
import pathlib
import struct

MAX_FILE = 64 * 1024 * 1024
MAX_FRAME = 65536
ATT_OPS = {0x12, 0x52, 0x1b, 0x1d}


def records(data):
    if len(data) < 13 or len(data) > MAX_FILE:
        raise ValueError('Invalid capture size')
    def walk(endian):
        offset = 0
        while offset < len(data):
            if offset + 13 > len(data):
                raise ValueError('Truncated PacketLogger header')
            length, sec, usec = struct.unpack_from(endian + 'III', data, offset)
            if not 9 <= length <= len(data) - offset - 4 or usec >= 1000000:
                raise ValueError('Invalid PacketLogger record')
            yield sec + usec / 1e6, data[offset+12], data[offset+13:offset+4+length]
            offset += 4 + length
    for endian in ('<', '>'):
        try:
            count = sum(1 for _ in walk(endian))
        except ValueError:
            continue
        if count:
            yield from walk(endian)
            return
    raise ValueError('No valid PacketLogger byte order')


def frames(data):
    acl = {}
    streams = {}
    generations = collections.defaultdict(int)
    t0 = None
    for t, kind, packet in records(data):
        if t0 is None:
            t0 = t
        # HCI disconnection complete: never concatenate across connection reuse.
        if kind == 1 and len(packet) >= 6 and packet[0] == 5 and packet[1] == 4 and packet[2] == 0:
            h = int.from_bytes(packet[3:5], 'little') & 0xfff
            generations[h] += 1
            acl = {k:v for k,v in acl.items() if k[1] != h}
            streams = {k:v for k,v in streams.items() if k[1] != h}
        if kind not in (2, 3) or len(packet) < 4:
            continue
        field, length = struct.unpack_from('<HH', packet)
        if length != len(packet) - 4:
            continue
        h, pb = field & 0xfff, (field >> 12) & 3
        key = (kind, h, generations[h])
        chunk = packet[4:]
        if pb == 1:
            if key not in acl:
                continue
            n, cid, buf = acl[key]
            buf += chunk
        else:
            acl.pop(key, None)
            if len(chunk) < 4:
                continue
            n, cid = struct.unpack_from('<HH', chunk)
            buf = chunk[4:]
        if len(buf) > n:
            acl.pop(key, None)
            continue
        if len(buf) < n:
            acl[key] = (n, cid, buf)
            continue
        acl.pop(key, None)
        if cid != 4 or len(buf) < 3 or buf[0] not in ATT_OPS:
            continue
        attr = int.from_bytes(buf[1:3], 'little')
        skey = key + (attr,)
        body = streams.get(skey, b'') + buf[3:]
        while body:
            start = body.find(b'\x00\x59')
            if start < 0:
                body = b'\x00' if body.endswith(b'\x00') else b''
                break
            body = body[start:]
            if len(body) < 6:
                break
            size = int.from_bytes(body[3:6], 'little')
            if size > MAX_FRAME:
                body = body[1:]
                continue
            end = 7 + size
            if len(body) < end:
                break
            p = body[6:end-1]
            if (sum(p) + body[end-1]) & 255 != 255:
                body = body[1:]
                continue
            yield dict(elapsed=round(t-t0,6), direction='TX' if kind==2 else 'RX', connection=h,
                       generation=generations[h], attribute=attr, command=body[2], payload=p.hex(),
                       size=size, markers=[m.decode() for m in (b'SPYD',b'SPY1',b'HOST') if m in p])
            body = body[end:]
        streams[skey] = body


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('capture', type=pathlib.Path)
    ap.add_argument('--json', type=pathlib.Path, help='Optional local output with raw SINCO payloads; keep private')
    args = ap.parse_args()
    if args.capture.stat().st_size > MAX_FILE:
        ap.error('Capture exceeds 64 MiB limit')
    data = args.capture.read_bytes()
    result = list(frames(data))
    counts = collections.Counter((x['connection'],x['generation'],x['direction'],x['attribute'],x['command']) for x in result)
    print(f'{len(result)} checksum-valid SINCO frames (not all ATT traffic)')
    for (conn,gen,direction,attr,cmd),n in sorted(counts.items()):
        print(f'connection={conn:04x}/{gen} {direction} attribute={attr:04x} command={cmd:02x} count={n}')
    print('Markers:', collections.Counter(m for f in result for m in f['markers']))
    if args.json:
        # Fail if the file already exists to avoid overwriting a capture.
        with args.json.open('x') as out:
            json.dump(result,out,indent=2)


if __name__ == '__main__':
    main()
