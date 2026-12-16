// SPDX-License-Identifier: GPL-3.0-only
// Application-area builder and sector policy adapted from GHR AMBIENT 0.11,
// GerbilHamster Records, tankg_flash.cs, pinned e59e7adeaa8c939edfa4d2c41ab1b2439c78eaa0.
import Foundation
import Darwin

struct TankInstallArguments {
    let restore:Bool, testStock:Bool, output:URL, source:URL, identity:String, hash:String
    init(_ args:[String])throws {
        guard args.count==9,["--tank-install","--tank-restore","--tank-test-stock"].contains(args[0]),
              args[1]=="--output",args[2].hasPrefix("/"),args[3]=="--identity",
              TankGBackup.supported(args[4]),args[5]=="--source",args[6].hasPrefix("/"),
              args[2] != args[6],args[7]=="--sha256",args[8].range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
              args.allSatisfy({!$0.utf8.contains(0)}) else{throw FXError("Invalid Tank same-unit install/restore arguments.")}
        testStock=args[0]=="--tank-test-stock";restore=args[0] != "--tank-install";output=URL(fileURLWithPath:args[2],isDirectory:true)
        identity=args[4];source=URL(fileURLWithPath:args[6],isDirectory:true);hash=args[8]
    }
}

struct TankInstallSource {
    let stock:Data, identity:String, flashID:Int
    private struct Manifest:Decodable {
        let schema:Int,kind:String,original_identity:String,flash_size:Int,sha256:String,files:[String],loader_git_blob:String,reads_match:Bool,flash_id:String
    }
    private static func read(_ url:URL,max:Int)throws->Data {
        let fd=open(url.path,O_RDONLY|O_NOFOLLOW)
        guard fd>=0 else{throw FXError("Cannot safely open Tank backup file \(url.lastPathComponent).")}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer{try? handle.close()}
        var st=stat()
        guard fstat(fd,&st)==0, st.st_mode & S_IFMT == S_IFREG, st.st_size>0, st.st_size<=off_t(max) else {
            throw FXError("Invalid Tank backup file size or type.")
        }
        let bytes=try handle.read(upToCount:max+1) ?? Data()
        guard bytes.count==Int(st.st_size) else{throw FXError("Tank backup file changed.")}
        return bytes
    }
    static func load(_ args:TankInstallArguments)throws->TankInstallSource {
        let dir=args.source.standardizedFileURL, values=try dir.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard values.isDirectory==true,values.isSymbolicLink != true,
              dir.resolvingSymlinksInPath().path==dir.path,
              dir.path != args.output.standardizedFileURL.path else{throw FXError("Choose the original extracted, non-symlink backup folder.")}
        let m=try JSONDecoder().decode(Manifest.self,from:read(dir.appendingPathComponent("manifest.json"),max:65536))
        guard m.schema==1,m.kind=="pocketfx-original-flash",m.original_identity==args.identity,
              m.flash_size==TankGBackup.size,m.sha256==args.hash,m.files==["flash-1.bin","flash-2.bin"],
              m.reads_match,m.loader_git_blob==ROMBackup.readerBlob,
              let id=Int(m.flash_id,radix:16),id & 255 == 0x14 else{throw FXError("Tank backup manifest or identity mismatch.")}
        let a=try read(dir.appendingPathComponent("flash-1.bin"),max:TankGBackup.size)
        let b=try read(dir.appendingPathComponent("flash-2.bin"),max:TankGBackup.size)
        let export=try read(dir.appendingPathComponent("flash_full_1MiB.bin"),max:TankGBackup.size)
        let sums=try read(dir.appendingPathComponent("SHA256SUMS.txt"),max:1024)
        guard a.count==TankGBackup.size,a==b,a==export,ROMBackup.sha256(a)==args.hash,
              String(data:sums,encoding:.utf8)?.trimmingCharacters(in:.whitespacesAndNewlines)==args.hash+" *flash_full_1MiB.bin" else {
            throw FXError("Tank backup does not match all independent files and the approved SHA-256.")
        }
        let layout=try TankGBackup.layout(a)
        let payload=Data(layout.plain[layout.app..<layout.cfg])
        let identities=TankGBackup.bassV2(args.identity) ? ["TANK-Bv2_099","TANK-B2_099"] : [args.identity]
        guard identities.contains(where:{payload.range(of:Data($0.utf8)) != nil}) else{throw FXError("Stock application identity does not match the selected Tank revision.")}
        return TankInstallSource(stock:a,identity:args.identity,flashID:id)
    }
}

