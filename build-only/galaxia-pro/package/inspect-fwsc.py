#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Read-only admission of a locally built SDK DRIFT candidate; never performs I/O to hardware."""
import argparse, binascii, hashlib, json, pathlib, re, struct

SDK_PIN = "60820d5780ee0cca42fa96f3a22906d60decc53b"
LOADER_SHA = "9b1133a76a3ff4052184fcb71e6866304bb158ad24abdb0799d768b44c233c34"
CFG_SHA = "276579954f076886a6a7694f65dc71c034a63a2c204b76749065c0ac7b010d1b"
UBOOT_SHA = "4e3b4c220dc96641cb5a723f41e68ce41d5261ae9434bb33fbd7f2c59976ded4"
IDENTITY = "SDK-Galaxia_910"

def sha(b): return hashlib.sha256(b).hexdigest()
def crc(b): return binascii.crc_hqx(b,0)
def u16(b,i): return struct.unpack_from("<H",b,i)[0]
def u32(b,i): return struct.unpack_from("<I",b,i)[0]
def need(ok,message):
    if not ok: raise ValueError(message)
def cipher(b,k=0xffff):
    out=bytearray()
    for x in b:
        out.append(x^(k&255))
        k=((k<<1)^(0x1021 if k&0x8000 else 0))&65535
    return bytes(out)
def z(b): return b.split(b"\0",1)[0].decode("ascii")

def parse(raw, expected_id=IDENTITY):
    need(1024<=len(raw)<=2097152,"FWSC size")
    marker=bytearray(); ended=False
    for i in range(20):
        m=raw[i*48+47]
        if m==125: ended=True
        else:
            c=(m-i-1)&255
            need(not ended and 32<=c<=126,"invalid marker")
            marker.append(c)
    need(marker.decode("ascii")==expected_id,"FWSC identity marker mismatch")
    image=b"".join(raw[i*48:i*48+47] for i in range(20))+raw[960:]
    h=cipher(image[:64]);table=image[64:224]
    need(u16(h,0)==crc(h[2:]) and u16(h,2)==crc(table),"UFW header/directory CRC")
    need(u32(h,4)==len(image) and u16(h,8)==2 and z(h[16:32])=="AC791N","UFW geometry/chip")
    need(u16(h,10)==4 and u16(h,12)==0x200 and u16(h,14)==0,"UFW header fields")
    entries={};ranges=[]
    for i in range(2):
        e=cipher(table[80*i:80*(i+1)]);kind=u16(e,0);at=u32(e,8);size=u32(e,12)
        need(kind in (0,100) and kind not in entries and u32(e,24)==0,"entry type/flags")
        need(224<=at<=len(image) and 0<size<=len(image)-at,"entry extent")
        expected = (0,0x400,0x93000,"flash.bin") if i==0 else (100,0x93400,7544,"ota.bin")
        need((kind,at,size,z(e[64:80]))==expected and u16(e,2)==i and u16(e,6)==0 and u32(e,16)==((size+31)&~31) and e[20:64]==bytes(44),"exact pinned UFW layout")
        need(not any(at<b and a<at+size for a,b in ranges),"entry overlap")
        data=image[at:at+size];need(crc(data)==u16(e,4),"entry CRC")
        ranges.append((at,at+size));entries[kind]=data
    need(image[224:0x400]==b"\xff"*(0x400-224) and ranges[-1][1]==len(image),"UFW erased padding/end")
    flash,loader=entries[0],entries[100]
    need(len(flash)==0x93000 and len(loader)==7544 and sha(loader)==LOADER_SHA,"reviewed loader or flash extent")
    need(flash[0x7c000:]==b"\xff"*(0x93000-0x7c000),"nonempty protected tail")
    top=cipher(flash[32:64])
    need(z(top[16:])=="uboot.boot" and u16(top,0)==crc(top[2:]),"boot head record")
    boot_at,boot_n=u32(top,4),u32(top,8)
    need(0xa0<=boot_at<0x4000 and 0<boot_n<=0x4000-boot_at,"boot extent")
    boot=flash[boot_at:boot_at+boot_n]
    need(crc(boot)==u16(top,2) and sha(boot)==UBOOT_SHA,"SDK boot blob")
    area=b"".join(cipher(flash[0x4000+i:0x4000+i+32],0x980f^(i>>2)) for i in range(0,len(flash)-0x4000,32))
    def row(at,name):
        e=area[at:at+32]
        need(len(e)==32 and u16(e,0)==crc(e[2:]) and z(e[16:])==name,"JLFS record "+name)
        return e
    h=row(0,"app_area_head");size=u32(h,8)
    need(h[12]==0x83 and u32(h,4)==0x02000120 and 0x120<size<=0x7c000-0x4000,"app area geometry")
    need(crc(area[32:size])==u16(h,2),"app area CRC")
    def member(e,at):
        n=u32(e,8)
        need(e[12]==0x82 and u32(e,4)==at and 0<n<=size-at,"member geometry")
        b=area[at:at+n];need(crc(b)==u16(e,2),"member CRC")
        return b
    app=member(row(32,"app.bin"),0x120)
    cfg=member(row(64,"cfg_tool.bin"),0x120+len(app))
    need(0x120+len(app)+len(cfg)==size and sha(cfg)==CFG_SHA,"cfg SHA/extent")
    ids=set(re.findall(rb"SDK-Galaxia_[0-9]+\0",app))
    need(ids=={expected_id.encode()+b"\0"},"embedded identity mismatch or ambiguity")
    return app, {"schema":1,"identity":expected_id,"sdk_commit":SDK_PIN,
        "package_sha256":sha(raw),"package_bytes":len(raw),"app_sha256":sha(app),"app_bytes":len(app),
        "loader_sha256":sha(loader),"sdk_cfg_sha256":sha(cfg),"sdk_uboot_sha256":sha(boot),
        "flash_entry_bytes":len(flash),"app_area_end":0x4000+size,"qualified_for_hardware":False,
        "validation":"offline container, CRCs, identity, exact reviewed loader/SDK blobs and original app bytes"}
def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("package",type=pathlib.Path);p.add_argument("app",type=pathlib.Path)
    p.add_argument("--identity",default=IDENTITY);p.add_argument("--manifest",type=pathlib.Path)
    a=p.parse_args()
    try:
        app,record=parse(a.package.read_bytes(),a.identity)
        need(app==a.app.read_bytes(),"package app differs from compiled target")
        output=json.dumps(record,indent=2,sort_keys=True)+"\n"
        if a.manifest:
            with a.manifest.open("x") as f:f.write(output)
        print(output,end="")
    except (OSError,ValueError,UnicodeError,struct.error) as e:p.error(str(e))
if __name__=="__main__":main()
