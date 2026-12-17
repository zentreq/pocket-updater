// SPDX-License-Identifier: GPL-3.0-only
// Offline protocol, configuration parser, phase-admission, BOT and full read simulation.
import Foundation

func check(_ value:Bool,_ message:String){if !value{fatalError(message)}}
func reject(_ f:()throws->Void){do{try f();fatalError("Expected rejection")}catch{}}
let p=TankProPhysical.self
func put(_ a:inout [UInt8],_ at:Int,_ n:Int,_ v:Int){a.replaceSubrange(at..<at+n,with:p.le(v,n))}
func bytes(_ h:String)->[UInt8]{stride(from:0,to:h.count,by:2).map{let a=h.index(h.startIndex,offsetBy:$0);return UInt8(h[a..<h.index(a,offsetBy:2)],radix:16)!}}
check(Array(p.keystream.prefix(32))==bytes("2fa481cc4ec15deaeea2b6a6298ad4f70384ebe1cf8a8a14bde6dd1cd0f8463b"),"ROM MengLi known reference")
var config=[UInt8](repeating:0,count:p.configLength)
let initCRC=p.crc(Array(config.dropLast(2)))
let last=(0...65535).first{p.crc(p.le($0,2),initial:initCRC)==p.configCRC}!
config.replaceSubrange(config.count-2..<config.count,with:p.le(last,2))
var boot=[UInt8](repeating:0,count:0x5000)
var entry=[UInt8](repeating:0,count:32)
put(&entry,2,2,p.configCRC);put(&entry,4,4,p.configOffset);put(&entry,8,4,p.configLength)
entry.replaceSubrange(16..<16+"isd_config.ini".utf8.count,with:"isd_config.ini".utf8)
put(&entry,0,2,p.crc(Array(entry.dropFirst(2))))
boot.replaceSubrange(0x40..<0x60,with:FirmwarePackage.decode(entry))
boot.replaceSubrange(p.configOffset..<p.configOffset+config.count,with:config)
check(try p.bootConfig(boot)==config,"boot config extraction")
var damaged=boot;damaged[p.configOffset]^=1
reject{_=try p.bootConfig(damaged)}
var primaryEntry=[UInt8](repeating:0,count:80)
put(&primaryEntry,4,2,p.crc(boot));put(&primaryEntry,8,4,0x400);put(&primaryEntry,12,4,boot.count)
var dir=FirmwarePackage.decode(primaryEntry)
for _ in 1..<10{var e=[UInt8](repeating:0,count:80);put(&e,0,2,100);dir += FirmwarePackage.decode(e)}
var h=[UInt8](repeating:0,count:64);put(&h,2,2,p.crc(dir));put(&h,4,4,0x400+boot.count);put(&h,8,2,10)
h.replaceSubrange(16..<22,with:"AC792N".utf8);put(&h,0,2,p.crc(Array(h.dropFirst(2))))
var uf=FirmwarePackage.decode(h)+dir;uf += [UInt8](repeating:0,count:0x400-uf.count);uf += boot
let name=Array("TANK PRO_040".utf8)
var fw=[UInt8]()
for i in 0..<20{fw += uf[i*47..<i*47+47];fw.append(i<name.count ? name[i]+UInt8(i+1):125)}
fw += uf[940...]
check(try p.parseStock(Data(fw)).config==config,"synthetic stock wrapper and configuration")
reject{_=try p.stock(Data(fw))}
fw[fw.count-1]^=1;reject{_=try p.parseStock(Data(fw))}
reject{_=try p.image(Data(repeating:0,count:p.loaderSize),config:config)}
var plain=[UInt8](repeating:0,count:0x8c00)
for patch in p.patches{let o=patch.address-p.ram;plain.replaceSubrange(o..<o+patch.before.count,with:patch.before)}
let image=try p.patched(plain,config:config)
check(image.count==0x9000 && p.crypt(Array(image.suffix(0x400))).prefix(config.count).elementsEqual(config),"patched loader plus encoded config")
var wrong=plain;wrong[p.patches[0].address-p.ram]^=1;reject{_=try p.patched(wrong,config:config)}