struct TankWritePlan {
    static let lo=0x4000, hi=0x7B000, sector=4096, vmEnd=0xBD000
    static let appHash="cf8cef6c78438eea8b2d33608a51464397ee104e02500df74ddbebbd53350d16"
    let current:Data, target:Data, sectors:[Int]
    private init(current:Data,target:Data,sectors:[Int]){self.current=current;self.target=target;self.sectors=sectors}

    // Exact 0.11 payload only; no arbitrary firmware path or revision guessing.
    static func verifyApp(_ app:Data)throws {
        guard app.count==24764,ROMBackup.sha256(app)==appHash,
              Array(app.prefix(4))==[0x04,0x81,0x80,0x00] else{throw FXError("Pinned GHR AMBIENT 0.11 application fingerprint mismatch.")}
    }
    // Pure offline image construction. All factory offsets stay fixed; check
    // decoded result independently and forbid changes beyond app data and CRCs.
    static func buildArea(stock:Data,app:Data,key:Int)throws->Data {
        let f=try TankGBackup.layout(stock,liveKey:key)
        guard app.count>=4,app.count<=f.appSize,Array(app.prefix(4))==[0x04,0x81,0x80,0x00] else{throw FXError("GHR app does not fit the validated v2 factory slot.")}
        var w=Array(f.plain.prefix(f.used))
        w.replaceSubrange(f.app..<f.cfg,with:repeatElement(UInt8(0xff),count:f.appSize))
        w.replaceSubrange(f.app..<f.app+app.count,with:app)
        func putEntry(_ at:Int,_ payloadCRC:Int) {
            var e=Array(f.plain[at..<at+32])
            e.replaceSubrange(2..<4,with:ROMBackup.le(payloadCRC,2))
            e.replaceSubrange(0..<2,with:ROMBackup.le(TankGBackup.crc(e[2..<32]),2))
            w.replaceSubrange(at..<at+32,with:e)
        }
        putEntry(32,TankGBackup.crc(w[f.app..<f.cfg]))
        putEntry(64,TankGBackup.crc(w[f.cfg..<f.end]))
        putEntry(0,TankGBackup.crc(w[32..<f.end]))
        w.replaceSubrange(f.end..<f.used,with:f.plain[f.end..<f.used])
        var area=Data(stock[lo..<hi])
        area.replaceSubrange(0..<w.count,with:TankGBackup.sfc(w[...],key:key))
        var candidate=stock;candidate.replaceSubrange(lo..<hi,with:area)
        let g=try TankGBackup.layout(candidate,liveKey:key,allowCustom:true)
        guard g.custom,g.app==f.app,g.appSize==f.appSize,g.cfg==f.cfg,g.cfgSize==f.cfgSize,g.end==f.end,g.used==f.used,
              Data(g.plain[f.app..<f.app+app.count])==app,g.plain[(f.app+app.count)..<f.cfg].allSatisfy({$0==0xff}) else {
            throw FXError("Reconstructed GHR application does not decode as expected.")
        }
        for i in 0..<f.used {
            let changeable=(i>=f.app && i<f.cfg) || (i<4) || (i>=32 && i<36)
            if !changeable && g.plain[i] != f.plain[i]{throw FXError("Reconstructed application unexpectedly changes stock configuration.")}
        }
        guard Data(area[f.used..<area.count])==Data(stock[(lo+f.used)..<hi]) else{throw FXError("Tank application tail changed.")}
        return area
    }
    static func make(stock:Data,current:Data,app:Data,key:Int,restore:Bool)throws->TankWritePlan {
        try verifyApp(app)
        guard stock.count==TankGBackup.size,current.count==stock.count else{throw FXError("Unexpected Tank flash size.")}
        let ghr=try buildArea(stock:stock,app:app,key:key)
        // Compare all protected bytes except dynamic VM/settings. VM is never written.
        guard current[0..<lo]==stock[0..<lo],current[vmEnd..<stock.count]==stock[vmEnd..<stock.count] else{throw FXError("Connected Tank differs outside application and dynamic settings. Refusing cross-unit write.")}
        let original=Data(stock[lo..<hi]),live=Data(current[lo..<hi])
        if restore {
            // Recover an interrupted app-area write from ROM only with same-unit key,
            // protected bytes and original backup; unrelated valid firmware is refused.
            if live != original && live != ghr,
               (try? TankGBackup.layout(current,liveKey:key,allowCustom:true)) != nil {
                throw FXError("Connected Tank has a different valid firmware; not an original or pinned GHR image.")
            }
        } else {
            guard live==original || live==ghr else{throw FXError("Install requires the exact original/pinned GHR app area. Restore interrupted installations first.")}
        }
        var target=current
        target.replaceSubrange(lo..<hi,with:restore ? original : ghr)
        var sectors=stride(from:lo,to:hi,by:sector).filter{current[$0..<($0+sector)] != target[$0..<($0+sector)]}
        if !sectors.isEmpty && !sectors.contains(lo){sectors.insert(lo,at:0)}
        return TankWritePlan(current:current,target:target,sectors:sectors)
    }
    // An explicitly requested physical stock-write test. The complete live app must
    // equal the same-unit backup; we deliberately erase and restore only the original
    // directory sector plus the first complete, nonblank sector inside app.bin.
    // The target is the *entire unchanged live image*, with no custom payload needed.
    static func makeStockTest(stock:Data,current:Data,key:Int)throws->TankWritePlan {
        guard stock.count==TankGBackup.size,current.count==stock.count else{throw FXError("Unexpected Tank flash size.")}
        let layout=try TankGBackup.layout(stock,liveKey:key)
        guard current[0..<hi]==stock[0..<hi],current[vmEnd..<stock.count]==stock[vmEnd..<stock.count] else {
            throw FXError("Stock test requires the exact original application and matching protected regions. No write started.")
        }
        let appStart=lo+layout.app,appEnd=lo+layout.cfg
        let first=((appStart+sector-1)/sector)*sector
        let blank=Data(repeating:0xff,count:sector)
        guard Data(current[lo..<lo+sector]) != blank,
              let address=stride(from:max(first,lo+sector),to:appEnd,by:sector).first(where:{a in
                 a<=appEnd-sector && a<=hi-sector && Data(current[a..<a+sector]) != blank
              }) else{throw FXError("Stock test could not find a complete nonblank application sector. No write started.")}
        return TankWritePlan(current:current,target:current,sectors:[lo,address])
    }
    func permitsSector(_ addr:Int)->Bool {addr>=Self.lo && addr<=Self.hi-Self.sector && addr%Self.sector==0 && sectors.contains(addr)}
    func targetSector(_ addr:Int)->Data {
        guard permitsSector(addr) else{return Data()}
        return Data(target[addr..<addr+Self.sector])
    }
    // Directory erased first and programmed last; all data is read back.
    // A transport failure stops immediately; never retry an uncertain command.
    func apply(read:(Int)throws->Data,erase:(Int)throws->Void,write:(Int,Data)throws->Void,
               progress:(Int,Int)->Void)throws {
        if sectors.isEmpty{return}
        let blank=Data(repeating:0xff,count:Self.sector)
        func eraseChecked(_ addr:Int)throws{
            guard permitsSector(addr) else{throw FXError("Sector outside Tank plan.")}
            try erase(addr)
            guard try read(addr)==blank else{throw FXError("Tank sector erase readback mismatch. Keep power connected.")}
        }
        func programChecked(_ addr:Int)throws {
            let wanted=targetSector(addr)
            if wanted != blank{try write(addr,wanted)}
            guard try read(addr)==wanted else{throw FXError("Tank sector program readback mismatch. Keep power connected.")}
        }
        try eraseChecked(Self.lo)
        var done=0
        for addr in sectors where addr != Self.lo {try eraseChecked(addr);try programChecked(addr);done+=1;progress(done,sectors.count)}
        guard try read(Self.lo)==blank else{throw FXError("Tank directory no longer blank.")}
        try programChecked(Self.lo);progress(sectors.count,sectors.count)
    }
}

