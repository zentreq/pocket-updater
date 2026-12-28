// SPDX-License-Identifier: GPL-3.0-only
import Foundation

var checks = 0
func check(_ value: Bool, _ label: String) { precondition(value,label); checks += 1 }
func reject(_ label: String, _ block: () throws -> Void) {
    do { try block(); fatalError("Expected rejection: \(label)") } catch { checks += 1 }
}
final class FlashFixture: ROMCommands {
    var flashSize = 1 << 19
    var commands = [[UInt8]](), reads = 0
    var different = false, uniform = false, short = false, product = "UBOOT1.00"
    var reportedFlashID = 0xef4013
    var vendor = ""
    var image: Data?
    var keyReply = [UInt8](repeating:0,count:14)
    func transfer(_ command: [UInt8], count: Int, outgoing: [UInt8]?) throws -> [UInt8] {
        try ROMBackup.allow(command,count:count,outgoing:outgoing != nil,flashSize:flashSize)
        commands.append(command)
        if command[0] == 0x12 {
            let vendorBytes=Array(vendor.padding(toLength:8,withPad:" ",startingAt:0).utf8)
            let productBytes=Array(product.padding(toLength:16,withPad:" ",startingAt:0).utf8)
            return Array(repeating:0,count:8)+vendorBytes+productBytes+Array("1.00".utf8)
        }
        let opcode = ROMBackup.readBE(command,0,2)
        if outgoing != nil { return [] }
        if opcode == 0xFC0A { return [0xfc,0x0a,3,0]+ROMBackup.le(reportedFlashID,4)+Array(repeating:0,count:8) }
        if opcode == 0xFC09 { return [0xfc,0x09]+keyReply }
        if opcode != 0xFD05 { return Array(command.prefix(2))+Array(repeating:0,count:14) }
        let address = ROMBackup.readBE(command,2,4), second = reads >= flashSize/ROMBackup.chunk
        reads += 1
        var bytes = image.map { Array($0[address..<address+count]) } ?? (0..<count).map { uniform ? UInt8(0) : UInt8(truncatingIfNeeded:address+$0) }
        if different && second { bytes = bytes.map { $0 ^ 1 } }
        if short { bytes.removeLast() }
        return bytes
    }
}
final class PipeFixture: ROMPipe {
    var writes = [[UInt8]](), replies = [[UInt8]]()
    func send(_ bytes: [UInt8], stage: String) throws { writes.append(bytes) }
    func receive(_ count: Int, stage: String) throws -> [UInt8] { precondition(!replies.isEmpty); return replies.removeFirst() }
}
check(FirmwarePackage.crc(Array("123456789".utf8)) == 0x31c3,"known RAM CRC fixture")
let pipe = PipeFixture(), inquiry: [UInt8] = [0x12,0,0,0,0x24,0]
pipe.replies = [Array(repeating:0,count:36),ROMBackup.le(0x53425355,4)+ROMBackup.le(1,4)+[0,0,0,0,0]]
_ = try ROMBulk(pipe).transfer(inquiry,count:36)
check(pipe.writes[0] == [0x55,0x53,0x42,0x43,1,0,0,0,36,0,0,0,0x80,0,6,0x12,0,0,0,0x24,0,0,0,0,0,0,0,0,0,0,0],"known BOT wrapper")
let validStatus: [UInt8] = [0x55,0x53,0x42,0x53,1,0,0,0,0,0,0,0,0]
var wrongTag = validStatus; wrongTag[4] = 2
var wrongResidue = validStatus; wrongResidue[8] = 1
var wrongResult = validStatus; wrongResult[12] = 1
let invalidStatuses: [[UInt8]] = [Array(repeating:0,count:13),wrongTag,wrongResidue,wrongResult]
for status in invalidStatuses {
    let pipe = PipeFixture(); pipe.replies = [Array(repeating:0,count:36),status]
    reject("invalid status signature/tag/residue/result") { _ = try ROMBulk(pipe).transfer(inquiry,count:36) }
}
let shortPipe = PipeFixture(); shortPipe.replies = [[0]]
reject("short USB data") { _ = try ROMBulk(shortPipe).transfer(inquiry,count:36) }
for command in [0xFB00,0xFB01,0xFB02,0xFB04,0xFC12,0xFC0D] {
    for outgoing in [true,false] { reject("destructive opcode") { try ROMBackup.allow(ROMBackup.cdb(command),count:16,outgoing:outgoing,flashSize:1<<20) } }
}
reject("read beyond flash") { try ROMBackup.allow(ROMBackup.cdb(0xFD05,ROMBackup.be((1<<20)-1,4)+ROMBackup.be(2,2)),count:2,outgoing:false,flashSize:1<<20) }
reject("RAM write before pinned reader address") { try ROMBackup.allow(ROMBackup.cdb(0xFB06,ROMBackup.be(ROMBackup.ram-1,4)+ROMBackup.be(1,2)),count:1,outgoing:true,flashSize:0) }
let invalidReader = FlashFixture()
reject("invalid reader before USB") { _ = try ROMReader(invalidReader).start(Array(repeating:0,count:ROMBackup.readerSize)) }
check(invalidReader.commands.isEmpty,"reader integrity checked before USB")
let wrong = FlashFixture(); wrong.product = "NOT-UBOOT"
reject("wrong ROM before RAM writes") { _ = try ROMReader(wrong).start(Array(repeating:1,count:ROMBackup.readerSize),verify:{ _ in }) }
check(wrong.commands.count == 1,"only inquiry before wrong-product refusal")
let fixture = FlashFixture(), reader = ROMReader(fixture)
let flashID = try reader.start(Array(repeating:1,count:ROMBackup.readerSize),verify:{ _ in })
check(flashID == 0xef4013 && fixture.flashSize == 524288,"flash descriptor parsing")
check(fixture.commands.count == 51,"inquiry, 47 RAM chunks, jump and two read-only queries")
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PocketFX-ROM-tests-\(UUID().uuidString)")
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
defer { try? FileManager.default.removeItem(at:folder) }
try ROMFiles.save(reader,folder:folder,identity:"URM Tour FX_007",flashID:flashID,event:{ _,_ in })
let evidence = try BackupEvidence.verify(folder:folder,hash:ROMBackup.sha256)
check(evidence.byteCount == 524288 && fixture.reads == 2048,"two full independent reads accepted by GUI verifier")
let properties = try FileManager.default.attributesOfItem(atPath:folder.appendingPathComponent("flash-1.bin").path)
check((properties[.posixPermissions] as? NSNumber)?.intValue == 0o600,"private backup permissions")
reject("existing backup unchanged") { try ROMFiles.save(reader,folder:folder,identity:"URM Tour FX_007",flashID:flashID,event:{ _,_ in }) }
for kind in ["different","uniform","short","deadline","identity"] {
    let destination = folder.appendingPathComponent(kind); try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:false)
    let fixture = FlashFixture(); fixture.different = kind == "different"; fixture.uniform = kind == "uniform"; fixture.short = kind == "short"
    reject("invalid backup: \(kind)") {
        try ROMFiles.save(ROMReader(fixture),folder:destination,identity:kind == "identity" ? "ota-URM Tour FX_007" : "URM Tour FX_007",flashID:flashID,
                         deadline:kind == "deadline" ? 0 : ProcessInfo.processInfo.systemUptime+600,event:{ _,_ in })
    }
    check(!FileManager.default.fileExists(atPath:destination.appendingPathComponent("manifest.json").path),"no verified manifest on \(kind)")
}
let symlink = folder.appendingPathComponent("link")
try FileManager.default.createSymbolicLink(at:symlink,withDestinationURL:folder)
reject("symlink output") { _ = try ROMFiles.validate(symlink) }
let probeFolder = FileManager.default.temporaryDirectory.appendingPathComponent("pocketfx-probe-"+UUID().uuidString,isDirectory:true)
try FileManager.default.createDirectory(at:probeFolder,withIntermediateDirectories:false)
defer { try? FileManager.default.removeItem(at:probeFolder) }
try ROMFiles.checkDestination(probeFolder)
check(try FileManager.default.contentsOfDirectory(atPath:probeFolder.path).isEmpty,"destination check leaves no files")
try Data([1]).write(to:probeFolder.appendingPathComponent("existing"))
reject("destination check rejects nonempty folder") { try ROMFiles.checkDestination(probeFolder) }
let underlying = NSError(domain:"IOUSBHostErrorDomain",code:Int(Int32(bitPattern:0xe00002c1)))
let native = ROMAccessError("IOUSBHostInterface open",NSError(domain:"OuterDomain",code:5,userInfo:[NSUnderlyingErrorKey:underlying]))
let errors = native.details["native_errors"] as? [[String:Any]]
check(errors?.last?["code_hex"] as? String == "0xe00002c1","underlying native error code retained")
check(native.details["native_domain"] as? String == "OuterDomain","native error domain retained")
print("PASS: \(checks) native ROM checks: command fixtures, forbidden writes, reader/ROM identity, double-read backup, GUI verification, failed-output handling, permissions and native error chains.")