final class FakeWL83:WL83Pipe {
    var ram=[UInt8](repeating:0,count:0x9000),rx=[[UInt8]](),pending:(Int,Int,Int)?
    var jumped=false,wrongInquiry=false,corrupt=false,reset=false
    var pendingFlash=false,corruptProgram=false
    var flashID=0xef4017, secondaryID:Int?, flashType:UInt8=3
    var commands=[Int](),flash:[UInt8]
    init(_ boot:[UInt8]){flash=[UInt8](repeating:0x55,count:TankProPhysical.size);flash.replaceSubrange(0..<boot.count,with:boot)}
    private func csw(_ tag:Int)->[UInt8]{p.le(0x53425355,4)+p.le(tag,4)+[0,0,0,0,0]}
    func send(_ b:[UInt8],timeout:Int)throws{
        if let (address,count,tag)=pending{
            guard b.count==count else{throw FXError("bad simulated RAM payload")}
            if pendingFlash {
                guard address>=PRCT.appStart,address+count<=PRCT.size, count==p.chunk else{throw FXError("bad simulated flash payload")}
                for i in 0..<count{flash[address+i] &= b[i]}
                if corruptProgram{flash[address]^=1}
                pendingFlash=false
            }else{
                let off=address-p.ram
                ram.replaceSubrange(off..<off+count,with:p.crypt(b))
            }
            pending=nil;rx.append(csw(tag));return
        }
        guard b.count==31,OTA.le(b,0,4)==0x43425355 else{throw FXError("bad simulated CBW")}
        let tag=OTA.le(b,4,4),count=OTA.le(b,8,4),c=Array(b[15..<15+Int(b[14])])
        if c==p.inquiry {
            var r=[UInt8](repeating:32,count:36)
            r.replaceSubrange(8..<12,with:wrongInquiry ? Array("WL82".utf8):Array("WL83".utf8))
            r.replaceSubrange(16..<25,with:"UBOOT1.00".utf8);r.replaceSubrange(32..<36,with:"1.00".utf8)
            rx += [r,csw(tag)];return
        }
        let op=p.readBE(c,0,2),a=p.readBE(c,2,4),n=p.readBE(c,6,2)
        commands.append(op)
        if op==0xfb06 {pending=(a,n,tag);return}
        if op==0xfb04 {pendingFlash=true;pending=(a,n,tag);return}
        var r=[UInt8](repeating:0,count:count)
        switch op{
        case 0xfd07:
            r=Array(ram[a-p.ram..<a-p.ram+n])
            if !jumped{r=p.crypt(r);if corrupt{r[0]^=1}}
        case 0xfb08:jumped=true;r[0]=0xfb;r[1]=0x08
        case 0xfc0a:r[0]=0xfc;r[1]=0x0a;r[2]=flashType;put(&r,4,4,flashID)
        case 0xfc0b:r[0]=0xfc;r[1]=0x0b;r.replaceSubrange(2..<5,with:p.be((secondaryID ?? flashID)>>8,3))
        case 0xfc14:r[0]=0xfc;r[1]=0x14;r.replaceSubrange(2..<6,with:p.be(0x8000,4))
        case 0xfd05:guard jumped else{throw FXError("flash before jump")};r=Array(flash[a..<a+n])
        case 0xfb01:
            guard jumped,a>=PRCT.appStart,a<PRCT.size,a%p.chunk==0,count==16 else{throw FXError("bad simulated erase")}
            flash.replaceSubrange(a..<a+p.chunk,with:[UInt8](repeating:255,count:p.chunk));r[0]=0xfb;r[1]=0x01
        case 0xfc0c:reset=true;return
        default:throw FXError("forbidden simulated opcode")
        }
        rx += [r,csw(tag)]
    }
    func receive(_ count:Int,timeout:Int)throws->[UInt8]{guard !rx.isEmpty else{throw FXError("simulated disconnect")};return rx.removeFirst()}
}
let bad=FakeWL83(boot);bad.wrongInquiry=true
reject{try WL83Reader(bad).start(image,progress:{_ in})};check(bad.commands.isEmpty,"foreign ROM never receives RAM writes")
let corrupt=FakeWL83(boot);corrupt.corrupt=true
reject{try WL83Reader(corrupt).start(image,progress:{_ in})};check(!corrupt.jumped,"ROM readback failure prevents jump")
let alien=FakeWL83(boot);alien.flashID=0xef4016
let alienReader=WL83Reader(alien)
reject{try alienReader.start(image,progress:{_ in})};reject{_=try alienReader.read(0)}
try alienReader.reset();check(alien.reset && !alien.commands.contains(0xfd05),"failed flash ID resets loader without flash reads")
for (id,other,type) in [(0xc84016,0xc84016,UInt8(3)),(0xc84117,0xc84117,UInt8(3)),(0xc84017,0xef4017,UInt8(3)),(0xc84017,0xc84017,UInt8(1))] {
    let bad=FakeWL83(boot);bad.flashID=id;bad.secondaryID=other;bad.flashType=type
    let r=WL83Reader(bad);reject{try r.start(image,progress:{_ in})};reject{_=try r.read(0)}
    check(!bad.commands.contains(0xfd05),"unknown, non-NOR or inconsistent manufacturer ID cannot read flash")
    try r.reset()
}
let gd=FakeWL83(boot);gd.flashID=0xc84017
let gdReader=WL83Reader(gd);try gdReader.start(image,progress:{_ in})
check(gdReader.jedec==0xc84017 && gdReader.buffer==0x8000,"GD25Q64E exact-ID acceptance")
for pass in 1...2 {
    var data=Data();data.reserveCapacity(p.size)
    for address in stride(from:0,to:p.size,by:p.chunk){data.append(try gdReader.read(address))}
    check(data==Data(gd.flash),"GigaDevice whole 8 MiB simulated physical read pass \(pass)")
}
try gdReader.reset()
let mock=FakeWL83(boot), reader=WL83Reader(mock)
try reader.start(image,progress:{_ in})
check(mock.ram==image && reader.jedec==0xef4017 && reader.buffer==0x8000,"verified full RAM upload, patches, JEDEC")
for pass in 1...2 {
    var data=Data();data.reserveCapacity(p.size)
    for address in stride(from:0,to:p.size,by:p.chunk){data.append(try reader.read(address))}
    check(data==Data(mock.flash),"whole 8 MiB simulated physical read pass \(pass)")
}
reject{_=try reader.read(p.size)}
reject{_=try reader.read(-1)}
for opcode in [0xfb00,0xfb01,0xfb02,0xfb04,0xfc12,0xfc0d,0xf501,0xfb06,0xfb08] {
    reject{try WL83Reader.admit(p.cdb(opcode,p.ram,512),count:512,outgoing:nil,phase:.loader,identified:true,upload:true,flashReady:true,buffer:0x8000)}
}
reject{try WL83Reader.admit(p.cdb(0xfd05,0,4096),count:4096,outgoing:nil,phase:.rom,identified:true,upload:true,flashReady:false,buffer:4096)}
reject{try WL83Reader.admit(p.cdb(0xfb06,p.end,512,checksum:0),count:512,outgoing:[UInt8](repeating:0,count:512),phase:.rom,identified:true,upload:false,flashReady:false,buffer:0)}
reject{try p.status([UInt8](repeating:0,count:13),tag:1)}
try reader.reset();check(mock.reset && reader.phase == .done,"ROM reset disconnect accepted")
reject{_=try reader.read(0)}
let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
defer{try? FileManager.default.removeItem(at:folder)}
let flash=Data(mock.flash),hash=p.sha(flash)
try flash.write(to:folder.appendingPathComponent("flash-1.bin"));try flash.write(to:folder.appendingPathComponent("flash-2.bin"))
var meta:[String:Any]=["jedec":"ef4017","kind":"tank-pro-physical-nor-v1","flash_size":p.size,"reads_match":true,"raw_physical_flash":true,"stock_sha256":p.stockSHA,"loader_sha256":p.loaderSHA,"read_count":2,"restore_supported":false,"sha256":hash]
try JSONSerialization.data(withJSONObject:meta).write(to:folder.appendingPathComponent("tank-pro-physical.json"))
check(try p.verifyFolder(folder)==hash,"two full raw copies verified against manifest")
meta["jedec"]="c84017";try JSONSerialization.data(withJSONObject:meta).write(to:folder.appendingPathComponent("tank-pro-physical.json"))
check(try p.verifyFolder(folder)==hash,"GigaDevice manifest accepted")
meta["jedec"]="c84016";try JSONSerialization.data(withJSONObject:meta).write(to:folder.appendingPathComponent("tank-pro-physical.json"))
reject{_=try p.verifyFolder(folder)}
meta["jedec"]="c84017";try JSONSerialization.data(withJSONObject:meta).write(to:folder.appendingPathComponent("tank-pro-physical.json"))
var changed=flash;changed[0]^=1;try changed.write(to:folder.appendingPathComponent("flash-2.bin"))
reject{_=try p.verifyFolder(folder)}
print("PASS: Tank Pro WL83 stock config, MengLi transform, exact RAM patches, full 8 MiB dual-read simulation, write denylist and manifest verification.")


 // PRCT install uses real WL83 CBW framing against the simulated NOR, with no pedal attached.