enum TankNativeJob {
    static func run(args:TankInstallArguments,source:TankInstallSource,app:Data,reader:ROMReader,bulk:ROMBulk,flashID:Int)throws {
        if !args.testStock { try TankWritePlan.verifyApp(app) }
        guard source.identity==args.identity,flashID==source.flashID,reader.flashSize==TankGBackup.size,let key=reader.tankKey else{throw FXError("Tank live flash ID, model or key mismatch. No flash write started.")}
        _=try TankGBackup.layout(source.stock,liveKey:key)
        let owner=try ROMFiles.validate(args.output)
        let deadline=ProcessInfo.processInfo.systemUptime+1200
        func timeCheck()throws {if ProcessInfo.processInfo.systemUptime>deadline{throw FXError("Tank operation timed out; keep the device powered and inspect the rollback folder.")}}
        func readRange(_ start:Int,_ count:Int)throws->Data {
            var data=Data();data.reserveCapacity(count)
            for address in stride(from:start,to:start+count,by:ROMBackup.chunk){try timeCheck();let n=min(ROMBackup.chunk,start+count-address);let b=try reader.read(address,n);guard b.count==n else{throw FXError("Incomplete Tank flash read.")};data.append(contentsOf:b)}
            return data
        }
        func readAll(_ label:String,_ base:Double,_ scale:Double)throws->Data {
            var d=Data();d.reserveCapacity(TankGBackup.size)
            for a in stride(from:0,to:TankGBackup.size,by:32768) {
                d.append(try readRange(a,32768))
                ROMBackup.emit("progress",["message":label,"fraction":base+scale*Double(a+32768)/Double(TankGBackup.size)])
            }
            return d
        }
        func save(_ name:String,_ data:Data)throws {
            let url=args.output.appendingPathComponent(name),handle=try ROMFiles.exclusive(url,owner:owner)
            defer{try? handle.close()}
            try handle.write(contentsOf:data);try handle.synchronize();try handle.close()
            guard try Data(contentsOf:url)==data else{throw FXError("Tank rollback file readback failed.")}
        }
        let a=try readAll("Pre-write flash read 1/2",0,0.12)
        try save("prewrite-1.bin",a)
        let b=try readAll("Pre-write flash read 2/2",0.12,0.12)
        try save("prewrite-2.bin",b)
        guard a==b else{throw FXError("Pre-write reads differ. No flash write started.")}
        let plan:TankWritePlan
        if args.testStock {
            plan=try TankWritePlan.makeStockTest(stock:source.stock,current:a,key:key)
            guard plan.sectors.count==2,plan.target==a else{throw FXError("Stock test must rewrite exactly two sectors without changing any bytes.")}
        }else{plan=try TankWritePlan.make(stock:source.stock,current:a,app:app,key:key,restore:args.restore)}
        let metadata:[String:Any]=["kind":"tank-app-area-rollback","stock_identity":source.identity,"original_stock_sha256":args.hash,
            "prewrite_sha256":ROMBackup.sha256(a),"planned_result_sha256":ROMBackup.sha256(plan.target),"sector_count":plan.sectors.count,
            "restore":args.restore,"stock_test":args.testStock,"sector_offsets":plan.sectors,"physical_flash_size":TankGBackup.size,"reads_match":true]
        try save("rollback.json",JSONSerialization.data(withJSONObject:metadata,options:[.prettyPrinted,.sortedKeys]))
        ROMBackup.emit("rollback_saved",["sectors":plan.sectors.count])
        if !plan.sectors.isEmpty {
            let buffer=try bulk.tankBufferSize()
            guard (4096...32768).contains(buffer) else{throw FXError("Tank loader write buffer not verified. No flash write started.")}
            ROMBackup.emit("write_started",["sectors":plan.sectors.count])
            try plan.apply(read:{try readRange($0,TankWritePlan.sector)},erase:{try timeCheck();try bulk.tankErase($0,plan:plan)},write:{try timeCheck();try bulk.tankProgram($0,data:$1,plan:plan)}){done,total in
                ROMBackup.emit("progress",["message":"Verified Tank application sectors \(done)/\(total)","fraction":0.24+0.52*Double(done)/Double(total)])
            }
        }
        let after=try readAll("Readback 1/2",0.76,0.12)
        try save("postwrite-1.bin",after)
        let second=try readAll("Readback 2/2",0.88,0.12)
        try save("postwrite-2.bin",second)
        guard after==plan.target,second==after else{throw FXError("Tank final full-flash readback differs. Keep power connected; use same-unit ROM restore.")}
        _=try TankGBackup.layout(after,liveKey:key,allowCustom:!args.restore)
        try save("verified-result.json",JSONSerialization.data(withJSONObject:["sha256":ROMBackup.sha256(after),"restore":args.restore,"stock_test":args.testStock,"sector_count":plan.sectors.count,"unchanged_from_prewrite":after==a,"readback_matches":true,"application_area_only":true],options:[.prettyPrinted,.sortedKeys]))
        ROMBackup.emit("complete",["sha256":ROMBackup.sha256(after),"restore":args.restore,"stock_test":args.testStock,"sector_count":plan.sectors.count,"folder":args.output.path])
    }
}