check(TankGBackup.supported("TANK-Gv2_097"),"GHR tested identity admitted for backup")
for id in ["TANK-Bv2_099","TANK-B2_099"] {
    check(TankGBackup.supported(id) && TankGBackup.bassV2(id),"exact Tank-B v2 099 alias admitted for backup")
    check(!OTA.allowed(id) && !OTA.allowed("ota-"+id),"Tank-B v2 backup does not permit OTA")
    try BackupRunner.validateAdministratorArguments(["--dump","--capture-rom","--output","/tmp/tank-b","--identity",id])
}
for id in ["TANK-G_097","TANK-Gv2_099","ota-TANK-Gv2_097","GHR-AMBIENT-0.11","TANK PRO_040","TANK-B_099","TANK-Bv2_096","TANK-B2_100","TANK-Bv2_100","ota-TANK-Bv2_099","ota-TANK-B2_099"] {
    check(!TankGBackup.supported(id),"unsupported Tank identity rejected")
}
check(!OTA.allowed("TANK-Gv2_097"),"backup does not broaden OTA")
let tankFixture = FlashFixture()
reject("Tank-G wrong capacity") { _ = try ROMReader(tankFixture).start(Array(repeating:1,count:ROMBackup.readerSize),verify:{ _ in },tank:true) }
check(tankFixture.reads == 0,"wrong capacity before flash read")
reject("Tank-G wrong size") { try TankGBackup.validate(Data(repeating:0,count:524288)) }
reject("Tank-G bad layout") { try TankGBackup.validate(Data(repeating:0,count:TankGBackup.size)) }
let testKey = 0x1234
var plain = [UInt8](repeating:0,count:TankGBackup.areaLength)
func put(_ at:Int,_ val:Int,_ count:Int) { plain.replaceSubrange(at..<at+count,with:ROMBackup.le(val,count)) }
func entry(_ at:Int,_ label:String,_ offset:Int,_ size:Int,_ crc:Int) {
    put(at+2,crc,2);put(at+4,offset,4);put(at+8,size,4)
    plain.replaceSubrange(at+16..<at+16+label.utf8.count,with:label.utf8)
    put(at,TankGBackup.crc(plain[(at+2)..<(at+32)]),2)
}
let appStart=0x120, cfgStart=0x10120, end=0x10140
plain[appStart]=42
entry(32,"app.bin",appStart,cfgStart-appStart,TankGBackup.crc(plain[appStart..<cfgStart]))
entry(64,"cfg_tool.bin",cfgStart,end-cfgStart,TankGBackup.crc(plain[cfgStart..<end]))
for i in 3..<8 {entry(i*32,"reserved",0,0,0)}
entry(0,"app_area_head",0x02000120,end,TankGBackup.crc(plain[32..<end]))
entry(end,"cfg",0,32,0)
var raw = Data(repeating:0,count:TankGBackup.size)
raw.replaceSubrange(TankGBackup.areaStart..<TankGBackup.areaStart+TankGBackup.areaLength,with:TankGBackup.sfc(plain[...],key:testKey))
try TankGBackup.validate(raw,liveKey:testKey)
reject("foreign live key") { try TankGBackup.validate(raw,liveKey:0x4321) }
var damaged=raw;damaged[TankGBackup.areaStart+appStart]^=1
reject("damaged application CRC") { try TankGBackup.validate(damaged,liveKey:testKey) }
try BackupRunner.validateAdministratorArguments(["--dump","--capture-rom","--output","/tmp/tank","--identity","TANK-Gv2_097"])
reject("wrong model admin admission") {try BackupRunner.validateAdministratorArguments(["--dump","--capture-rom","--output","/tmp/tank","--identity","TANK-Gv2_099"])}
print("PASS: Tank-G backup-only admission, capacity and synthetic SFC/CRC validation.")

