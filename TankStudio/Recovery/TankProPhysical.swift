// SPDX-License-Identifier: GPL-3.0-only
// Tank Pro WL83 read-only physical NOR protocol, independently implemented from:
// unlikelytheorist/mvave-re (MIT), e09e4109bdf192529577d6fa2e14bb1d5dd6f217,
// tank-pro/FLASH_DUMP.md and wl83_dump.py. No vendor firmware is bundled.
import Foundation
import CryptoKit
import Darwin

enum TankProPhysical {
    static let size = 0x800000, block = 512, chunk = 4096
    // EF4017 measured upstream; C84017 documented GD25Q64E on owner\'s Tank Pro v040 PCB.
    // Exact 64-Mbit NOR IDs only; no generic density-based acceptance.
    static let supportedNOR: [Int:String] = [0xef4017:"Winbond W25Q64",0xc84017:"GigaDevice GD25Q64E"]
    static let ram = 0x103000, configAddress = 0x10BC00, end = 0x10C000
    static let loaderSize = 36032
    static let loaderSHA = "b2a48064fe659a63975a72ca5031f4b1811d1a8e7f650ea14c8d1b6a04e10461"
    static let stockSHA = "6776a69fdef4c502d9e4ce415651e648897d1872e27b7556903cb2d7733f92ec"
    static let stockSize = 1326740
    static let configOffset = 0x4450, configLength = 0x29A
    static let configCRC = 0xA34F
    static let inquiry:[UInt8] = [0x12,0,0,0,36,0]
    static func sha(_ bytes:Data)->String {SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()}
    static func le(_ n:Int,_ count:Int)->[UInt8] {(0..<count).map{UInt8(truncatingIfNeeded:n>>(8*$0))}}
    static func be(_ n:Int,_ count:Int)->[UInt8] {Array(le(n,count).reversed())}
    static func readBE(_ a:[UInt8],_ at:Int,_ count:Int)->Int {(0..<count).reduce(0){($0<<8)|Int(a[at+$1])}}
    static func crc(_ input:[UInt8],initial:Int=0)->Int {
        var c=initial
        for b in input {c ^= Int(b)<<8;for _ in 0..<8 {c=((c<<1)^((c&0x8000 != 0) ? 0x1021 : 0))&0xffff}}
        return c
    }
    static func readFile(_ url:URL, exact:Int?=nil, maximum:Int)throws->Data {
        let fd=open(url.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK)
        guard fd>=0 else{throw FXError("Cannot safely open \(url.lastPathComponent).")}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true);defer{try? handle.close()}
        var st=stat()
        guard fstat(fd,&st)==0,st.st_mode&S_IFMT==S_IFREG,st.st_size>0,st.st_size<=off_t(maximum),
              exact == nil || st.st_size==off_t(exact!) else{throw FXError("Unexpected file type or size: "+url.lastPathComponent)}
        // FileHandle.read(upToCount:) may return less than requested. Loop to EOF.
        var data=Data();data.reserveCapacity(Int(st.st_size))
        while data.count <= maximum {
            let b=try handle.read(upToCount:min(65536,maximum+1-data.count)) ?? Data()
            if b.isEmpty {break}
            data.append(b)
        }
        guard data.count==Int(st.st_size),data.count<=maximum else{throw FXError("File changed while being read.")}
        return data
    }
    // GB2312 bytes of the fixed ROM CrcDecode keystream seed ("孟黎我爱你，玉林").
    static let magic:[UInt8]=[0xc3,0xcf,0xc0,0xe8,0xce,0xd2,0xb0,0xae,0xc4,0xe3,0xa3,0xac,0xd3,0xf1,0xc1,0xd6]
    static let keystream:[UInt8] = {
        var c=crc([255,255],initial:65535)
        return (0..<block).map {i in c=crc([magic[i%magic.count]],initial:c);return UInt8(truncatingIfNeeded:c)}
    }()
    static func xor(_ a:[UInt8],_ key:[UInt8])->[UInt8] {zip(a,key).map{$0.0 ^ $0.1}}
    static func crypt(_ a:[UInt8])->[UInt8] {
        stride(from:0,to:a.count,by:block).flatMap {i in xor(Array(a[i..<min(i+block,a.count)]),keystream)}
    }
    struct Patch {let address:Int, before:[UInt8], after:[UInt8]}
    static let patches:[Patch] = [
        Patch(address:0x106198,before:[0x00,0xe8],after:[0x04,0x94]),
        Patch(address:0x10611a,before:[0x80,0xe8],after:[0x14,0x84]),
        Patch(address:0x1080ae,before:[0x07,0],after:[0xf4,0x09]),
        Patch(address:0x1080b0,before:[0x4d,0x01],after:[0xf4,0x09]),
        Patch(address:0x1080b2,before:[0x69,0x01],after:[0xf4,0x09]),
        Patch(address:0x1080b6,before:[0x84,0x01],after:[0xf4,0x09]),
        Patch(address:0x108210,before:[0x0d,0x04],after:[0x4c,0x09])
    ]
    struct Stock {let primary:Data,config:[UInt8]}
    static func bootConfig(_ image:[UInt8])throws->[UInt8] {
        guard image.count>=0x5000 else{throw FXError("Tank Pro boot area is incomplete.")}
        let entry=FirmwarePackage.decode(Array(image[0x40..<0x60]))
        guard OTA.asciiZ(Array(entry[16..<32]))=="isd_config.ini",
              crc(Array(entry.dropFirst(2)))==OTA.le(entry,0,2),
              OTA.le(entry,2,2)==configCRC,OTA.le(entry,4,4)==configOffset,
              OTA.le(entry,8,4)==configLength else{throw FXError("Tank Pro compiled configuration directory does not match the reviewed layout.")}
        let cfg=Array(image[configOffset..<configOffset+configLength])
        guard crc(cfg)==configCRC else{throw FXError("Tank Pro compiled configuration CRC mismatch.")}
        return cfg
    }
    static func stock(_ data:Data)throws->Stock {
        guard data.count==stockSize,sha(data)==stockSHA else{throw FXError("Select the exact archived Tank Pro v040 stock FWSC (SHA-256 mismatch).")}
        return try parseStock(data)
    }
    // Structural checks also exercised against an offline synthetic fixture.
    static func parseStock(_ data:Data)throws->Stock {
        let raw=Array(data)
        guard raw.count>=960 else{throw FXError("Truncated Tank Pro FWSC.")}
        var uf=[UInt8](),name=[UInt8](),ended=false
        for i in 0..<20 {
            uf += raw[i*48..<i*48+47];let mark=raw[i*48+47]
            if mark==125 {ended=true}
            else {
                let b=(Int(mark)-i-1)&255
                guard !ended,(32...126).contains(b) else{throw FXError("Invalid Tank Pro stock tag.")}
                name.append(UInt8(b))
            }
        }
        uf += raw[960...]
        let h=FirmwarePackage.decode(Array(uf.prefix(64))),n=OTA.le(h,8,2)
        guard String(bytes:name,encoding:.ascii)=="TANK PRO_040",OTA.asciiZ(Array(h[16..<32]))=="AC792N",
              OTA.le(h,4,4)==uf.count,n==10,64+n*80<=uf.count,
              crc(Array(h.dropFirst(2)))==OTA.le(h,0,2),
              crc(Array(uf[64..<64+n*80]))==OTA.le(h,2,2) else{throw FXError("Tank Pro stock wrapper or directory CRC mismatch.")}
        var primary:[UInt8]?
        for i in 0..<n {
            let at=64+i*80,e=FirmwarePackage.decode(Array(uf[at..<at+80]))
            if OTA.le(e,0,2)==0 {
                let off=OTA.le(e,8,4),len=OTA.le(e,12,4)
                guard primary==nil,off>=64+n*80,len>=0x5000,len<=size,off<=uf.count,len<=uf.count-off,
                      OTA.le(e,24,4)==0 else{throw FXError("Invalid Tank Pro primary flash member.")}
                let image=Array(uf[off..<off+len])
                guard crc(image)==OTA.le(e,4,2) else{throw FXError("Tank Pro stock primary CRC mismatch.")}
                primary=image
            }
        }
        guard let image=primary else{throw FXError("Tank Pro stock flash member not found.")}
        return Stock(primary:Data(image),config:try bootConfig(image))
    }
    static func image(_ loader:Data,config:[UInt8],prctWriter:Bool=false)throws->[UInt8] {
        guard loader.count==loaderSize,sha(loader)==loaderSHA else{throw FXError("Select the exact reviewed wl83loader.bin (SHA-256 mismatch).")}
        let raw=Array(loader),h=FirmwarePackage.decode(Array(raw.prefix(32)))
        guard Array(h.prefix(4))==Array("JLFV".utf8) else{throw FXError("Unexpected WL83 loader container.")}
        for i in 0..<2 {
            let e=FirmwarePackage.decode(Array(raw[32+i*32..<64+i*32]))
            let off=OTA.le(e,4,4),len=OTA.le(e,8,4)
            guard off>=96,off<=raw.count,len>0,len<=raw.count-off,
                  crc(Array(raw[off..<off+len]))==OTA.le(e,2,2) else{throw FXError("WL83 loader entry CRC mismatch.")}
            if i==1 && (off != 0xc0 || len != 0x8c00) {throw FXError("Unexpected WL83 loader code entry.")}
        }
        return try patched(crypt(Array(raw[0xc0..<0x8cc0])),config:config,prctWriter:prctWriter)
    }
    static func patched(_ plain:[UInt8],config:[UInt8],prctWriter:Bool=false)throws->[UInt8] {
        guard plain.count==0x8c00,config.count==configLength,crc(config)==configCRC else{throw FXError("Invalid WL83 loader or configuration dimensions.")}
        var code=plain
        for p in patches {
            let off=p.address-ram
            guard off>=0,off+p.before.count<=code.count,Array(code[off..<off+p.before.count])==p.before else{throw FXError("WL83 read-only patch preimage differs at \(String(format:"%06x",p.address)).")}
            code.replaceSubrange(off..<off+p.after.count,with:patchBytes(p,prctWriter:prctWriter))
        }
        return code+crypt(config+[UInt8](repeating:0,count:0x400-config.count))
    }
    // Keep block erase, chip erase, OTP/key and both configuration writes disabled.
    // Candidate installation restores only the documented 4 KiB erase/program handlers.
    static func patchBytes(_ p:Patch,prctWriter:Bool)->[UInt8] {
        prctWriter && [0x1080b0,0x1080b6].contains(p.address) ? p.before:p.after
    }
    static func cdb(_ op:Int,_ address:Int=0xffffffff,_ length:Int=0xffff,checksum:Int?=nil)->[UInt8] {
        var b=be(op,2)+be(address,4)+be(length,2)+[UInt8](repeating:255,count:8)
        if let checksum=checksum {b.replaceSubrange(9..<11,with:le(checksum,2))}
        return b
    }
    static func wrapper(tag:Int,cdb:[UInt8],count:Int,outgoing:Bool)->[UInt8] {
        var result=le(0x43425355,4)+le(tag,4)+le(count,4)
        result += [outgoing ? 0 : 0x80,0,UInt8(cdb.count)]
        result += cdb
        result += [UInt8](repeating:0,count:16-cdb.count)
        return result
    }
    static func status(_ status:[UInt8],tag:Int)throws {
        guard status.count==13,OTA.le(status,0,4)==0x53425355,OTA.le(status,4,4)==tag,
              OTA.le(status,8,4)==0,status[12]==0 else{throw FXError("WL83 USB status did not confirm a complete transfer.")}
    }
    static func verifyFolder(_ folder:URL)throws->String {
        guard !FileManager.default.fileExists(atPath:folder.appendingPathComponent("UNVERIFIED.txt").path) else{throw FXError("This capture was marked unverified.")}
        let meta=try readFile(folder.appendingPathComponent("tank-pro-physical.json"),maximum:65536)
        guard let m=try JSONSerialization.jsonObject(with:meta) as? [String:Any],
              m["kind"] as? String=="tank-pro-physical-nor-v1",m["flash_size"] as? Int==size,
              m["reads_match"] as? Bool==true,m["raw_physical_flash"] as? Bool==true,
              m["stock_sha256"] as? String==stockSHA,m["loader_sha256"] as? String==loaderSHA,
              m["read_count"] as? Int==2,m["restore_supported"] as? Bool==false,
              let jedec=m["jedec"] as? String,let id=Int(jedec,radix:16),
              jedec==String(format:"%06x",id),supportedNOR[id] != nil,
              let expected=m["sha256"] as? String else{throw FXError("Invalid Tank Pro physical backup manifest.")}
        let a=try readFile(folder.appendingPathComponent("flash-1.bin"),exact:size,maximum:size)
        let b=try readFile(folder.appendingPathComponent("flash-2.bin"),exact:size,maximum:size)
        guard a==b,sha(a)==expected,let initial=a.first,a.contains(where:{$0 != initial}) else{throw FXError("Tank Pro raw flash readback differs from manifest.")}
        _=try bootConfig(Array(a.prefix(0x5000)))
        return expected
    }
}