let writerImage=try p.patched(plain,config:config,prctWriter:true)
for patch in p.patches {
    let o=patch.address-p.ram
    check(Array(writerImage[o..<o+patch.before.count])==([0x1080b0,0x1080b6].contains(patch.address) ? patch.before:patch.after),"Only two write handlers restored")
}
func fixture(_ value:UInt8)->Data {
    var app=[UInt8](repeating:0xff,count:PRCT.size-PRCT.appStart)
    let area=0x200,codeAt=0x120,cfgAt=0x180
    for i in codeAt..<cfgAt {app[i]=value}
    for i in cfgAt..<area {app[i]=0x42}
    func name(_ at:Int,_ s:String){let b=Array(s.utf8)+[0];app.replaceSubrange(at..<at+b.count,with:b)}
    put(&app,4,4,0x18000120);put(&app,8,4,area);name(16,"app_area_head")
    put(&app,36,4,codeAt);put(&app,40,4,cfgAt-codeAt);name(48,"app.bin")
    let codeCRC=PRCT.crc(app[codeAt..<cfgAt]);put(&app,34,2,codeCRC)
    let entryCRC=PRCT.crc(app[34..<64]);put(&app,32,2,entryCRC)
    put(&app,68,4,cfgAt);put(&app,72,4,area-cfgAt);name(80,"cfg_tool.bin")
    let cfgCRC=PRCT.crc(app[cfgAt..<area]);put(&app,66,2,cfgCRC)
    let cfgEntryCRC=PRCT.crc(app[66..<96]);put(&app,64,2,cfgEntryCRC)
    let fullCRC=PRCT.crc(app[32..<area]);put(&app,2,2,fullCRC)
    let headCRC=PRCT.crc(app[2..<32]);put(&app,0,2,headCRC)
    return Data(boot+PRCT.plain(app))
}
let stockFixture=fixture(0x33),custom=fixture(0x44)
let stockRef=TankProPhysical.Stock(primary:stockFixture,config:config)
let writerMock=FakeWL83(boot);writerMock.flashID=0xc84017
writerMock.flash.replaceSubrange(0..<PRCT.size,with:stockFixture)
let initialNOR=Data(writerMock.flash)
let plan=try PRCTInstaller.prepare(first:initialNOR,second:initialNOR,deviceID:0xc84017,stock:stockRef,image:custom,expectedImageSHA:p.sha(custom))
check(plan.changed==[0x5000] && plan.expected.prefix(PRCT.size)==custom && plan.expected.suffix(p.size-PRCT.size)==initialNOR.suffix(p.size-PRCT.size),"PRCT exact one-sector diff; protected bytes preserved")
reject{_=try PRCTInstaller.prepare(first:initialNOR,second:initialNOR,deviceID:0xef4017,stock:stockRef,image:custom,expectedImageSHA:p.sha(custom))}
reject{_=try PRCTInstaller.prepare(first:initialNOR,second:initialNOR,deviceID:0xc84017,stock:stockRef,image:custom,expectedImageSHA:"wrong")}
var foreign=custom;foreign[0]^=1
reject{_=try PRCTInstaller.prepare(first:initialNOR,second:initialNOR,deviceID:0xc84017,stock:stockRef,image:foreign,expectedImageSHA:p.sha(foreign))}
var changedNOR=initialNOR;changedNOR[0x5000]^=1
reject{_=try PRCTInstaller.prepare(first:changedNOR,second:changedNOR,deviceID:0xc84017,stock:stockRef,image:custom,expectedImageSHA:p.sha(custom))}
reject{_=try PRCTInstaller.prepare(first:initialNOR,second:changedNOR,deviceID:0xc84017,stock:stockRef,image:custom,expectedImageSHA:p.sha(custom))}
let wr=WL83Reader(writerMock,prctWriter:true)
try wr.start(writerImage,progress:{_ in})
reject{try wr.erasePRCT(0x5000)}
reject{try PRCTInstaller.apply(plan,io:wr,persist:{"invalid"})}
check(!writerMock.commands.contains(0xfb01),"no erase without persisted backup")
reject{try WL83Reader.admit(p.cdb(0xfb02),count:16,outgoing:nil,phase:.loader,identified:true,upload:true,flashReady:true,buffer:4096,authorizedSector:0x5000)}
try PRCTInstaller.apply(plan,io:wr,persist:{plan.beforeSHA})
check(Data(writerMock.flash)==plan.expected && writerMock.commands.filter{$0==0xfb01}.count==1 && writerMock.commands.filter{$0==0xfb04}.count==1,"differential erase/program and final dual verification")
try wr.reset();check(writerMock.reset,"verified install permits reset")
let brokenWriter=FakeWL83(boot);brokenWriter.flashID=0xc84017;brokenWriter.flash=Array(initialNOR);brokenWriter.corruptProgram=true
let failed=WL83Reader(brokenWriter,prctWriter:true);try failed.start(writerImage,progress:{_ in})
reject{try PRCTInstaller.apply(plan,io:failed,persist:{plan.beforeSHA})}
reject{try failed.reset()}
check(!brokenWriter.reset && failed.mutationStarted && !failed.mutationFinished,"failed program readback prevents automatic reset")
print("PASS: PRCT stock admission, durable checkpoint, bounded WL83 erase/program framing, immediate and full readback, failure stop (simulation only).")