let tankFull = FlashFixture()
tankFull.reportedFlashID = 0x856014
tankFull.image = raw
var keyCRC = TankGBackup.crcStep(TankGBackup.crcStep(0xffff,0xff),0xff)
keyCRC = TankGBackup.crcStep(keyCRC,0xc3)
tankFull.keyReply[5] = UInt8(truncatingIfNeeded:testKey) ^ UInt8(truncatingIfNeeded:keyCRC)
keyCRC = TankGBackup.crcStep(keyCRC,0xcf)
tankFull.keyReply[4] = UInt8(truncatingIfNeeded:testKey>>8) ^ UInt8(truncatingIfNeeded:keyCRC)
let tankReader = ROMReader(tankFull)
let tankID = try tankReader.start(Array(repeating:1,count:ROMBackup.readerSize),verify:{ _ in },tank:true)
check(tankReader.tankKey == testKey && tankReader.flashSize == 1048576,"Tank-G chip key and capacity")
let tankFolder = folder.appendingPathComponent("tank-full")
try FileManager.default.createDirectory(at:tankFolder,withIntermediateDirectories:false)
try ROMFiles.save(tankReader,folder:tankFolder,identity:"TANK-Gv2_097",flashID:tankID,event:{ _,_ in })
let tankEvidence = try BackupEvidence.verify(folder:tankFolder,hash:ROMBackup.sha256)
check(tankEvidence.byteCount == 1048576 && tankFull.reads == 4096,"Tank-G dual pass and GUI validation")
check(try Data(contentsOf:tankFolder.appendingPathComponent("flash_full_1MiB.bin")) == raw,"GHR export exact raw bytes")
try Data(repeating:0,count:1048576).write(to:tankFolder.appendingPathComponent("flash_full_1MiB.bin"))
reject("tampered GHR export") { _ = try BackupEvidence.verify(folder:tankFolder,hash:ROMBackup.sha256) }
print("PASS: Tank-G full synthetic backup, live key, dual pass, export and tamper rejection.")

