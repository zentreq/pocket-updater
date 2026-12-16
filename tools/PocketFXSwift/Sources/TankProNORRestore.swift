// SPDX-License-Identifier: GPL-3.0-only
// Tank Pro v040 same-unit differential NOR restoration. No live write authorization
// in this release: independent WL83 ROM recovery and write framing are not qualified.
import Foundation

enum TankProNORRestore {
    static let size = TankProPhysical.size, sector = TankProPhysical.chunk, jedec = 0xc84017
    // Deliberately not a CLI flag, user default, preference, or environment variable.
    // Review independent board ROM entry and the exact WL83 write protocol before changing.
    static let hardwareWritesEnabled = false
    static let lockReason = "Physical writes locked: independent ROM recovery and WL83 write framing are not yet hardware-verified."
    // Boot/config, device-specific VM/BTIF/SNAPSHOT and key_mac are read-only.
    // v040 primary app area and reviewed USR/EXT_RESERVED regions only.
    static func writable(_ a:Int)->Bool {
        guard a >= 0, a <= size-sector, a % sector == 0 else{return false}
        return (a>=0x5000 && a<0x13c000) || (a>=0x204000 && a<0x7ff000)
    }
    static func requireHardwareWrite()throws {
        guard hardwareWritesEnabled else{throw FXError(lockReason)}
    }
    struct Snapshot {
        let bytes:Data, sha256:String
        fileprivate init(_ b:Data) {bytes=b;sha256=TankProPhysical.sha(b)}
    }
    static func verifiedPair(_ a:Data,_ b:Data,deviceID:Int,config:[UInt8]?=nil)throws->Snapshot {
        guard deviceID==jedec,a.count==size,b.count==size,a==b,
              let first=a.first,a.contains(where:{$0 != first}) else{throw FXError("Restore requires two matching, nonblank 8 MiB GigaDevice C84017 reads.")}
        let cfg=try TankProPhysical.bootConfig(Array(a.prefix(0x5000)))
        if let config=config, cfg != config {throw FXError("Restore boot configuration differs from reviewed stock.")}
        return Snapshot(a)
    }
    static func load(_ folder:URL)throws->Snapshot {
        let p=TankProPhysical.self
        guard folder.standardizedFileURL.path==folder.resolvingSymlinksInPath().path else{throw FXError("Select the original backup folder, not a symlink.")}
        guard !FileManager.default.fileExists(atPath:folder.appendingPathComponent("UNVERIFIED.txt").path) else{throw FXError("Backup is marked unverified.")}
        let meta=try p.readFile(folder.appendingPathComponent("tank-pro-physical.json"),maximum:65536)
        guard let m=try JSONSerialization.jsonObject(with:meta) as? [String:Any],
              m["kind"] as? String=="tank-pro-physical-nor-v1",
              m["flash_size"] as? Int==size,m["raw_physical_flash"] as? Bool==true,
              m["read_count"] as? Int==2,m["reads_match"] as? Bool==true,
              m["jedec"] as? String=="c84017",m["rom_vendor"] as? String=="WL83",
              m["rom_product"] as? String=="UBOOT1.00",m["usb_vid"] as? String=="4c4a",m["usb_pid"] as? String=="2942",
              m["loader_sha256"] as? String==p.loaderSHA,m["stock_sha256"] as? String==p.stockSHA,
              m["compiled_config_matches"] as? Bool==true,m["verified_ram_patches"] as? Int==7,
              m["rom_transform"] as? String=="both",
              m["looper_nand_included"] as? Bool==false,let hash=m["sha256"] as? String else{throw FXError("Restore target must be an original verified Tank Pro v040 C84017 physical backup.")}
        let a=try p.readFile(folder.appendingPathComponent("flash-1.bin"),exact:size,maximum:size)
        let b=try p.readFile(folder.appendingPathComponent("flash-2.bin"),exact:size,maximum:size)
        let snapshot=try verifiedPair(a,b,deviceID:jedec)
        guard snapshot.sha256==hash else{throw FXError("Restore backup SHA-256 differs from manifest.")}
        return snapshot
    }
    struct Plan {
        let beforeSHA:String,targetSHA:String
        let changed:[Int],blocked:[Int]
        var writableCount:Int {changed.count-blocked.count}
        var summary:String {
            if !blocked.isEmpty {return "Restore blocked: \(blocked.count) protected sector(s) differ. No partial restore."}
            if changed.isEmpty {return "The two images match in every byte. No erase or program needed."}
            return "\(changed.count) changed 4 KiB sector(s), \(size/sector-changed.count) identical. "+lockReason
        }
        func report(fresh:Bool)->[String:Any] {
            ["kind":"tank-pro-nor-restore-plan-v1","sector_size":sector,"flash_size":size,
             "jedec":"c84017","current_sha256":beforeSHA,"target_sha256":targetSHA,
             "changed_sectors":changed.map{String(format:"0x%06x",$0)},
             "blocked_sectors":blocked.map{String(format:"0x%06x",$0)},
             "changed_count":changed.count,"blocked_count":blocked.count,
             "fresh_dual_read":fresh,"live_writes_enabled":hardwareWritesEnabled,
             "same_unit_attested":false,"summary":summary]
        }
    }
    static func plan(current:Snapshot,target:Snapshot)throws->Plan {
        guard current.bytes.count==size,target.bytes.count==size else{throw FXError("Expected complete NOR images.")}
        var changed=[Int](),blocked=[Int]()
        for a in stride(from:0,to:size,by:sector) {
            let r=a..<a+sector
            if !current.bytes[r].elementsEqual(target.bytes[r]) {changed.append(a);if !writable(a){blocked.append(a)}}
        }
        return Plan(beforeSHA:current.sha256,targetSHA:target.sha256,changed:changed,blocked:blocked)
    }
    static func readAll(_ io:TankProRestoreIO,progress:(Int)->Void={_ in})throws->Data {
        guard io.restoreJEDEC==jedec,io.restoreCapacity==size else{throw FXError("Strict C84017 / 8 MiB restore target check failed.")}
        var data=Data();data.reserveCapacity(size)
        for a in stride(from:0,to:size,by:sector) {
            let b=try io.readSector(a)
            guard b.count==sector else{throw FXError("Short NOR sector read.")}
            data.append(b);progress(a+sector)
        }
        return data
    }
    // Shared transaction engine. Test transport uses NOR 1->0 programming semantics.
    // Hardware transport must separately enforce the release-locked authorization gate.
    // persist must exclusively save and independently re-read both pre-write copies before returning.
    // No implicit reset, retries, or rollback after a write error; keep ROM powered.
    static func execute(_ io:TankProRestoreIO,target:Snapshot,stockConfig:[UInt8],
                        persist:(Data,Data,Plan)throws->String,
                        willWrite:(Int)->Void={_ in},progress:(String)->Void={_ in})throws->Plan {
        let first=try readAll(io),second=try readAll(io)
        let current=try verifiedPair(first,second,deviceID:io.restoreJEDEC,config:stockConfig)
        guard try TankProPhysical.bootConfig(Array(target.bytes.prefix(0x5000)))==stockConfig else{throw FXError("Target boot config mismatch.")}
        let diff=try plan(current:current,target:target)
        guard try persist(first,second,diff)==current.sha256 else{throw FXError("Fresh dual-read rollback was not saved and verified.")}
        guard diff.blocked.isEmpty else{throw FXError("Protected sectors differ; no physical write allowed.")}
        if !diff.changed.isEmpty {
            try io.authorize(diff,target:target)
            for a in diff.changed {
                guard writable(a) else{throw FXError("Protected sector write refused.")}
                let r=a..<a+sector,wanted=Data(target.bytes[r])
                guard try io.readSector(a)==Data(current.bytes[r]) else{throw FXError("NOR changed after preflight; stop without touching this sector.")}
                willWrite(a)
                try io.eraseSector(a)
                guard try io.readSector(a)==Data(repeating:0xff,count:sector) else{throw FXError("Sector erase readback mismatch; keep ROM powered.")}
                if wanted != Data(repeating:0xff,count:sector) {try io.programSector(a,bytes:wanted)}
                guard try io.readSector(a)==wanted else{throw FXError("Sector program readback mismatch; keep ROM powered.")}
                progress(String(format:"Verified sector 0x%06x",a))
            }
        }
        let after1=try readAll(io),after2=try readAll(io)
        guard after1==target.bytes,after2==target.bytes,TankProPhysical.sha(after1)==target.sha256 else{throw FXError("Full final dual readback did not match target; do not report success.")}
        return diff
    }
}

protocol TankProRestoreIO:AnyObject {
    var restoreJEDEC:Int {get}
    var restoreCapacity:Int {get}
    func readSector(_ address:Int)throws->Data
    func authorize(_ plan:TankProNORRestore.Plan,target:TankProNORRestore.Snapshot)throws
    func eraseSector(_ address:Int)throws
    func programSector(_ address:Int,bytes:Data)throws
}