// Strict phase-aware command admission. No flash erase, program, OTP or configuration write API.
protocol WL83Pipe: AnyObject {
    func send(_ bytes:[UInt8], timeout:Int)throws
    func receive(_ count:Int,timeout:Int)throws->[UInt8]
}
final class WL83Reader {
    enum Phase {case rom, loader, done}
    private(set) var phase:Phase = .rom
    private var tag=0, identified=false, verifiedUpload=false, flashReady=false
    private(set) var jedec=0, buffer=0
    private let prctWriter:Bool
    private var authorized:[Int:Data]=[:], erased:Int?
    private(set) var mutationStarted=false
    private(set) var mutationFinished=false
    let pipe:WL83Pipe, deadline:TimeInterval
    init(_ pipe:WL83Pipe,deadline:TimeInterval=ProcessInfo.processInfo.systemUptime+600,prctWriter:Bool=false){self.pipe=pipe;self.deadline=deadline;self.prctWriter=prctWriter}
    static func admit(_ command:[UInt8],count:Int,outgoing:[UInt8]?,phase:Phase,identified:Bool,upload:Bool,flashReady:Bool,buffer:Int,authorizedSector:Int?=nil,approvedPayload:Data?=nil)throws {
        let p=TankProPhysical.self
        if phase == .rom && !identified && command==p.inquiry && count==36 && outgoing==nil{return}
        guard identified,phase != .done,command.count==16,count>0,count<=p.chunk else{throw FXError("Blocked malformed or out-of-phase WL83 command.")}
        let op=p.readBE(command,0,2),a=p.readBE(command,2,4),n=p.readBE(command,6,2)
        let within=a>=p.ram && a<=p.end && n>0 && n<=p.end-a
        if phase == .rom {
            if op==0xfb06,let data=outgoing,within,a%p.block==0,n==p.block,data.count==count,count==n,
               command==p.cdb(op,a,n,checksum:p.crc(data)){return}
            if op==0xfd07,outgoing==nil,within,n<=p.block,count==n,command==p.cdb(op,a,n){return}
            if op==0xfb08,upload,outgoing==nil,count==16,command==p.cdb(op,p.ram,1){return}
        } else if phase == .loader && outgoing==nil {
            if [0xfc0a,0xfc0b,0xfc14].contains(op),count==16,command==p.cdb(op){return}
            if op==0xfd07,within,n<=p.block,count==n,command==p.cdb(op,a,n){return}
            if op==0xfd05,flashReady,n==count,n<=buffer,n<=p.chunk,a>=0,a<=p.size,n<=p.size-a,
               a%p.chunk==0,n==p.chunk,command==p.cdb(op,a,n){return}
            if op==0xfc0c,count==16,command==p.cdb(op,200){return}
        }
        // Only the exact sector chosen by the transaction planner can be mutated.
        if phase == .loader, flashReady, let sector=authorizedSector, sector==a,
           a>=PRCT.appStart,a<PRCT.size,a%p.chunk==0,buffer>=p.chunk {
            if op==0xfb01,outgoing==nil,count==16,command==p.cdb(op,a){return}
            if op==0xfb04,let data=outgoing,let expected=approvedPayload,n==p.chunk,count==n,
               Data(data)==expected,expected.count==n,command==p.cdb(op,a,n){return}
        }
        throw FXError("Blocked command outside the approved WL83 procedure.")
    }
    private func transact(_ c:[UInt8],count:Int,outgoing:[UInt8]?=nil,timeout:Int=5000,reset:Bool=false,authorizedSector:Int?=nil,approvedPayload:Data?=nil)throws->[UInt8] {
        let p=TankProPhysical.self
        try Self.admit(c,count:count,outgoing:outgoing,phase:phase,identified:identified,upload:verifiedUpload,flashReady:flashReady,buffer:buffer,authorizedSector:authorizedSector,approvedPayload:approvedPayload)
        guard reset || ProcessInfo.processInfo.systemUptime<=deadline else{throw FXError("WL83 physical backup timed out.")}
        tag=tag%0xffffffff+1
        try pipe.send(p.wrapper(tag:tag,cdb:c,count:count,outgoing:outgoing != nil),timeout:timeout)
        // Reset disconnects before a reply on the measured device. Never retry.
        if reset {phase = .done}
        do {
            let result:[UInt8]
            if let d=outgoing {try pipe.send(d,timeout:timeout);result=[]}
            else {result=try pipe.receive(count,timeout:timeout);guard result.count==count else{throw FXError("Short WL83 USB data read.")}}
            try p.status(pipe.receive(13,timeout:timeout),tag:tag)
            return result
        } catch {if reset{return []};throw error}
    }
    private func readRAM(_ a:Int,_ n:Int)throws->[UInt8] {try transact(TankProPhysical.cdb(0xfd07,a,n),count:n)}
    private func writeRAM(_ a:Int,_ data:[UInt8])throws {
        let p=TankProPhysical.self
        _=try transact(p.cdb(0xfb06,a,data.count,checksum:p.crc(data)),count:data.count,outgoing:data)
    }
    private func reply(_ op:Int)throws->[UInt8] {
        let r=try transact(TankProPhysical.cdb(op),count:16)
        guard Array(r.prefix(2))==TankProPhysical.be(op,2) else{throw FXError("Unexpected WL83 loader reply.")}
        return r
    }
    func start(_ image:[UInt8],progress:(String)->Void)throws {
        let p=TankProPhysical.self
        guard phase == .rom,!identified,image.count==p.end-p.ram else{throw FXError("Invalid WL83 RAM upload state.")}
        let inquiry=try transact(p.inquiry,count:36)
        func field(_ range:Range<Int>)->String {String(bytes:inquiry[range],encoding:.ascii)?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""}
        guard field(8..<16)=="WL83",field(16..<32)=="UBOOT1.00",field(32..<36)=="1.00" else{throw FXError("Not the exact WL83 UBOOT1.00 ROM. No RAM upload performed.")}
        identified=true
        progress("Verified WL83 ROM; testing RAM-only transform…")
        let pattern=Array(SHA256.hash(data:Data("wl83 transform test".utf8)))
        let test=(0..<16).flatMap{_ in pattern}
        try writeRAM(p.configAddress,test)
        let whole=try readRAM(p.configAddress,p.block),half=try readRAM(p.configAddress+256,256)
        let expectedHalf=p.xor(p.xor(Array(test.suffix(256)),Array(p.keystream.suffix(256))),Array(p.keystream.prefix(256)))
        guard whole==test,half==expectedHalf else{throw FXError("Unexpected WL83 ROM RAM transform. Stopping before jump.")}
        progress(prctWriter ? "Uploading and verifying bounded PRCT RAM loader…":"Uploading and verifying patched read-only RAM loader…")
        for o in stride(from:0,to:image.count,by:p.block) {try writeRAM(p.ram+o,p.crypt(Array(image[o..<o+p.block])))}
        for o in stride(from:0,to:image.count,by:p.block) {
            guard try readRAM(p.ram+o,p.block)==p.crypt(Array(image[o..<o+p.block])) else{throw FXError("WL83 RAM readback mismatch; no jump performed.")}
        }
        verifiedUpload=true
        let jump=try transact(p.cdb(0xfb08,p.ram,1),count:16,timeout:15000)
        guard Array(jump.prefix(2))==[0xfb,0x08] else{throw FXError("WL83 loader jump was not acknowledged.")}
        phase = .loader
        for patch in p.patches {
            guard try readRAM(patch.address,patch.after.count)==p.patchBytes(patch,prctWriter:prctWriter) else{throw FXError("WL83 safety patch not confirmed live.")}
        }
        let info=try reply(0xfc0a),id=try reply(0xfc0b)
        let chip=OTA.le(info,4,4)
        guard info[2]==3,let model=p.supportedNOR[chip],
              Array(id[2..<5])==p.be(chip>>8,3) else{throw FXError("Unreviewed Tank Pro NOR type or inconsistent JEDEC ID (reported \(String(format:"%06x",chip))); expected EF4017 or C84017. No flash read started.")}
        let buf=try reply(0xfc14)
        buffer=p.readBE(buf,2,4)
        guard buffer>=p.chunk,buffer<=0x8000 else{throw FXError("Unsupported WL83 loader buffer size.")}
        jedec=chip;flashReady=true
        progress("Confirmed 8 MiB \(model) NOR (\(String(format:"%06x",chip))) and all seven RAM handler checks.")
    }
    func read(_ address:Int)throws->Data {
        Data(try transact(TankProPhysical.cdb(0xfd05,address,TankProPhysical.chunk),count:TankProPhysical.chunk,timeout:10000))
    }
    // Never call from the backup path; authorization is per-session and one-shot.
    func authorizePRCT(_ plan:PRCTInstaller.Plan)throws {
        guard prctWriter,phase == .loader,flashReady,jedec==PRCTInstaller.jedec,
              !mutationStarted,!mutationFinished,authorized.isEmpty,!plan.changed.isEmpty,
              plan.changed.allSatisfy({PRCTInstaller.writable($0,limit:plan.limit)}) else {
            throw FXError("PRCT write admission failed.")
        }
        authorized=Dictionary(uniqueKeysWithValues:plan.changed.map{($0,Data(plan.expected[$0..<$0+TankProPhysical.chunk]))})
    }
    func erasePRCT(_ address:Int)throws {
        guard prctWriter,erased==nil,authorized.keys.min()==address else{throw FXError("Unexpected PRCT sector erase.")}
        mutationStarted=true
        let r=try transact(TankProPhysical.cdb(0xfb01,address),count:16,timeout:20000,authorizedSector:address)
        guard Array(r.prefix(2))==[0xfb,0x01] else{throw FXError("Sector erase acknowledgement mismatch.")}
        erased=address
    }
    func programPRCT(_ address:Int,bytes:Data)throws {
        guard prctWriter,erased==address,authorized[address]==bytes else{throw FXError("Unexpected PRCT sector program.")}
        _=try transact(TankProPhysical.cdb(0xfb04,address,bytes.count),count:bytes.count,outgoing:Array(bytes),timeout:20000,authorizedSector:address,approvedPayload:bytes)
    }
    func completePRCTSector(_ address:Int,readback:Data)throws {
        guard erased==address,authorized[address]==readback else{throw FXError("PRCT sector verification failed.")}
        authorized.removeValue(forKey:address);erased=nil
    }
    func completePRCT(_ verified:Bool)throws {
        guard prctWriter,verified,authorized.isEmpty,erased==nil else{throw FXError("PRCT final verification failed.")}
        mutationFinished=true
    }
    func reset()throws {
        guard !mutationStarted || mutationFinished else{throw FXError("Write failed or incomplete: keep WL83 ROM powered; automatic reset blocked.")}
        if phase == .loader {_=try transact(TankProPhysical.cdb(0xfc0c,200),count:16,timeout:2000,reset:true)}
    }
}