let bassFolder = folder.appendingPathComponent("tank-b-full")
try FileManager.default.createDirectory(at:bassFolder,withIntermediateDirectories:false)
try ROMFiles.save(tankReader,folder:bassFolder,identity:"TANK-Bv2_099",flashID:tankID,event:{ _,_ in })
let bassEvidence = try BackupEvidence.verify(folder:bassFolder,hash:ROMBackup.sha256)
check(bassEvidence.identity == "TANK-Bv2_099" && bassEvidence.byteCount == 1048576 && tankFull.reads == 8192,"Tank-B v2 synthetic dual-pass capture")
let bassNote = try String(contentsOf:bassFolder.appendingPathComponent("KEEP THIS FOLDER.txt"),encoding:.utf8)
check(bassNote.contains("NEVER use the original Windows GHR Tank-G installer/restorer on Tank-B"),"Tank-B export explicitly prohibits GHR restore")
let bassManifest = try JSONSerialization.jsonObject(with:Data(contentsOf:bassFolder.appendingPathComponent("manifest.json"))) as? [String:Any]
check(bassManifest?["tank_b_v2_experimental"] as? Bool == true,"Tank-B v2 experimental manifest recorded")
print("PASS: exact Tank-B v2 099 backup-only aliases, synthetic capture, manifest and restore exclusion.")


