#!/usr/bin/env python3
import struct
from decode_management import frames

# Synthetic frames, not a V100 command fixture. Test reassembly/checksum only.
p=b'SPYD'+bytes(range(64))
f=b'\x00\x59\x23'+len(p).to_bytes(3,'little')+p+bytes([~sum(p)&255])
def pkt(k,sec,body):return struct.pack('<III',9+len(body),sec,0)+bytes([k])+body
def acl(pb,b):return struct.pack('<HH',3|(pb<<12),len(b))+b
def att(body):return struct.pack('<HH',len(body),4)+body
part1=att(b'\x1b\x42\x00'+f[:20])
part2=att(b'\x1b\x42\x00'+f[20:])
data=pkt(3,1,acl(2,part1[:12]))+pkt(3,1,acl(1,part1[12:]))+pkt(3,2,acl(2,part2))
result=list(frames(data))
assert len(result)==1 and result[0]['payload']==p.hex() and result[0]['markers']==['SPYD']
print('PASS: fragmented HCI + GATT frame, checksum and marker')
bad=f[:-1]+bytes([f[-1]^1])
assert list(frames(pkt(3,1,acl(2,att(b'\x1b\x42\x00'+bad)))))==[]
print('PASS: corrupt checksum rejected')
