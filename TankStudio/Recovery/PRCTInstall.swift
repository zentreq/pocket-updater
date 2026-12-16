// SPDX-License-Identifier: GPL-3.0-only
// Original PRCT transaction, based on Pocket Updater's TankProNORRestore:
// fresh dual read, durable checkpoint, sector comparison, local and full verification.
import Foundation

enum PRCTInstaller {
    static let jedec=0xc84017, size=TankProPhysical.size, sector=TankProPhysical.chunk
    // Release gate: hardware framing and independent ROM re-entry must be qualified.
    static let hardwareWritesEnabled = ProcessInfo.processInfo.environment["TANK_STUDIO_EXPERIMENTAL_FLASH"] == "I_ACCEPT_HARDWARE_RISK"
    static let lockReason="Experimental physical writes are disabled. They require a deliberate TANK_STUDIO_EXPERIMENTAL_FLASH=I_ACCEPT_HARDWARE_RISK launch, independent ROM re-entry, and a fresh matching dry run."
    static func writable(_ a:Int,limit:Int)->Bool {
        a>=PRCT.appStart && a%sector==0 && limit<=PRCT.size && a<=limit-sector
    }
    struct Plan {
        let before:Data, expected:Data, imageSHA:String, limit:Int, changed:[Int]
        var beforeSHA:String {TankProPhysical.sha(before)}
        var expectedSHA:String {TankProPhysical.sha(expected)}
        var manifest:[String:Any] {
            ["kind":"tank-pro-prct-plan-v1","jedec":"c84017","flash_size":size,
             "sector_size":sector,"image_sha256":imageSHA,"before_sha256":beforeSHA,
             "expected_sha256":expectedSHA,"changed_count":changed.count,
             "changed_sectors":changed.map{String(format:"0x%06x",$0)},
             "writable_start":PRCT.appStart,"writable_end_exclusive":limit,
             "fresh_dual_read":true,"live_writes_enabled":hardwareWritesEnabled,
             "nand_included":false]
        }
    }
    static func prepare(first:Data,second:Data,deviceID:Int,stock:TankProPhysical.Stock,
                        image:Data,expectedImageSHA:String)throws->Plan {
        guard deviceID==jedec,first.count==size,second.count==size,first==second,
              let initial=first.first,first.contains(where:{$0 != initial}) else{
            throw FXError("PRCT requires two identical nonblank 8 MiB GigaDevice C84017 reads.")
        }
        guard stock.primary.count>=PRCT.size,stock.primary.count<=size,
              first.prefix(stock.primary.count)==stock.primary,
              try TankProPhysical.bootConfig(Array(first.prefix(PRCT.appStart)))==stock.config else{
            throw FXError("Current primary is not byte-exact archived stock v040. Restore stock before installation; BOOT2PROBE is not stock.")
        }
        let report=try PRCT.inspect(image,reference:stock.primary)
        guard report.sha==expectedImageSHA,report.stockCompatible else{
            throw FXError("PRCT SHA changed or boot/protected tail differs from stock.")
        }
        let limit=(PRCT.appStart+report.area+sector-1)&(~(sector-1))
        guard limit>PRCT.appStart,limit<=PRCT.size else{throw FXError("PRCT application exceeds reviewed window.")}
        var expected=first
        expected.replaceSubrange(PRCT.appStart..<limit,with:image[PRCT.appStart..<limit])
        let changed=stride(from:0,to:size,by:sector).filter{a in
            !first[a..<a+sector].elementsEqual(expected[a..<a+sector])
        }
        guard changed.allSatisfy({writable($0,limit:limit)}),
              expected.prefix(PRCT.size)==image else{throw FXError("PRCT would touch protected bytes.")}
        return Plan(before:first,expected:expected,imageSHA:report.sha,limit:limit,changed:changed)
    }
    static func readAll(_ read:(Int)throws->Data,progress:(Int)->Void={_ in})throws->Data {
        var result=Data();result.reserveCapacity(size)
        for a in stride(from:0,to:size,by:sector) {
            let b=try read(a);guard b.count==sector else{throw FXError("Short NOR sector read.")}
            result.append(b);progress(a+sector)
        }
        return result
    }
    // persist must finish and independently reread both backup files before any write.
    // The transaction deliberately avoids retries, automatic rollback or erase-all.
    static func apply(_ plan:Plan,io:PRCTWriteIO,
                      persist:()throws->String,progress:(String)->Void={_ in})throws {
        guard try persist()==plan.beforeSHA else{throw FXError("Fresh pre-write dual backup not durably verified.")}
        if !plan.changed.isEmpty {
            try io.authorizePRCT(plan)
            for a in plan.changed {
                guard writable(a,limit:plan.limit) else{throw FXError("Protected sector write refused.")}
                let r=a..<a+sector,wanted=Data(plan.expected[r])
                guard try io.read(a)==Data(plan.before[r]) else{throw FXError("NOR changed after preflight.")}
                progress(String(format:"Writing sector 0x%06x",a))
                try io.erasePRCT(a)
                let blank=Data(repeating:0xff,count:sector)
                guard try io.read(a)==blank else{throw FXError("Erase readback failed; keep ROM powered.")}
                if wanted != blank {try io.programPRCT(a,bytes:wanted)}
                let actual=try io.read(a)
                guard actual==wanted else{throw FXError("Program readback failed; keep ROM powered.")}
                try io.completePRCTSector(a,readback:actual)
                progress(String(format:"Verified sector 0x%06x",a))
            }
        }
        for pass in 1...2 {
            progress("Full final NOR verification pass \(pass)/2")
            let actual=try readAll(io.read)
            guard actual==plan.expected,TankProPhysical.sha(actual)==plan.expectedSHA else{
                throw FXError("Full NOR verification failed; keep ROM powered.")
            }
        }
        try io.completePRCT(true)
    }
}
protocol PRCTWriteIO:AnyObject {
    func read(_ address:Int)throws->Data
    func authorizePRCT(_ plan:PRCTInstaller.Plan)throws
    func erasePRCT(_ address:Int)throws
    func programPRCT(_ address:Int,bytes:Data)throws
    func completePRCTSector(_ address:Int,readback:Data)throws
    func completePRCT(_ verified:Bool)throws
}
extension WL83Reader:PRCTWriteIO {}