// No real device is touched. Use the same hash-pinned upstream app and a
// synthetic, CRC-consistent flash image with a sufficiently large factory slot.
let ghrURL=URL(fileURLWithPath:ProcessInfo.processInfo.environment["POCKET_GHR_APP"] ?? "")
let ghrApp=try Data(contentsOf:ghrURL)
try TankWritePlan.verifyApp(ghrApp)
check(TankGBackup.customIdentity("GHR-AMBIENT-0.11 R00"),"exact GHR identity admitted for restore")
check(!TankGBackup.customIdentity("GHR-AMBIENT-0X11 R00"),"custom identity regex anchored")
let tankArgs=["--tank-install","--output","/tmp/tank-result","--identity","TANK-Bv2_099","--source","/tmp/tank-original","--sha256",String(repeating:"0",count:64)]
try BackupRunner.validateAdministratorArguments(tankArgs)
_ = try TankInstallArguments(tankArgs)
var badArgs=tankArgs;badArgs[4]="TANK-B_099"
reject("v1 write not available") {try BackupRunner.validateAdministratorArguments(badArgs)}
reject("v1 helper write not available") {_=try TankInstallArguments(badArgs)}
var badApp=ghrApp;badApp[0]^=1
reject("wrong application fingerprint"){_ = try TankWritePlan.make(stock:raw,current:raw,app:badApp,key:testKey,restore:false)}
reject("wrong live key"){_ = try TankWritePlan.make(stock:raw,current:raw,app:ghrApp,key:0x4321,restore:false)}
var alien=raw;alien[0]^=1
reject("different protected region"){_ = try TankWritePlan.make(stock:raw,current:alien,app:ghrApp,key:testKey,restore:false)}
var baseline=raw;baseline[TankWritePlan.hi+1]=77
let installPlan=try TankWritePlan.make(stock:raw,current:baseline,app:ghrApp,key:testKey,restore:false)
check(!installPlan.sectors.isEmpty && installPlan.sectors.first==TankWritePlan.lo,"directory included")
check(installPlan.sectors.allSatisfy{installPlan.permitsSector($0)},"sectors strictly confined")
check(installPlan.target[0..<TankWritePlan.lo]==baseline[0..<TankWritePlan.lo] && installPlan.target[TankWritePlan.hi..<baseline.count]==baseline[TankWritePlan.hi..<baseline.count],"protected flash and VM unchanged")
check(try TankGBackup.layout(installPlan.target,liveKey:testKey,allowCustom:true).custom,"installed target decodes as GHR")
let blankSector=Data(repeating:0xff,count:TankWritePlan.sector)
func simulate(_ p:TankWritePlan)throws->Data {
    var sim=p.current,erases=[Int](),writes=[Int]()
    try p.apply(read:{Data(sim[$0..<$0+TankWritePlan.sector])},erase:{addr in
        check(p.permitsSector(addr),"erase bounded");erases.append(addr)
        sim.replaceSubrange(addr..<addr+TankWritePlan.sector,with:blankSector)
    },write:{addr,bytes in
        check(p.permitsSector(addr) && bytes==p.targetSector(addr),"program bounded and pinned");writes.append(addr)
        sim.replaceSubrange(addr..<addr+TankWritePlan.sector,with:bytes)
    },progress:{_,_ in})
    check(sim==p.target,"simulated final flash matches plan")
    if !p.sectors.isEmpty {check(erases.first==TankWritePlan.lo && writes.last==TankWritePlan.lo,"directory erased first and programmed last")}
    return sim
}
let installed=try simulate(installPlan)
let restorePlan=try TankWritePlan.make(stock:raw,current:installed,app:ghrApp,key:testKey,restore:true)
check(try simulate(restorePlan)==baseline,"app-only exact rollback including preserved dynamic VM")
var interrupted=baseline
interrupted.replaceSubrange(TankWritePlan.lo..<TankWritePlan.lo+TankWritePlan.sector,with:blankSector)
reject("install on interrupted directory refused"){_ = try TankWritePlan.make(stock:raw,current:interrupted,app:ghrApp,key:testKey,restore:false)}
let interruptedRestore=try TankWritePlan.make(stock:raw,current:interrupted,app:ghrApp,key:testKey,restore:true)
check(try simulate(interruptedRestore)==baseline,"interrupted directory can be restored in simulation")
let writePipe=PipeFixture()
let writeBulk=ROMBulk(writePipe);writeBulk.flashSize=TankGBackup.size
reject("erase outside plan"){try writeBulk.tankErase(0,plan:installPlan)}
reject("program outside plan"){try writeBulk.tankProgram(TankWritePlan.hi,data:blankSector,plan:installPlan)}
reject("program arbitrary bytes"){try writeBulk.tankProgram(TankWritePlan.lo,data:blankSector,plan:installPlan)}
check(writePipe.writes.isEmpty,"blocked operations never send USB command")
writePipe.replies=[Array(repeating:0,count:16),validStatus]
try writeBulk.tankErase(TankWritePlan.lo,plan:installPlan)
check(Array(writePipe.writes[0][15..<21])==[0xfb,0x01,0,0,0x40,0],"exact sector erase command")
let status2=ROMBackup.le(0x53425355,4)+ROMBackup.le(2,4)+[0,0,0,0,0]
writePipe.replies=[status2]
try writeBulk.tankProgram(TankWritePlan.lo,data:installPlan.targetSector(TankWritePlan.lo),plan:installPlan)
check(Array(writePipe.writes[1][15..<24])==[0xfb,0x04,0,0,0x40,0,0x10,0,0] && writePipe.writes[2].count==4096,"exact sector program command and length")
print("PASS: simulated GHR install, same-unit app restore, interrupted restore, protected regions, v1 rejection, pinned payload and sector-command fixtures.")


// Explicit stock test must actually erase and reprogram exactly two identical
// sectors rather than silently treating equal source/target as a no-op.
var stockArgs=tankArgs;stockArgs[0]="--tank-test-stock"
try BackupRunner.validateAdministratorArguments(stockArgs)
let parsedStock=try TankInstallArguments(stockArgs)
check(parsedStock.testStock && parsedStock.restore,"stock test is a separate explicit authorization")
var badStockArgs=stockArgs;badStockArgs[4]="TANK-B_099"
reject("v1 stock test not admitted"){try BackupRunner.validateAdministratorArguments(badStockArgs)}
reject("v1 helper stock test not admitted"){_ = try TankInstallArguments(badStockArgs)}
let noOp=try TankWritePlan.make(stock:raw,current:baseline,app:ghrApp,key:testKey,restore:true)
check(noOp.sectors.isEmpty && noOp.target==baseline,"ordinary same-stock restore never forces writes")
let stockTest=try TankWritePlan.makeStockTest(stock:raw,current:baseline,key:testKey)
check(stockTest.sectors==[TankWritePlan.lo,TankWritePlan.lo+TankWritePlan.sector],"stock test targets directory plus first full app sector")
check(stockTest.target==baseline,"stock test preserves exactly all bytes, including VM")
reject("stock test refuses a different chip key"){_ = try TankWritePlan.makeStockTest(stock:raw,current:baseline,key:0x4321)}
reject("stock test refuses a different protected region"){_ = try TankWritePlan.makeStockTest(stock:raw,current:alien,key:testKey)}
reject("stock test refuses GHR"){_ = try TankWritePlan.makeStockTest(stock:raw,current:installed,key:testKey)}
reject("stock test refuses a damaged/interrupted app"){_ = try TankWritePlan.makeStockTest(stock:raw,current:interrupted,key:testKey)}
var stockSim=baseline,stockErases=[Int](),stockPrograms=[Int]()
try stockTest.apply(read:{Data(stockSim[$0..<$0+TankWritePlan.sector])},erase:{addr in
    stockErases.append(addr)
    stockSim.replaceSubrange(addr..<addr+TankWritePlan.sector,with:blankSector)
},write:{addr,bytes in
    stockPrograms.append(addr)
    check(bytes==Data(baseline[addr..<addr+TankWritePlan.sector]),"stock test writes only byte-identical originals")
    stockSim.replaceSubrange(addr..<addr+TankWritePlan.sector,with:bytes)
},progress:{_,_ in})
check(stockErases==stockTest.sectors && stockPrograms==Array(stockTest.sectors.reversed()),"exactly two physical-operation simulations, directory committed last")
check(stockSim==baseline,"two-sector stock-test full readback is byte-identical")
try TankGBackup.validate(stockSim,liveKey:testKey)
var stockInterrupted=baseline
reject("stock test stops on uncertain erase"){try stockTest.apply(read:{Data(stockInterrupted[$0..<$0+TankWritePlan.sector])},erase:{addr in
    stockInterrupted.replaceSubrange(addr..<addr+TankWritePlan.sector,with:blankSector)
    throw FXError("simulated uncertain command")
},write:{_,_ in fatalError("must not program after uncertain erase")},progress:{_,_ in})}
let stockRecovery=try TankWritePlan.make(stock:raw,current:stockInterrupted,app:ghrApp,key:testKey,restore:true)
check(try simulate(stockRecovery)==baseline,"same-unit restore recovers interrupted stock test in simulation")
print("PASS: explicit two-sector original-stock erase/program test, no-op restore distinction, full readback, foreign/custom rejection and simulated interrupted-test recovery.")

let tankProReadArgs=["--tank-pro-dump","--output","/tmp/tank-pro-private","--loader","/tmp/wl83loader.bin","--stock","/tmp/TankPro040.fwsc"]
try BackupRunner.validateAdministratorArguments(tankProReadArgs)
reject("Tank Pro authorization refuses arbitrary mode"){try BackupRunner.validateAdministratorArguments(["--tank-pro-write"]+Array(tankProReadArgs.dropFirst()))}
reject("Tank Pro authorization refuses unknown flags"){try BackupRunner.validateAdministratorArguments(tankProReadArgs+["--erase"])}
reject("Tank Pro authorization refuses relative loader"){var args=tankProReadArgs;args[4]="wl83loader.bin";try BackupRunner.validateAdministratorArguments(args)}
print("PASS: Tank Pro physical helper restricted administrator arguments.")



// Simulated original stereo capture: reuse a public SDK fixture's validated
// boot/cfg geometry but synthesize an older stock identity and repair CRCs.
// No vendor app or physical serial is used by this test.
if let path=ProcessInfo.processInfo.environment["POCKET_GALAXIA_FIXTURES"]?.split(separator:":").first {
    let wire=Array(try Data(contentsOf:URL(fileURLWithPath:String(path))))
    var logical=[UInt8]()
    for i in 0..<20 {logical += wire[i*48..<i*48+47]}
    logical += wire.dropFirst(960)
    let directory=FirmwarePackage.decode(Array(logical[64..<144]))
    let off=OTA.le(directory,8,4),len=OTA.le(directory,12,4)
    check(OTA.le(directory,0,2)==0,"public SDK first entry is flash")
    var synthetic=Array(logical[off..<off+len])
    synthetic += [UInt8](repeating:255,count:1048576-synthetic.count)
    var area=TankGBackup.sfc(synthetic[0x4000...],key:0x980f)
    let appSize=OTA.le(area,40,4),areaSize=OTA.le(area,8,4)
    let sdkMark=Array("SDK-Galaxia_900".utf8)+[0]
    let replacement=Array("Galaxia_002".utf8)+[UInt8](repeating:0,count:sdkMark.count-11)
    var found=0
    for i in 0x120..<(0x120+appSize-sdkMark.count+1) where area[i]==sdkMark[0] {
        if Array(area[i..<i+sdkMark.count])==sdkMark {
            area.replaceSubrange(i..<i+sdkMark.count,with:replacement);found+=1
        }
    }
    check(found>0,"synthetic stock identity substituted")
    func gxCRC(_ at:Int,_ range:Range<Int>) {
        let c=FirmwarePackage.crc(Array(area[range]))
        area[at]=UInt8(truncatingIfNeeded:c);area[at+1]=UInt8(truncatingIfNeeded:c>>8)
    }
    gxCRC(34,0x120..<0x120+appSize);gxCRC(32,34..<64)
    gxCRC(2,32..<areaSize);gxCRC(0,2..<32)
    synthetic.replaceSubrange(0x4000..<synthetic.count,with:TankGBackup.sfc(area[...],key:0x980f))
    let source=Data(synthetic)
    try GalaxiaBackupEvidence.validateStock(source,identity:"Galaxia_002",hash:ROMBackup.sha256)
    reject("wrong original model"){try GalaxiaBackupEvidence.validateStock(source,identity:"ELEMENTAL PRO_002",hash:ROMBackup.sha256)}
    let fixture=FlashFixture();fixture.vendor="WL82";fixture.reportedFlashID=0x856014;fixture.image=source
    var c=TankGBackup.crcStep(TankGBackup.crcStep(0xffff,0xff),0xff)
    c=TankGBackup.crcStep(c,0xc3);fixture.keyReply[5]=0x0f ^ UInt8(truncatingIfNeeded:c)
    c=TankGBackup.crcStep(c,0xcf);fixture.keyReply[4]=0x98 ^ UInt8(truncatingIfNeeded:c)
    let r=ROMReader(fixture)
    let id=try r.start(Array(repeating:1,count:ROMBackup.readerSize),verify:{_ in},stereo:true)
    let gxFolder=folder.appendingPathComponent("gx-full")
    try FileManager.default.createDirectory(at:gxFolder,withIntermediateDirectories:false)
    let args=try StereoBackupArguments(["--gx-dump","--output",gxFolder.path,"--identity","Galaxia_002","--location","1","--serial-sha256",String(repeating:"a",count:64)])
    try StereoNativeBackup.capture(r,flashID:id,args:args)
    let verified=try GalaxiaBackupEvidence.verify(gxFolder,hash:ROMBackup.sha256)
    check(verified.identity=="Galaxia_002" && verified.nativeManifest != nil && fixture.reads==4096,"stereo dual pass and manifest validated")
    check(try Data(contentsOf:gxFolder.appendingPathComponent("flash_full_1MiB.bin"))==source,"stereo raw export exact")
    try Data(repeating:0,count:1048576).write(to:gxFolder.appendingPathComponent("flash-2.bin"))
    reject("stereo capture tampering"){_=try GalaxiaBackupEvidence.verify(gxFolder,hash:ROMBackup.sha256)}
    let wrong=FlashFixture();wrong.vendor="WL83"
    reject("wrong ROM inquiry"){_=try ROMReader(wrong).start(Array(repeating:1,count:ROMBackup.readerSize),verify:{_ in},stereo:true)}
    check(wrong.commands.count==1 && wrong.reads==0,"wrong ROM never gets RAM loader")
    print("PASS: synthetic stereo native full dual read, export, CRC and tamper rejection.")
}

// Stereo raw restore boundaries and exact planned bytes, independently of
// the normal read-only command path. No physical writes in these tests.
let restoreStock=Data(repeating:0x42,count:GalaxiaBackupEvidence.size)
var restoreBefore=restoreStock
restoreBefore[0x4000]=0x99;restoreBefore[0xfefff]=0x99
let stereoRestorePlan=try StereoRestorePlan(before:restoreBefore,stock:restoreStock)
check(stereoRestorePlan.sectors==[0x4000,0xfe000],"only changed sectors planned")
var wrongProtected=restoreBefore;wrongProtected[0x3fff]=0
reject("changed boot head"){_=try StereoRestorePlan(before:wrongProtected,stock:restoreStock)}
wrongProtected=restoreBefore;wrongProtected[0xff000]=0
reject("changed factory sector"){_=try StereoRestorePlan(before:wrongProtected,stock:restoreStock)}
let application=Data(repeating:0x25,count:0x7c000-0x4000)
let installTarget=try StereoFWSCInstallArguments.target(before:restoreBefore,stock:restoreStock,application:application)
let stereoInstallPlan=try StereoRestorePlan(before:restoreBefore,stock:installTarget)
check(stereoInstallPlan.sectors.allSatisfy{$0>=0x4000 && $0<0x7c000},"ROM FWSC only plans app sectors")
check(installTarget.prefix(0x4000)==restoreBefore.prefix(0x4000) && installTarget.suffix(from:0x7c000)==restoreBefore.suffix(from:0x7c000),"ROM FWSC preserves other data")
reject("ROM FWSC changed protected sector"){_=try StereoFWSCInstallArguments.target(before:wrongProtected,stock:restoreStock,application:application)}
reject("ROM FWSC wrong app size"){_=try StereoFWSCInstallArguments.target(before:restoreBefore,stock:restoreStock,application:Data([0]))}
let installArgs=["--gx-install-fwsc","--source","/tmp/original","--output","/tmp/rollback","--fwsc","/tmp/test.fwsc","--sha256",String(repeating:"a",count:64),"--location","1"]
try BackupRunner.validateAdministratorArguments(installArgs)
var badInstallArgs=installArgs;badInstallArgs[10]="0"
reject("ROM install missing location"){try BackupRunner.validateAdministratorArguments(badInstallArgs)}
badInstallArgs=installArgs;badInstallArgs[8]="short"
reject("ROM install invalid digest"){try BackupRunner.validateAdministratorArguments(badInstallArgs)}
let restorePipe=PipeFixture(),restoreBulk=ROMBulk(restorePipe)
restoreBulk.flashSize=GalaxiaBackupEvidence.size
let goodPage=restoreStock.subdata(in:0x4000..<0x4100)
reject("no protected head erase"){try restoreBulk.stereoErase(0x3000,plan:stereoRestorePlan)}
reject("no protected factory erase"){try restoreBulk.stereoErase(0xff000,plan:stereoRestorePlan)}
reject("no unplanned erase"){try restoreBulk.stereoErase(0x5000,plan:stereoRestorePlan)}
reject("no wrong page bytes"){try restoreBulk.stereoProgram(0x4000,data:Data(repeating:0,count:256),plan:stereoRestorePlan)}
reject("no crossing protected page"){try restoreBulk.stereoProgram(0xff000,data:goodPage,plan:stereoRestorePlan)}
check(restorePipe.writes.isEmpty,"blocked restore commands never reach USB")
restorePipe.replies=[Array(repeating:0,count:16),validStatus,ROMBackup.le(0x53425355,4)+ROMBackup.le(2,4)+[0,0,0,0,0]]
try restoreBulk.stereoErase(0x4000,plan:stereoRestorePlan)
try restoreBulk.stereoProgram(0x4000,data:goodPage,plan:stereoRestorePlan)
check(restorePipe.writes.count==3 && Array(restorePipe.writes[0][15..<17])==[0xfb,0x01] && Array(restorePipe.writes[1][15..<17])==[0xfb,0x04] && Data(restorePipe.writes[2])==goodPage,"exact sector and 256-byte page BOT framing")
// HUSH in WL80 UBOOT mode has no MIDI identity; its read-only administrator actions must be admitted.
for mode in [["--check-output"],["--dump","--capture-rom"]] {
    try BackupRunner.validateAdministratorArguments(mode + ["--output","/tmp/hush-rom-test","--identity","HUSH-I-PRO_056"])
    reject("foreign HUSH identity denied"){try BackupRunner.validateAdministratorArguments(mode + ["--output","/tmp/hush-rom-test","--identity","HUSH-I-PRO_057"])}
}
let restoreArgs=["--gx-restore","--source","/tmp/original","--output","/tmp/rollback","--sha256",String(repeating:"a",count:64),"--location","1"]
try BackupRunner.validateAdministratorArguments(restoreArgs)
reject("no arbitrary restore flags"){try BackupRunner.validateAdministratorArguments(restoreArgs+["--force"])}
reject("zero restore location"){var args=restoreArgs;args[8]="0";try BackupRunner.validateAdministratorArguments(args)}
reject("no rollback over original"){var args=restoreArgs;args[4]=args[2];try BackupRunner.validateAdministratorArguments(args)}
print("PASS: stereo restore bounds, protected regions, exact page write framing and authorization.")
