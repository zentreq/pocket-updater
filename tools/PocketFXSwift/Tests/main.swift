// SPDX-License-Identifier: GPL-3.0-only
import Foundation
func check(_ b: Bool,_ message: String) { if !b { fatalError(message) } }
func reject(_ f: () throws -> Void) { do { try f(); fatalError("Expected rejection") } catch {} }
func bytes(_ s: String)->[UInt8] { s.split(separator:" ").map{UInt8($0,radix:16)!} }
let capture=bytes("F0 00 32 45 58 01 00 40 2A 52 1A 01 21 75 2D 1D 39 20 0C 61 7A 05 06 4C 1B 00 00 00 00 00 00 00 00 00 00 00 00 00 20 23 F7")
check(OTA.frame(OTA.identity)==bytes("F0 00 32 45 00 00 00 40 7F F7"),"identity request")
let captured=OTA.parse(capture)!
check(captured.command==OTA.identity && OTA.asciiZ(captured.payload)=="URM Tour FX_007","captured identity")
check(OTA.allowed("URM Tour FX_007") && OTA.allowed("ota-URM Tour FX_007") && !OTA.allowed("FM-1_015") && !OTA.allowed("URM Tour FX_008"),"exact identity rules")
for n in 0...520 { let p=(0..<n).map{UInt8(truncatingIfNeeded:$0*31)};check(OTA.parse(OTA.frame(0x30,p)) == OTAFrame(command:0x30,payload:p),"roundtrip \(n)") }
var bad=capture;bad[12]^=1;check(OTA.parse(bad)==nil,"bad checksum")
var splitter=SysExSplitter();check(splitter.feed(Array(capture.prefix(8))).isEmpty,"split prefix");check(splitter.feed([0xf8]+capture.dropFirst(8)) == [capture],"split remainder")
check(FirmwarePackage.crc(Array("123456789".utf8))==0x31c3,"crc XMODEM")
func put(_ a: inout [UInt8],_ at:Int,_ n:Int,_ v:Int) { for i in 0..<n { a[at+i]=UInt8(truncatingIfNeeded:v>>(i*8)) } }
func entry(_ type:Int,_ offset:Int,_ data:[UInt8])->[UInt8] { var e=[UInt8](repeating:0,count:80);put(&e,0,2,type);put(&e,4,2,FirmwarePackage.crc(data));put(&e,8,4,offset);put(&e,12,4,data.count);return FirmwarePackage.decode(e) }
let flash=[UInt8](repeating:0x55,count:16384), loader=[UInt8](repeating:0x23,count:128)
let table=entry(0,224,flash)+entry(100,224+flash.count,loader)
var head=[UInt8](repeating:0,count:64);put(&head,2,2,FirmwarePackage.crc(table));put(&head,4,4,224+flash.count+loader.count);put(&head,8,2,2);head.replaceSubrange(16..<22,with:"AC791N".utf8);put(&head,0,2,FirmwarePackage.crc(Array(head.dropFirst(2))))
let img=FirmwarePackage.decode(head)+table+flash+loader
let name=Array("Pocket AMP_105".utf8);var raw=[UInt8]()
for i in 0..<20 { raw += img[i*47..<i*47+47];raw.append(i<name.count ? name[i]+UInt8(i+1):125) };raw += img[940...]
let pkg=try FirmwarePackage.parse(raw,sha256:{_ in "synthetic"});check(pkg.product=="Pocket AMP_105" && pkg.image==img && !pkg.trusted,"structural package parser; synthetic package refused")
var broken=raw;broken[broken.count-1]^=1;reject { _=try FirmwarePackage.parse(broken,sha256:{_ in "synthetic"}) }
func req(_ a:Int,_ n:Int)->OTAFrame {var p=[UInt8](repeating:0,count:8);put(&p,1,4,a);put(&p,5,3,n);return OTAFrame(command:0x30,payload:p)}
let res=try OTA.response(req(8,512),image:img,finish:OTA.loaderEnd)!;check(res.range==8..<520 && OTA.parse(res.bytes)!.payload.count==520,"data reply")
let done=try OTA.response(req(OTA.loaderEnd,8),image:img,finish:OTA.loaderEnd)!;check(done.finished && OTA.parse(done.bytes)!.payload.suffix(8)==Array("success".utf8)+[0],"finish acknowledgement")
reject { _=try OTA.response(req(OTA.flashEnd,8),image:img,finish:OTA.loaderEnd) };reject { _=try OTA.response(req(img.count-1,2),image:img,finish:OTA.loaderEnd) };reject { _=try OTA.response(req(0,513),image:img,finish:OTA.loaderEnd) }
final class FakeTransport: DeviceTransport {
    var id="URM Tour FX_007", arms=0, replies=0
    var gxLocation:UInt32?=nil
    var gxNextLocation:UInt32?=nil
    func galaxiaUSBLocation()throws->UInt32? {gxLocation}
    var nextLoader="ota-URM Tour FX_007", nextProduct="Pocket AMP_105"
    let port=DevicePort(source:1,destination:2,name:"USB Composite Device")
    func ports()->[DevicePort]{[port]}
    func open(_ port:DevicePort)throws->DeviceLink{FakeLink(self)}
}
final class FakeLink: DeviceLink {
    let t:FakeTransport;var q=[OTAFrame]();init(_ t:FakeTransport){self.t=t}
    func clear(){q=[]};func close(){}
    func read(_ seconds:TimeInterval)throws->OTAFrame?{if q.isEmpty {Thread.sleep(forTimeInterval:min(0.005,seconds));return nil};return q.removeFirst()}
    func send(_ b:[UInt8])throws {
        if b==OTA.arm {t.arms+=1;q.append(req(0,512));q.append(req(t.id.hasPrefix("ota-") ? OTA.flashEnd:OTA.loaderEnd,8));return}
        guard let m=OTA.parse(b) else{throw FXError("bad fake message")}
        if m.command==OTA.identity{q.append(OTAFrame(command:OTA.identity,payload:Array(t.id.utf8)+[0]));return}
        t.replies+=1;let a=OTA.le(m.payload,1,4)
        if a==OTA.loaderEnd{t.id=t.nextLoader;if let l=t.gxNextLocation{t.gxLocation=l}};if a==OTA.flashEnd{t.id=t.nextProduct}
    }
}
let fake=FakeTransport(), updater=Updater(fake,log:{_ in},progress:{_,_ in});let d=try updater.detect(fake.port);check(d.identity=="URM Tour FX_007","detect fake")
reject{_=try updater.update(pkg,d)};check(fake.arms==0,"untrusted package never arms")
// Trusted metadata injected only in mock transport test; actual app hashes every byte with CryptoKit.
let testPkg=FirmwarePackage(product:"Pocket AMP_105",image:img,sha:FirmwarePackage.officialSHA,loaderHash:FirmwarePackage.loaderSHA)
let result=try updater.update(testPkg,d);check(result=="Pocket AMP_105" && fake.arms==2 && fake.replies==4,"full simulated update")
fake.id="ota-URM Tour FX_007";fake.arms=0;fake.replies=0;let resume=try updater.detect(fake.port);let resumed=try updater.update(testPkg,resume);check(resumed=="Pocket AMP_105" && fake.arms==1 && fake.replies==2,"simulated resume")
print("PASS: captured Fame SysEx, 521 frame round trips, CRC, package validation, request boundaries, mock update and resume.")

// Non-cryptographic injected digest for portable file-change tests only.
// The app supplies CryptoKit SHA-256 to BackupEvidence.verify.
func fixtureHash(_ data: Data) -> String {
    var value: UInt64 = 14695981039346656037
    for byte in data { value = (value ^ UInt64(byte)) &* 1099511628211 }
    return String(format:"%064llx",value)
}
let backupFolder = FileManager.default.temporaryDirectory.appendingPathComponent("PocketFX-backup-test-" + UUID().uuidString)
try FileManager.default.createDirectory(at:backupFolder,withIntermediateDirectories:false)
defer { try? FileManager.default.removeItem(at:backupFolder) }
let backupOne = backupFolder.appendingPathComponent("flash-1.bin")
let backupTwo = backupFolder.appendingPathComponent("flash-2.bin")
let backupManifest = backupFolder.appendingPathComponent("manifest.json")
let backupData = Data((0..<524288).map { UInt8(truncatingIfNeeded:$0) })
var manifest: [String:Any] = ["schema":1,"kind":"pocketfx-original-flash","original_identity":"URM Tour FX_007",
    "flash_size":backupData.count,"sha256":fixtureHash(backupData),"files":["flash-1.bin","flash-2.bin"],
    "loader_git_blob":BackupEvidence.readerBlob,"reads_match":true]
func saveManifest() throws { try JSONSerialization.data(withJSONObject:manifest).write(to:backupManifest) }
try backupData.write(to:backupOne);try backupData.write(to:backupTwo);try saveManifest()
let evidence = try BackupEvidence.verify(folder:backupFolder,hash:fixtureHash)
check(evidence.identity == "URM Tour FX_007" && evidence.byteCount == backupData.count,"matching backup accepted")
check(BackupEvidence.originalIdentity("ota-URM Tour FX_007") == evidence.identity,"resume original identity")
var changedBackup = backupData;changedBackup[123]^=1
try changedBackup.write(to:backupTwo)
reject { _ = try BackupEvidence.verify(folder:backupFolder,hash:fixtureHash) }
try changedBackup.write(to:backupOne)
reject { _ = try BackupEvidence.verify(folder:backupFolder,hash:fixtureHash) }
manifest["sha256"] = fixtureHash(changedBackup);try saveManifest()
let changedEvidence = try BackupEvidence.verify(folder:backupFolder,hash:fixtureHash)
check(changedEvidence != evidence,"changed backup cannot satisfy previously accepted evidence")
let uniformBackup = Data(repeating:255,count:backupData.count)
try uniformBackup.write(to:backupOne);try uniformBackup.write(to:backupTwo)
manifest["sha256"] = fixtureHash(uniformBackup);try saveManifest()
reject { _ = try BackupEvidence.verify(folder:backupFolder,hash:fixtureHash) }
try backupData.write(to:backupOne);try backupData.write(to:backupTwo)
manifest["sha256"] = fixtureHash(backupData);manifest["files"] = ["../flash-1.bin","flash-2.bin"];try saveManifest()
reject { _ = try BackupEvidence.verify(folder:backupFolder,hash:fixtureHash) }
manifest["files"] = ["flash-1.bin","flash-2.bin"];manifest["original_identity"] = "ota-URM Tour FX_007";try saveManifest()
reject { _ = try BackupEvidence.verify(folder:backupFolder,hash:fixtureHash) }
manifest["original_identity"] = "URM Tour FX_007";try saveManifest()
try FileManager.default.removeItem(at:backupOne)
try FileManager.default.createSymbolicLink(at:backupOne,withDestinationURL:backupTwo)
reject { _ = try BackupEvidence.verify(folder:backupFolder,hash:fixtureHash) }
print("PASS: backup equality, corruption, changed-file evidence, uniform reads, manifest paths, original identity and symlink rejection.")
reject { try BackupRunner.validateAdministratorArguments(["--diagnose"]) }
let routeIdentity = "URM Tour FX_007"
let adminRoute = BackupMode.administrator
let standardRoute = BackupMode.standard
check(adminRoute.administrator && !standardRoute.administrator,"backup modes select distinct privilege routes")
let adminArgs = adminRoute.dumpArguments(folder:backupFolder,identity:routeIdentity)
let standardArgs = standardRoute.dumpArguments(folder:backupFolder,identity:routeIdentity)
check(adminArgs == ["--dump","--capture-rom","--output",backupFolder.path,"--identity",routeIdentity],"administrator mode always requests native capture")
check(standardArgs == ["--dump","--output",backupFolder.path,"--identity",routeIdentity],"standard mode never requests capture")
check(standardRoute.destinationArguments(folder:backupFolder,identity:routeIdentity) == nil,"standard mode does not request administrator destination check")
let destinationArgs = adminRoute.destinationArguments(folder:backupFolder,identity:routeIdentity)!
check(destinationArgs == ["--check-output","--output",backupFolder.path,"--identity",routeIdentity],"administrator mode checks destination without capture")
try BackupRunner.validateAdministratorArguments(destinationArgs)
reject { try BackupRunner.validateAdministratorArguments(standardArgs) }
reject { try BackupRunner.validateAdministratorArguments(destinationArgs+["--capture-rom"]) }
reject { try BackupRunner.validateAdministratorArguments(adminArgs+["--diagnose"]) }
print("PASS: explicit backup routes and destination authorization guards.")
let trickyPath = backupFolder.appendingPathComponent("name ' ; $() `test` file").path
try BackupRunner.validateAdministratorArguments(["--dump","--capture-rom","--output",trickyPath,"--identity",routeIdentity])
reject { try BackupRunner.validateAdministratorArguments(["--dump","--capture-rom","--output","/tmp/bad\0path","--identity",routeIdentity]) }
reject { try BackupRunner.validateAdministratorArguments(["--dump","--capture-rom","--output","relative","--identity",routeIdentity]) }
print("PASS: direct authorization argument allow-list, literal path preservation and embedded NUL rejection.")

check(OTA.custom("Pocket AMP_801") && !OTA.custom("ota-Pocket AMP_801") && !OTA.custom("Pocket AMP_911"),"custom identities separate from Pendel")
reject { _=try pkg.approvingCustom(expectedSHA:pkg.sha) }
check(!pkg.permits("Pocket AMP_911"),"unapproved package never arms")
check(OTA.pendel("Pocket AMP_911") && OTA.allowed("Pocket AMP_801"),"Pendel and custom backup identities")

// Structural synthetic package with injected digest: no actual firmware or USB used.
func testPendelPackage(_ id:String,_ hash:String) throws -> FirmwarePackage {
    let fl=[UInt8](repeating:0x55,count:0xA5000)
    var ld=[UInt8](repeating:0x23,count:128)
    ld.replaceSubrange(76..<92,with:Array("PENDEL-LOADER-01".utf8))
    let tab=entry(0,224,fl)+entry(100,224+fl.count,ld)
    var h=[UInt8](repeating:0,count:64);put(&h,2,2,FirmwarePackage.crc(tab));put(&h,4,4,224+fl.count+ld.count);put(&h,8,2,2)
    h.replaceSubrange(16..<22,with:"AC791N".utf8);put(&h,0,2,FirmwarePackage.crc(Array(h.dropFirst(2))))
    let im=FirmwarePackage.decode(h)+tab+fl+ld;let n=Array(id.utf8);var raw=[UInt8]()
    for i in 0..<20 {raw += im[i*47..<i*47+47];raw.append(i<n.count ? n[i]+UInt8(i+1):125)}
    raw += im[940...]
    return try FirmwarePackage.parse(raw,sha256:{_ in hash})
}
let rollback=try testPendelPackage("Pocket AMP_911",FirmwarePackage.pendel911SHA)
check(rollback.trusted && rollback.pendelRollback && rollback.usesPendelLoader,"exact Pendel release trusted")
check(rollback.permits("Pocket AMP_801") && rollback.permits("ota-Pocket AMP_900"),"normal and interrupted rollback")
check(!rollback.permits("URM Tour FX_007") && !rollback.permits("ota-Pocket AMP_105") && !rollback.permits("Pocket AMP_911"),"wrong identities refused")
check(rollback.acceptsBackup(identity:"Pocket AMP_911",size:1048576,for:"ota-Pocket AMP_900"),"same-unit prior Pendel backup allowed for emergency")
check(!rollback.acceptsBackup(identity:"URM Tour FX_007",size:1048576,for:"ota-Pocket AMP_900") && !rollback.acceptsBackup(identity:"Pocket AMP_911",size:524288,for:"ota-Pocket AMP_900"),"foreign/short backup refused")
let badRollback=try testPendelPackage("Pocket AMP_911",String(repeating:"0",count:64))
check(!badRollback.trusted,"other Pendel hashes refused")
reject {try rollback.validateRecoveryLayout([UInt8](repeating:0,count:1048576))}
fake.id="Pocket AMP_801";fake.nextLoader="ota-Pocket AMP_900";fake.nextProduct="Pocket AMP_911";fake.arms=0
let rollbackResult=try updater.update(rollback,try updater.detect(fake.port))
check(rollbackResult=="Pocket AMP_911" && fake.arms==2,"mock Pocket FX to Pendel rollback")
fake.id="ota-Pocket AMP_900";fake.arms=0
let resumeRollback=try updater.update(rollback,try updater.detect(fake.port))
check(resumeRollback=="Pocket AMP_911" && fake.arms==1,"mock emergency Pendel rollback")
print("PASS: pinned Pendel rollback trust, backup compatibility, invalid layout refusal, normal and loader recovery simulation.")

// Selection regression: one nested folder, manifest selection, ambiguous parent,
// missing manifest and symlink rejection. Verification itself stays strict.
let importRoot = FileManager.default.temporaryDirectory.appendingPathComponent("PocketFX-import-"+UUID().uuidString)
try FileManager.default.createDirectory(at:importRoot,withIntermediateDirectories:false)
defer { try? FileManager.default.removeItem(at:importRoot) }
let nested = importRoot.appendingPathComponent("Pendel")
try FileManager.default.createDirectory(at:nested,withIntermediateDirectories:false)
let selectedManifest = nested.appendingPathComponent("manifest.json")
try Data("{}".utf8).write(to:selectedManifest)
func canonicalTestPath(_ u: URL) -> String { u.resolvingSymlinksInPath().standardizedFileURL.path }
check(canonicalTestPath(try BackupEvidence.resolveSelection(nested)) == canonicalTestPath(nested),"direct backup folder")
check(canonicalTestPath(try BackupEvidence.resolveSelection(importRoot)) == canonicalTestPath(nested),"single nested backup")
check(canonicalTestPath(try BackupEvidence.resolveSelection(selectedManifest)) == canonicalTestPath(nested),"manifest selection")
let other = importRoot.appendingPathComponent("other")
try FileManager.default.createDirectory(at:other,withIntermediateDirectories:false)
try Data("{}".utf8).write(to:other.appendingPathComponent("manifest.json"))
reject { _=try BackupEvidence.resolveSelection(importRoot) }
let empty = importRoot.appendingPathComponent("empty")
try FileManager.default.createDirectory(at:empty,withIntermediateDirectories:false)
reject { _=try BackupEvidence.resolveSelection(empty) }
let link = importRoot.appendingPathComponent("alias")
try FileManager.default.createSymbolicLink(at:link,withDestinationURL:nested)
reject { _=try BackupEvidence.resolveSelection(link) }
let zipped = importRoot.appendingPathComponent("backup.zip")
try Data([1]).write(to:zipped)
reject { _=try BackupEvidence.resolveSelection(zipped) }
let betaWrongLoader = try testPendelPackage("Pocket AMP_801",FirmwarePackage.beta1SHA)
check(!betaWrongLoader.pinnedBeta && !betaWrongLoader.trusted,"beta hash alone cannot approve mismatched loader fixture")
print("PASS: direct, nested and manifest selection; ambiguous, missing, ZIP and symlink refusals; beta loader guard.")

let checksumName="PocketFX-0.7.0-beta.7.fwsc"
let beta7=FirmwarePackage.betaHashes["Pocket AMP_807"]!
let checksumData=Data((beta7+"  "+checksumName+"\n").utf8)
let parsedChecksum=try FirmwareInput.digest(checksumData,name:checksumName)
check(parsedChecksum==beta7,"filename-matched SHA-256")
reject {_=try FirmwareInput.digest(checksumData,name:"other.fwsc")}
reject {_=try FirmwareInput.digest(checksumData+checksumData,name:checksumName)}
check(rollback.acceptsBackup(identity:"Pocket AMP_802",size:1048576,for:"Pocket AMP_806"),"reuse previous compatible recovery backup")
let badBeta7=try testPendelPackage("Pocket AMP_807",beta7)
check(!badBeta7.trusted,"known beta rejects wrong loader")
reject {_=try badBeta7.approvingCustom(expectedSHA:beta7)}
print("PASS: automatic checksum parsing, wrong filename/duplicate refusal, prior compatible backup and known release loader guards.")

// Separate FM-1 test: a reviewed loader and geometry are required even when a
// checksum is supplied. Synthetic transport is not physical validation.
check(OTA.fm1("FM-1_015") && OTA.fm1("FM-1_016") && OTA.fm1("FM-1_97010201") && OTA.fm1("ota-FM-1_900"),"FM-1 identities")
check(!OTA.fm1("ota-FM-1_015") && !OTA.fm1("FM-1_123") && !OTA.allowed("FM-1_015"),"FM-1 cannot enter AMP backup")
let fmUnparsed=FirmwarePackage(product:"FM-1_97010201",image:img,sha:FirmwarePackage.fm1USB1SHA,loaderHash:FirmwarePackage.fm1LoaderSHA)
check(!fmUnparsed.trusted && !fmUnparsed.permits("FM-1_015"),"FM-1 raw metadata is not approval")
reject{_=try fmUnparsed.approvingCustom(expectedSHA:FirmwarePackage.fm1USB1SHA)}
check(!testPkg.permits("FM-1_015"),"AMP package cannot cross-flash FM-1")
if let path=ProcessInfo.processInfo.environment["POCKETFX_FM1_FIXTURE"] {
    let data=try Data(contentsOf:URL(fileURLWithPath:path))
    // CI/local harness supplies SHA-256 using the OS shasum tool, not fixture hashes.
    func actualHash(_ bytes:[UInt8])->String {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! Data(bytes).write(to:dir);defer{try? FileManager.default.removeItem(at:dir)}
        let proc=Process(),pipe=Pipe()
        proc.executableURL=URL(fileURLWithPath:"/usr/bin/shasum");proc.arguments=["-a","256",dir.path]
        proc.standardOutput=pipe;try! proc.run()
        let out=pipe.fileHandleForReading.readDataToEndOfFile();proc.waitUntilExit()
        precondition(proc.terminationStatus==0)
        return String(data:out,encoding:.utf8)!.split(separator:" ").first.map(String.init)!
    }
    let p=try FirmwarePackage.parse(Array(data),sha256:actualHash)
    check(p.fm1Pinned && p.trusted && p.isFM1,"actual PlayLoop parsed")
    check(p.permits("FM-1_015") && p.permits(p.product) && p.permits("ota-FM-1_900"),"FM-1 normal, same version, resume")
    check(!p.permits("Pocket AMP_105") && !p.permits("STARRYPAD MINI_010") && !p.permits("ota-FM-1_015"),"cross-family and foreign loader refusal")
    check(!p.acceptsBackup(identity:"FM-1_015",size:1048576,for:"FM-1_015"),"AMP backup is not FM1 recovery")
    var corrupted=Array(data);corrupted[corrupted.count-20]^=1
    reject{_=try FirmwarePackage.parse(corrupted,sha256:actualHash)}
    let rec=FM1Recovery(url:URL(fileURLWithPath:"/tmp/stock.fwsc"),sha:"db1642b2b6fa5c2cccb11ffd13878068bb28601678d3644049f99dc40e7edb8a",identity:"FM-1_015")
    check(rec.permits(p,device:"FM-1_015") && !rec.permits(p,device:"FM-1_016"),"matching stock recovery")
    let t=FakeTransport();t.id="FM-1_015";t.nextLoader="ota-FM-1_900";t.nextProduct=p.product
    let u=Updater(t,log:{_ in},progress:{_,_ in})
    let detected=try u.detect(t.port)
    check(try u.update(p,detected)==p.product && t.arms==2,"FM-1 two phases")
    t.arms=0;let same=try u.detect(t.port)
    check(try u.update(p,same)==p.product && t.arms==2,"FM-1 same identity reflash")
    t.id="ota-FM-1_900";t.arms=0
    check(try u.update(p,u.detect(t.port))==p.product && t.arms==1,"FM-1 loader resume")
    t.id="Pocket AMP_105";t.arms=0
    reject{_=try u.update(p,u.detect(t.port))};check(t.arms==0,"FM-1 foreign target cannot arm")
    print("PASS: actual PlayLoop FWSC, separate FM-1 profile, two-phase, same-ID reflash, resume and cross-family guards.")
} else {print("FM-1 actual artifact fixture not provided; generic identity and trust guards exercised.")}

// FM-1 authorization never routes through the AMP dump arguments.
try BackupRunner.validateAdministratorArguments(["--fm1-check-output","--output","/tmp/fm1","--identity","FM-1_97010201"])
try BackupRunner.validateAdministratorArguments(["--fm1-dump","--output","/tmp/fm1","--identity","FM-1_015"])
for id in ["Pocket AMP_105","STARRYPAD MINI_010","ota-FM-1_900","FM-1_123"] {
    reject {try BackupRunner.validateAdministratorArguments(["--fm1-dump","--output","/tmp/fm1","--identity",id])}
}
reject {try BackupRunner.validateAdministratorArguments(["--fm1-dump","--output","/tmp/fm1","--identity","FM-1_015","--write"])}
reject {try BackupRunner.validateAdministratorArguments(["--dump","--capture-rom","--output","/tmp/fm1","--identity","FM-1_015"])}
let fmFolder=FileManager.default.temporaryDirectory.appendingPathComponent("PocketFM1-test-"+UUID().uuidString)
try FileManager.default.createDirectory(at:fmFolder,withIntermediateDirectories:false)
defer {try? FileManager.default.removeItem(at:fmFolder)}
let fmData=Data((0..<1048576).map{UInt8(truncatingIfNeeded:$0)})
let fmBin=fmFolder.appendingPathComponent("fm1.bin")
let fmJSON=fmFolder.appendingPathComponent("fm1.json")
try fmData.write(to:fmBin)
var fmMeta:[String:Any]=["model":"FM-1","original_identity":"FM-1_015","flash_size":1048576,
    "reads_match":true,"chip_crc32_match":true,"chip key":"0x980F","flash":"0x856014",
    "unit id":"0123456789abcdef","sha256":fixtureHash(fmData),"fm1kit_commit":"408ac4c0e7b7cec0ffb0b008431108bb24074261"]
func saveFM1Meta()throws {try JSONSerialization.data(withJSONObject:fmMeta).write(to:fmJSON)}
try saveFM1Meta()
let fmEvidence=try FM1BackupEvidence.verify(folder:fmFolder,hash:fixtureHash)
func expectFM1(_ selection: URL) throws {
    guard case .fm1(let routed) = try VerifiedBackupSelection.verify(selection,hash:fixtureHash) else {fatalError("wrong backup family")}
    check(routed.sha256 == fmEvidence.sha256 && routed.unitID == fmEvidence.unitID,"FM-1 automatic routing")
}
try expectFM1(fmFolder)
try expectFM1(fmJSON)
let routingRoot = FileManager.default.temporaryDirectory.appendingPathComponent("PocketRouting-"+UUID().uuidString)
try FileManager.default.createDirectory(at:routingRoot,withIntermediateDirectories:false)
defer {try? FileManager.default.removeItem(at:routingRoot)}
let nestedFM = routingRoot.appendingPathComponent("FM1-A")
try FileManager.default.copyItem(at:fmFolder,to:nestedFM)
try expectFM1(routingRoot)
let routedAMP = routingRoot.appendingPathComponent("AMP")
try FileManager.default.createDirectory(at:routedAMP,withIntermediateDirectories:false)
try backupData.write(to:routedAMP.appendingPathComponent("flash-1.bin"))
try backupData.write(to:routedAMP.appendingPathComponent("flash-2.bin"))
let ampManifest = routedAMP.appendingPathComponent("manifest.json")
try JSONSerialization.data(withJSONObject:manifest).write(to:ampManifest)
for choice in [routedAMP,ampManifest] {
    guard case .amp(let routed) = try VerifiedBackupSelection.verify(choice,hash:fixtureHash) else {fatalError("wrong AMP backup family")}
    check(routed.sha256 == fixtureHash(backupData),"AMP automatic routing")
}
reject { _=try VerifiedBackupSelection.verify(routingRoot,hash:fixtureHash) }
let mixed = nestedFM.appendingPathComponent("manifest.json")
try Data("{}".utf8).write(to:mixed)
reject { _=try VerifiedBackupSelection.verify(nestedFM,hash:fixtureHash) }
try FileManager.default.removeItem(at:mixed)
let nestedBin=nestedFM.appendingPathComponent("fm1.bin")
try FileManager.default.removeItem(at:nestedBin)
reject { _=try VerifiedBackupSelection.verify(nestedFM,hash:fixtureHash) }
try FileManager.default.createSymbolicLink(at:nestedBin,withDestinationURL:fmBin)
reject { _=try VerifiedBackupSelection.verify(nestedFM,hash:fixtureHash) }
let linkedFM=routingRoot.appendingPathComponent("alias")
try FileManager.default.createSymbolicLink(at:linkedFM,withDestinationURL:fmFolder)
reject { _=try VerifiedBackupSelection.verify(linkedFM,hash:fixtureHash) }
reject { _=try VerifiedBackupSelection.verify(zipped,hash:fixtureHash) }
check(UpdateRecoveryKind.choose(identity:nil,packageIsFM1:nil) == .neutral,"unidentified UI neutral")
check(UpdateRecoveryKind.choose(identity:nil,packageIsFM1:false) == .neutral,"non-FM1 file alone not AMP")
check(UpdateRecoveryKind.choose(identity:nil,packageIsFM1:true) == .fm1,"verified FM-1 package UI")
check(UpdateRecoveryKind.choose(identity:"FM-1_015",packageIsFM1:nil) == .fm1,"identified FM-1 UI")
check(UpdateRecoveryKind.choose(identity:"Pocket AMP_105",packageIsFM1:nil) == .amp,"identified AMP UI")
check(UpdateRecoveryKind.choose(identity:"URM Tour FX_007",packageIsFM1:false) == .amp,"identified Fame UI")
check(UpdateRecoveryKind.choose(identity:"FM-1_015",packageIsFM1:false) == .neutral,"conflicting device/package UI")
check(UpdateRecoveryKind.choose(identity:"Pocket AMP_105",packageIsFM1:true) == .neutral,"reverse conflicting device/package UI")
check(UpdateRecoveryKind.choose(identity:"STARRYPAD MINI_010",packageIsFM1:nil) == .neutral,"unsupported device UI neutral")
print("PASS: automatic backup routing, mixed/incomplete/symlink/ZIP refusal and neutral recovery UI policy.")
check(fmEvidence.identity=="FM-1_015" && fmEvidence.unitID=="0123456789abcdef","FM-1 backup evidence")
fmMeta["chip_crc32_match"]=false;try saveFM1Meta()
reject{_=try FM1BackupEvidence.verify(folder:fmFolder,hash:fixtureHash)}
fmMeta["chip_crc32_match"]=true;try saveFM1Meta()
var badFM=fmData;badFM[100]^=1;try badFM.write(to:fmBin)
reject{_=try FM1BackupEvidence.verify(folder:fmFolder,hash:fixtureHash)}
reject{_=try VerifiedBackupSelection.verify(fmFolder,hash:fixtureHash)}
print("PASS: FM-1 separate administrator route and backup evidence guards.")

// Official firmware restore cannot use the AMP backup or a loader identity.
let restoreStock=FM1Recovery(url:URL(fileURLWithPath:"/tmp/stock.fwsc"),sha:"db1642b2b6fa5c2cccb11ffd13878068bb28601678d3644049f99dc40e7edb8a",identity:"FM-1_015")
let restoreEvidence=FM1BackupEvidence(directory:fmFolder,identity:"FM-1_97010201",sha256:fixtureHash(fmData),unitID:"0123456789abcdef",flashID:"0x856014")
check(FM1StockRestore.permits(device:"FM-1_97010201",backup:restoreEvidence,stock:restoreStock),"stock restore gate")
check(!FM1StockRestore.permits(device:"ota-FM-1_900",backup:restoreEvidence,stock:restoreStock),"no blind loader resume")
check(!FM1StockRestore.permits(device:"FM-1_97010201",backup:nil,stock:restoreStock),"backup mandatory")
check(!FM1StockRestore.permits(device:"FM-1_97010201",backup:fmEvidence,stock:restoreStock),"wrong firmware backup refused")
print("PASS: official FM-1 stock restore preconditions.")

// Separate explicit restore authorization, never an arbitrary privileged write.
try BackupRunner.validateAdministratorArguments(["--fm1-restore","--output","/tmp/new","--identity","FM-1_015","--source","/tmp/old","--sha256",String(repeating:"a",count:64)])
reject{try BackupRunner.validateAdministratorArguments(["--fm1-restore","--output","/tmp/new","--identity","Pocket AMP_105","--source","/tmp/old","--sha256",String(repeating:"a",count:64)])}
reject{try BackupRunner.validateAdministratorArguments(["--fm1-restore","--output","/tmp/new","--identity","FM-1_015","--source","/tmp/new","--sha256",String(repeating:"a",count:64)])}
reject{try BackupRunner.validateAdministratorArguments(["--fm1-restore","--output","/tmp/new","--identity","FM-1_015","--source","/tmp/old","--sha256","bad"])}
print("PASS: raw restore argument scope.")



// Separate controller flash-view reader: only identity and read commands are permitted.
final class PadFixtureTransport: DeviceTransport {
    let port=DevicePort(source:11,destination:12,name:"SINCO SMC-PAD-Private")
    var id="SMC-PAD_004", reads=0, sent=[UInt8](), corrupt=false
    var extra=false
    func ports()->[DevicePort] {
        let regular=DevicePort(source:13,destination:14,name:"SINCO")
        return extra ? [port,regular,DevicePort(source:21,destination:22,name:"SINCO SMC-PAD-Private")] : [port,regular]
    }
    func open(_ port: DevicePort)throws->DeviceLink {
        guard port==self.port else{throw FXError("wrong endpoint")}
        return PadFixtureLink(self)
    }
}
final class PadFixtureLink:DeviceLink {
    let t:PadFixtureTransport;var q=[OTAFrame]()
    init(_ t:PadFixtureTransport){self.t=t}
    func clear(){q=[]}
    func close(){}
    func read(_ seconds:TimeInterval)throws->OTAFrame?{q.isEmpty ? nil : q.removeFirst()}
    func send(_ bytes:[UInt8])throws{
        guard let f=OTA.parse(bytes),[OTA.identity,PadStockRead.command].contains(f.command) else{throw FXError("non-read command refused")}
        t.sent.append(f.command)
        if f.command==OTA.identity{q.append(OTAFrame(command:f.command,payload:Array(t.id.utf8)+[0]));return}
        let a=OTA.le(f.payload,1,4)
        guard f.payload.count==8,f.payload[0]==0,OTA.le(f.payload,5,3)==256 else{throw FXError("bad read")}
        t.reads+=1
        var p=f.payload+(0..<256).map{UInt8(truncatingIfNeeded:a/256+$0)}
        if t.corrupt && t.reads==2049{p[8]^=1}
        q.append(OTAFrame(command:f.command,payload:p))
    }
}
let pad=PadFixtureTransport(),pd=Detected(port:pad.port,identity:pad.id)
check(PadStockRead.knownIdentity("STARRYPAD MINI_010") && PadStockRead.knownIdentity("SMC-PAD Pocket_100"),"pad identity families")
check(!PadStockRead.knownIdentity("ota-SMC-PAD_004") && !OTA.allowed(pad.id),"no pad OTA/ROM authorization")
check(PadStockRead.eligible(pad.ports(),pd),"private port can coexist with normal MIDI ports")
pad.extra=true;reject{_=try PadStockRead.capture(pad,pd,progress:{_,_ in})};check(pad.sent.isEmpty,"ambiguous ports refused before sending")
pad.extra=false
reject{_=try PadStockRead.request(-256)};reject{_=try PadStockRead.request(1)};reject{_=try PadStockRead.request(0x80000)}
let padReads=try PadStockRead.capture(pad,pd,progress:{_,_ in})
check(padReads.0.count==524288 && padReads.0==padReads.1 && pad.reads==4096,"two matching complete CPU views")
check(Set(pad.sent)==Set([OTA.identity,PadStockRead.command]),"only identity/read messages")
let badPadFrame=OTAFrame(command:0x23,payload:[0,0,0,0,0,0,1,0]+[UInt8](repeating:0,count:255))
reject{_=try PadStockRead.block(badPadFrame,0)}
let foreignPadFrame=OTAFrame(command:0x23,payload:[0,0,1,0,0,0,1,0]+[UInt8](repeating:0,count:256))
reject{_=try PadStockRead.block(foreignPadFrame,0)}
pad.reads=0;pad.corrupt=true;reject{_=try PadStockRead.capture(pad,pd,progress:{_,_ in})}
print("PASS: pad private endpoint selection, two 512 KiB read-only captures, response bounds, mismatch rejection; no OTA/erase/write authorization.")

check(PadStockRead.privateName("Pad Private · SINCO · entity 3"),"explicit private label")
check(!PadStockRead.privateName("Pad MIDI · SINCO · ambiguous Private IN"),"ambiguous label cannot become private")
check(PadStockRead.padName("STARRYPAD MINI") && !PadStockRead.padName("Pocket AMP"),"pad label classification")


// HUSH research must never admit a package or a device to an update route.
check(HushResearch.isHushIdentity("HUSH-I-PRO_056"),"HUSH identity recognition")
check(!HushResearch.isHushIdentity("ota-HUSH-I-PRO_056") && !HushResearch.isHushIdentity("HUSH-I-PRO_56"),"no loader or malformed identity")
for identity in ["HUSH-I-PRO_056", "BlackBox_023"] {
    check(HushResearch.isResearchIdentity(identity) && !OTA.allowed(identity) && !OTA.fm1(identity),"research target is not an update target")
    let candidate = FirmwarePackage(product:identity,image:[],sha:"synthetic",loaderHash:"synthetic")
    check(!candidate.trusted && !candidate.permits(identity) && !candidate.permits("Pocket AMP_105"),"research package never installable")
    reject { _ = try candidate.approvingCustom(expectedSHA:"synthetic") }
}
reject { _ = try HushResearch.inspect(raw, hash: {_ in "synthetic"}) }
var hushBank = [UInt8](repeating: 0xff, count: 21*8192)
func syntheticHushSlot(_ i:Int, _ kind:String, _ label:String) {
    let o = i*8192
    hushBank.replaceSubrange(o..<o+16,with:[UInt8](repeating:0,count:16))
    hushBank.replaceSubrange(o..<o+kind.utf8.count,with:kind.utf8)
    hushBank.replaceSubrange(o+4..<o+4+label.utf8.count,with:label.utf8)
}
syntheticHushSlot(0,"CAB","Test")
syntheticHushSlot(20,"AM2","Od")
let hushSlots = try HushResearch.inspectResource(hushBank)
check(hushSlots.count==21 && hushSlots[0].kind=="CAB" && hushSlots[1].kind=="Empty" && hushSlots[20].name=="Od","read-only resource inventory")
reject { _ = try HushResearch.inspectResource(Array(hushBank.dropLast())) }
hushBank[8192] = 0
reject { _ = try HushResearch.inspectResource(hushBank) }
// Optional locally acquired vendor files; never add them to Git or CI artifacts.
for (variable, identity, base, appSize, hasUSR) in [
    ("POCKET_HUSH_FIXTURE","HUSH-I-PRO_056",0x4000,513068,true),
    ("POCKET_BLACKBOX_FIXTURE","BlackBox_023",0x6000,624828,false)
] {
    if let path = ProcessInfo.processInfo.environment[variable] {
        let bytes = Array(try Data(contentsOf:URL(fileURLWithPath:path)))
        let report = try HushResearch.inspect(bytes,hash:{_ in "local-fixture-test"})
        check(report.identity==identity && report.appBase==base && report.appBytes==appSize,"vendor firmware geometry")
        check(report.regions.contains(where:{$0.name=="USR"})==hasUSR,"explicit directory declarations only")
        check((report.modelTags["AM2"] ?? 0)>0,"AM2 marker")
        check(((report.modelTags["NAM"] ?? 0)>0) == !hasUSR,"NAM marker")
        var corrupted = bytes
        // Modify a byte in the unflagged flash member; must fail container CRC.
        corrupted[0x1000] ^= 1
        reject { _ = try HushResearch.inspect(corrupted,hash:{_ in "local-fixture-test"}) }
    }
}
print("PASS: HUSH research-only identity/resource gates and optional vendor fixture checks.")


// Construct a complete, tiny artificial research package. No vendor bytes.
func researchRow(_ label:String,_ address:Int,_ length:Int,_ flags:UInt8,_ end:Bool,_ dataCRC:Int = 0)->[UInt8] {
    var row=[UInt8](repeating:0,count:32)
    put(&row,2,2,dataCRC);put(&row,4,4,address);put(&row,8,4,length)
    row[12]=flags;put(&row,14,2,end ? 1:0)
    row.replaceSubrange(16..<16+label.utf8.count,with:label.utf8)
    put(&row,0,2,FirmwarePackage.crc(Array(row.dropFirst(2))))
    return row
}
func syntheticHushFWSC(corruptApp:Bool = false)->[UInt8] {
    var flash=[UInt8](repeating:0xff,count:0x5000)
    flash.replaceSubrange(0..<32,with:FirmwarePackage.decode([UInt8](repeating:0,count:32)))
    flash.replaceSubrange(32..<64,with:FirmwarePackage.decode(researchRow("isd_config.ini",0x200,34,2,false)))
    flash.replaceSubrange(64..<96,with:FirmwarePackage.decode(researchRow("app_dir_head",0x4000,0xffffffff,0x81,true)))
    // Zero seed has zero CRC, and derives 0xffff.
    flash.replaceSubrange(0x200..<0x222,with:[UInt8](repeating:0,count:34))
    let application=Array("AM2".utf8)+[0], config=[UInt8](repeating:0x42,count:4)
    var area=[UInt8](repeating:0xff,count:0x128)
    area.replaceSubrange(32..<64,with:researchRow("app.bin",0x120,4,0x82,false,FirmwarePackage.crc(application)))
    area.replaceSubrange(64..<96,with:researchRow("cfg_tool.bin",0x124,4,0x82,true,FirmwarePackage.crc(config)))
    area.replaceSubrange(0x120..<0x124,with:application)
    area.replaceSubrange(0x124..<0x128,with:config)
    if corruptApp { area[0x120] ^= 1 }
    area.replaceSubrange(0..<32,with:researchRow("app_area_head",0x02000120,area.count,0x83,false,FirmwarePackage.crc(Array(area.dropFirst(32)))))
    for i in stride(from:0,to:area.count,by:32) {
        var key=0xffff^(i>>2)
        for j in i..<min(i+32,area.count) {
            flash[0x4000+j]=area[j]^UInt8(key&255)
            key=((key<<1)^((key&0x8000) != 0 ? 0x1021:0))&65535
        }
    }
    let loader=[UInt8](repeating:0x23,count:128)
    let table=entry(0,224,flash)+entry(100,224+flash.count,loader)
    var header=[UInt8](repeating:0,count:64)
    put(&header,2,2,FirmwarePackage.crc(table));put(&header,4,4,224+flash.count+loader.count)
    put(&header,8,2,2);header.replaceSubrange(16..<22,with:"AC791N".utf8)
    put(&header,0,2,FirmwarePackage.crc(Array(header.dropFirst(2))))
    let image=FirmwarePackage.decode(header)+table+flash+loader
    let name=Array("HUSH-I-PRO_056".utf8)
    var result=[UInt8]()
    for i in 0..<20 {
        result += image[i*47..<i*47+47]
        result.append(i<name.count ? name[i]+UInt8(i+1):125)
    }
    result += image[940...]
    return result
}
let artificialHush=try HushResearch.inspect(syntheticHushFWSC(),hash:{_ in "synthetic"})
check(artificialHush.appBase==0x4000 && artificialHush.appBytes==4 && artificialHush.modelTags["AM2"]==1,"full synthetic HUSH container and app decode")
reject { _ = try HushResearch.inspect(syntheticHushFWSC(corruptApp:true),hash:{_ in "synthetic"}) }
print("PASS: synthetic HUSH directory, app CRC and marker scan.")


var syntheticBP=[UInt8](repeating:0,count:506)
syntheticBP[0]=0xa5;syntheticBP[1]=0x5a
for i in 0..<18 { syntheticBP[2+i*28+26]=99 }
syntheticBP[2]=0x34;syntheticBP[3]=0x12
let bpRecords=try HushResearch.inspectPresetBank(syntheticBP)
check(bpRecords.count==18 && bpRecords[0].words[0]==0x1234 && bpRecords[17].words[13]==99,"HUSH preset record structure")
reject { _ = try HushResearch.inspectPresetBank(Array(syntheticBP.dropLast())) }
syntheticBP[28]=0
reject { _ = try HushResearch.inspectPresetBank(syntheticBP) }
print("PASS: HUSH preset resource record inventory.")


// Hardware-captured wire fixtures from walbertfreitas/cubebaby-editor,
// tests/test_protocol.py (MIT); bank and preset contents below are synthetic.
let cubeIdentityFrame=OTA.parse(bytes("F0 00 32 45 58 01 00 40 29 49 1C 0D 7A 54 65 50 3A 62 4A 09 0A 26 2C 1E 10 20 40 00 01 12 60 04 0A 15 2C 5C 40 11 43 07 F7"))!
let cubeInfoFrame=OTA.parse(bytes("F0 00 32 0D 61 01 00 00 00 00 42 00 00 40 02 00 00 01 00 00 00 60 79 13 00 00 00 00 18 00 00 00 00 06 00 00 00 69 00 40 06 F7"))!
check(try CubeBabyRead.request(bank:0,address:0x2100,count:20)==bytes("F0 00 32 0D 41 00 00 00 00 00 42 00 00 40 02 00 00 4A 01 F7"),"Cube Baby captured read request")
check(try CubeBabyRead.block(cubeInfoFrame,bank:0,address:0x2100,count:20)==Data(CubeBabyRead.modelInfo),"Cube Baby captured model response")
for bank in [-1,1,6,255] {reject{_=try CubeBabyRead.request(bank:bank,address:0,count:1)}}
reject{_=try CubeBabyRead.request(bank:0,address:CubeBabyRead.size,count:1)}
reject{_=try CubeBabyRead.request(bank:0,address:0,count:114)}
reject{_=try CubeBabyRead.request(bank:5,address:47,count:2)}
reject{_=try CubeBabyRead.block(cubeInfoFrame,bank:0,address:0x2101,count:20)}
final class CubeFixture:DeviceTransport {
    let port=DevicePort(source:31,destination:32,name:"USB2.0 Device")
    var sent=[UInt8](), extra=false, wrongModel=false, corruptEcho=false, changePreset=false, presetReads=0
    var directModelOverlay=false
    var image=(0..<CubeBabyRead.size).map{UInt8($0 % 251)}
    init(){image.replaceSubrange(0x2100..<0x2114,with:CubeBabyRead.modelInfo)}
    func ports()->[DevicePort]{extra ? [port,DevicePort(source:33,destination:34,name:"Another device")] : [port]}
    func open(_ port:DevicePort)throws->DeviceLink {
        guard port==self.port else{throw FXError("wrong endpoint")}
        return CubeFixtureLink(self)
    }
}
final class CubeFixtureLink:DeviceLink {
    let t:CubeFixture;var q=[OTAFrame]()
    init(_ t:CubeFixture){self.t=t}
    func clear(){q=[]}
    func close(){}
    func read(_ seconds:TimeInterval)throws->OTAFrame?{q.isEmpty ? nil : q.removeFirst()}
    func send(_ raw:[UInt8])throws {
        guard let f=OTA.parse(raw),[OTA.identity,CubeBabyRead.command].contains(f.command) else{throw FXError("non-read command refused")}
        t.sent.append(f.command)
        if f.command==OTA.identity{q.append(cubeIdentityFrame);return}
        guard f.payload.count==8 else{throw FXError("bad read")}
        let bank=Int(f.payload[0]),address=OTA.le(f.payload,1,4),count=OTA.le(f.payload,5,3)
        _=try CubeBabyRead.request(bank:bank,address:address,count:count)
        var data=bank==0 ? Array(t.image[address..<address+count]) : (address..<address+count).map{UInt8($0)}
        if t.directModelOverlay && bank==0 && address==0x2100 && count==20{data=CubeBabyRead.modelInfo}
        if t.wrongModel && bank==0 && address==0x2100{data[4]^=1}
        if bank==5 {t.presetReads+=1;if t.changePreset && t.presetReads%2==0{data[0]^=1}}
        var hdr=f.payload
        if t.corruptEcho{hdr[1]^=1}
        q.append(OTAFrame(command:f.command,payload:hdr+data))
    }
}
let cube=CubeFixture()
let cubeDevice=Detected(port:cube.port,identity:CubeBabyRead.identity)
check(!OTA.allowed(cubeDevice.identity) && !TankGBackup.original(cubeDevice.identity),"Cube Baby does not inherit OTA or ROM backup")
cube.extra=true;reject{_=try CubeBabyRead.capture(cube,cubeDevice,full:false,progress:{_,_ in})};check(cube.sent.isEmpty,"multiple devices denied before requests");cube.extra=false
let cubeDetected=try Updater(cube,log:{_ in},progress:{_,_ in}).detect(cube.port)
check(cubeDetected==cubeDevice,"Cube Baby specific identity auto-detection")
let cubeUser=try CubeBabyRead.capture(cube,cubeDevice,full:false,progress:{_,_ in})
check(cubeUser["presets.bin"]?.count==48 && cubeUser["irs.bin"]?.count==32768 && cubeUser["bank0-1.bin"]==nil,"Cube Baby user data only")
let cubeFull=try CubeBabyRead.capture(cube,cubeDevice,full:true,progress:{_,_ in})
check(cubeFull["bank0-1.bin"]==Data(cube.image) && cubeFull["bank0-1.bin"]==cubeFull["bank0-2.bin"],"Cube Baby full matching CPU-view reads")
check(Set(cube.sent)==Set([OTA.identity,CubeBabyRead.command]),"Cube Baby exclusively identity/read requests")
cube.wrongModel=true;reject{_=try CubeBabyRead.capture(cube,cubeDevice,full:false,progress:{_,_ in})};cube.wrongModel=false
cube.corruptEcho=true;reject{_=try CubeBabyRead.capture(cube,cubeDevice,full:false,progress:{_,_ in})};cube.corruptEcho=false
cube.changePreset=true;cube.presetReads=0;reject{_=try CubeBabyRead.capture(cube,cubeDevice,full:false,progress:{_,_ in})}
cube.changePreset=false
// Both long captures must be retained even when a direct memory-region cross-check fails.
var retained=[String:Data]()
let savedInfo=Array(cube.image[0x2100..<0x2114])
// First exercise retention on a valid capture.
_=try CubeBabyRead.capture(cube,cubeDevice,full:true,preserve:{name,data in retained[name]=data},progress:{_,_ in})
check(retained["bank0-1.bin"]?.count==CubeBabyRead.size && retained["bank0-2.bin"]==retained["bank0-1.bin"] && savedInfo==CubeBabyRead.modelInfo,"both full captures retained separately")
cube.directModelOverlay=true;cube.image[0x2100]^=1
retained.removeAll()
reject{_=try CubeBabyRead.capture(cube,cubeDevice,full:true,preserve:{name,data in retained[name]=data},progress:{_,_ in})}
check(retained["bank0-1.bin"]==Data(cube.image) && retained["bank0-2.bin"]==retained["bank0-1.bin"],"failed direct model cross-check retains both matching bank captures")
print("PASS: Cube Baby AC captured frame fixtures, exact layout, user data and full dual capture, mismatch, preservation and forbidden-command gates.")


// Tank Pro independent protocol fixture; no real hardware or private firmware.
func proReply(_ header:[UInt8],_ data:[UInt8],command:UInt8=0x23)->[UInt8] {
    let payload=header+data
    let h:[UInt8]=[0,0x59,command,UInt8(truncatingIfNeeded:payload.count),UInt8(payload.count>>8),0]
    let checksum=UInt8(truncatingIfNeeded: ~payload.reduce(0){$0+Int($1)})
    return [0xf0]+OTA.pack(h+payload+[checksum])+[0xf7]
}
let proHeader=OTA.parse(try TankProRead.request(.usr,offset:0x1000,count:1024))!.payload
check(proHeader==[5,0,0x10,0,0x70,0,4,0],"Pro USR selector and 1024-byte read")
let proData=(0..<1024).map{UInt8(truncatingIfNeeded:$0)}
let largeProFrame=proReply(proHeader,proData)
check(largeProFrame.count==1190,"Pro maximal wire frame")
let largeParsed=OTA.parse(largeProFrame)!
check(try TankProRead.block(largeParsed,.usr,offset:0x1000,count:1024)==Data(proData),"Pro large response")
check(OTA.parse(proReply(proHeader,proData,command:0x30))==nil,"large OTA transfer frame refused")
var wrongCount=proHeader;wrongCount[5]=1
check(OTA.parse(proReply(wrongCount,proData))==nil,"large wrong count refused")
reject{_=try TankProRead.block(largeParsed,.usr,offset:0x2000,count:1024)}
reject{_=try TankProRead.request(.usr,offset:0x2BB000,count:1)}
reject{_=try TankProRead.request(.drumnote,offset:0,count:1025)}
reject{_=try TankProRead.request(.presets,offset:-1,count:1)}
reject{_=try TankProRead.request(.nam,offset:Int.max,count:1)}
check(OTA.parse(try TankProRead.request(.drumuser,offset:0,count:1024))?.payload == [6,0,0,0,0x10,0,4,0],"Pro drumuser selector")
check(OTA.parse(try TankProRead.request(.drumnote,offset:0,count:1024))?.payload == [6,0,0,0,0x20,0,4,0],"Pro drumnote selector")
check(TankProRead.knownIdentity("TANK PRO_040") && TankProRead.knownIdentity("TANK PRO_038") && !TankProRead.knownIdentity("TANK PRO_036") && !TankProRead.knownIdentity("ota-TANK PRO_040") && !TankProRead.knownIdentity("TANK-Gv2_099"),"Pro exact read identities")
check(!OTA.allowed("TANK PRO_040") && !OTA.fm1("TANK PRO_040") && !TankGBackup.original("TANK PRO_040"),"Pro excluded from other firmware writers and ROM helper")
check(TankProStock.identity(size:1326740,sha256:"6776a69fdef4c502d9e4ce415651e648897d1872e27b7556903cb2d7733f92ec")=="TANK PRO_040","Pro archived v040 hash")
check(TankProStock.identity(size:1314452,sha256:"fa0fce51d11eba39fad639f45e6c3f9fadc2cf728092b9fbf6d0909dab98f7c1")=="TANK PRO_036","Pro archived v036 hash")
check(TankProStock.identity(size:1326740,sha256:"fa0fce51d11eba39fad639f45e6c3f9fadc2cf728092b9fbf6d0909dab98f7c1")==nil,"Pro mixed file/hash refused")
final class ProFixture: DeviceTransport {
    let port=DevicePort(source:101,destination:102,name:"TANK PRO")
    var id="TANK PRO_040", extra=false, mismatch=false, corruptEcho=false, opens=0
    var sent=Set<UInt8>()
    func ports()->[DevicePort]{extra ? [port,DevicePort(source:1,destination:2,name:"Other")] : [port]}
    func open(_ port:DevicePort)throws->DeviceLink{opens+=1;return ProLink(self,pass:opens)}
}
final class ProLink: DeviceLink {
    let t:ProFixture, pass:Int
    var q=[OTAFrame]()
    init(_ t:ProFixture,pass:Int){self.t=t;self.pass=pass}
    func clear(){q=[]}
    func close(){}
    func read(_ seconds:TimeInterval)throws->OTAFrame?{q.isEmpty ? nil : q.removeFirst()}
    func send(_ bytes:[UInt8])throws {
        guard let f=OTA.parse(bytes),[OTA.identity,TankProRead.command].contains(f.command) else{throw FXError("Pro fixture refuses non-read command")}
        t.sent.insert(f.command)
        if f.command == OTA.identity {
            q.append(OTAFrame(command:OTA.identity,payload:Array(t.id.utf8)+[0]));return
        }
        guard f.payload.count==8 else{throw FXError("Pro fixture invalid read")}
        let address=OTA.le(f.payload,1,4), n=OTA.le(f.payload,5,3)
        guard let region=TankProRead.Region.allCases.first(where:{$0.area==f.payload[0] && address >= $0.base && address < $0.base+$0.size}) else{throw FXError("Pro fixture unknown region")}
        let offset=address-region.base
        _=try TankProRead.request(region,offset:offset,count:n)
        // Blank unpopulated drumuser slots are valid; presets and USR are patterned.
        var data=(0..<n).map {region == .drumuser ? UInt8(255) : UInt8(truncatingIfNeeded:offset+$0)}
        if t.mismatch && pass%2==0 && region == .presets && offset==0 {data[0]^=1}
        var echo=f.payload
        if t.corruptEcho {echo[1]^=1}
        q.append(OTAFrame(command:TankProRead.command,payload:echo+data))
    }
}
let pro=ProFixture()
let proDevice=Detected(port:pro.port,identity:pro.id)
pro.extra=true
reject{_=try TankProRead.capture(pro,proDevice,full:false,preserve:{_,_ in},progress:{_,_ in})}
check(pro.sent.isEmpty,"Pro multi-device denied before sending");pro.extra=false
var proFiles=[String:Data]()
let proFull=try TankProRead.capture(pro,proDevice,full:true,preserve:{name,data in proFiles[name]=data},progress:{_,_ in})
check(proFull.hashesNeeded==12 && proFull.savedPresetsMatchRAM==true,"Pro full manifest shape")
for r in TankProRead.Region.allCases {
    check(proFiles[r.name+"-1.bin"]?.count==r.size && proFiles[r.name+"-1.bin"]==proFiles[r.name+"-2.bin"],"Pro dual reads \(r.name)")
}
check(pro.sent==Set([OTA.identity,TankProRead.command]),"Pro sends only identity and read commands")
proFiles.removeAll()
let proQuick=try TankProRead.capture(pro,proDevice,full:false,preserve:{name,data in proFiles[name]=data},progress:{_,_ in})
check(proQuick.hashesNeeded==6 && proQuick.savedPresetsMatchRAM==nil && proFiles["usr-1.bin"]==nil,"Pro quick backup excludes long regions")
proFiles.removeAll();pro.mismatch=true
reject{_=try TankProRead.capture(pro,proDevice,full:false,preserve:{name,data in proFiles[name]=data},progress:{_,_ in})}
check(proFiles["presets-1.bin"] != nil && proFiles["presets-2.bin"] != nil && proFiles["presets-1.bin"] != proFiles["presets-2.bin"],"Pro mismatch retains both completed reads")
pro.mismatch=false;pro.corruptEcho=true
reject{_=try TankProRead.capture(pro,proDevice,full:false,preserve:{_,_ in},progress:{_,_ in})}
pro.corruptEcho=false;pro.id="TANK-Gv2_099"
reject{_=try TankProRead.capture(pro,proDevice,full:false,preserve:{_,_ in},progress:{_,_ in})}
print("PASS: Tank Pro exact identities, bounded 1 KiB reads, quick/full dual-pass backups, diagnostic retention, stock hash pins and no write admission.")


// Galaxia/Elemental Pro must use the live model response, never the USB
// descriptor, FM-1 name, a prefix of a serial, or a stale loader identity.
for id in ["Galaxia_002","Galaxia_004","ELEMENTAL PRO_001","ELEMENTAL PRO_004","SDK-Galaxia_900"] {
    check(OTA.galaxiaNormal(id) && !OTA.fm1(id) && !OTA.allowed(id),"isolated stereo-pedal identity "+id)
}
for id in ["FM-1_015","USB Composite Device","Galaxia","Galaxia_999","ota-SDK-Galaxia_900","ota-(unnamed)_0","ELEMENTAL PRO_004x"] {
    check(!OTA.galaxiaNormal(id),"unqualified identity "+id)
}
check(OTA.galaxiaLoader("ota-SDK-Galaxia_900",product:"SDK-Galaxia_900"),"SDK loader identity")
check(!OTA.galaxiaLoader("ota-FM-1_900",product:"SDK-Galaxia_900"),"FM1 loader denied")
check(!OTA.galaxiaLoader("ota-(unnamed)_0",product:"SDK-Galaxia_900"),"blank SDK loader denied")
check(OTA.galaxiaLoader("ota-(unnamed)_0",product:"Galaxia_004"),"vendor blank loader only in bound handoff")
check(!OTA.galaxiaLoader("ota-ELEMENTAL PRO_004",product:"Galaxia_004"),"foreign vendor loader denied")
let gxFake=FirmwarePackage(product:"SDK-Galaxia_900",image:img,sha:"de31580dad0dd51557cd2ef06fe322db33d6e898bdf32f07aede52b9a7c3f4b9",loaderHash:FirmwarePackage.galaxiaSDKLoader)
check(!gxFake.trusted && !gxFake.permits("Galaxia_004"),"unparsed SDK metadata denied")
let gxExperimentalHash=String(repeating:"a",count:64)
let gxExperimental=try FirmwarePackage(product:"ELEMENTAL PRO_001",image:img,sha:gxExperimentalHash,loaderHash:"unreviewed-loader").authorizingExperimental(expectedSHA:gxExperimentalHash)
check(gxExperimental.experimentalGalaxia && gxExperimental.trusted && gxExperimental.permits("Galaxia_002"),"explicit SHA-bound experimental stereo package allows owner-selected target")
check(gxExperimental.permits("FM-1_015") && gxExperimental.permits("ota-Unreviewed_123"),"experimental user authorization does not impose a product allowlist")
let universal=FirmwareInput(name:"test.fwsc",bytes:Data(raw),checksums:[gxExperimentalHash])
let anyPackage=try universal.verified(hash:{_ in gxExperimentalHash},experimentalGalaxia:true)
check(anyPackage.experimentalUserAuthorized && anyPackage.trusted && anyPackage.permits("UNKNOWN_123"),"non-stereo experimental package is accepted with exact checksum")
reject{_=try FirmwareInput(name:"test.fwsc",bytes:Data(raw),checksums:[]).verified(hash:{_ in gxExperimentalHash},experimentalGalaxia:true)}
reject{_=try universal.verified(expectedSHA:String(repeating:"c",count:64),hash:{_ in gxExperimentalHash},experimentalGalaxia:true)}
reject{_=try FirmwareInput(name:"bad.fwsc",bytes:Data(broken),checksums:[gxExperimentalHash]).verified(hash:{_ in gxExperimentalHash},experimentalGalaxia:true)}
reject{_=try anyPackage.stereoROMApplication(hash:{_ in gxExperimentalHash})}
let anyTransport=FakeTransport();anyTransport.id="UNKNOWN_123";anyTransport.nextLoader="ota-CustomLoader_1";anyTransport.nextProduct="OtherFirmware_9"
let anyUpdater=Updater(anyTransport,log:{_ in},progress:{_,_ in})
let anyDevice=try anyUpdater.detect(anyTransport.port)
reject{_=try anyUpdater.experimentalUpdate(pkg,anyDevice)}
check(anyTransport.arms==0,"unverified FWSC cannot arm experimental transport")
check(try anyUpdater.experimentalUpdate(anyPackage,anyDevice)=="OtherFirmware_9" && anyTransport.arms==2,"experimental normal-to-OTA accepts unknown source/loader and returns actual restart")
anyTransport.id="ota-Unreviewed_123";anyTransport.arms=0
let anyResume=try anyUpdater.detect(anyTransport.port)
check(try anyUpdater.experimentalUpdate(anyPackage,anyResume)=="OtherFirmware_9" && anyTransport.arms==1,"experimental already-OTA skips loader upload")
anyTransport.id="ChangedDevice_1";anyTransport.arms=0
reject{_=try anyUpdater.experimentalUpdate(anyPackage,anyResume)}
check(anyTransport.arms==0,"changed identity cannot arm")
print("PASS: explicit universal FWSC admission, corrupt/missing checksum rejection, simulated unknown normal and OTA transfer, actual restart identity.")
// Regression: interrupted experimental OTA resume must not depend on the USB
// location recorded when the original native backup was captured.
let gxResumeTransport=FakeTransport()
gxResumeTransport.id="ota-Galaxia_002"
gxResumeTransport.gxLocation=0x02300000
gxResumeTransport.nextProduct="ELEMENTAL PRO_001"
let gxResumeUpdater=Updater(gxResumeTransport,log:{_ in},progress:{_,_ in})
let gxResumeDevice=try gxResumeUpdater.detect(gxResumeTransport.port)
check(try gxResumeUpdater.resumeGalaxia(gxExperimental,gxResumeDevice,location:0x02300000)=="ELEMENTAL PRO_001" && gxResumeTransport.arms==1,"authorized experimental OTA resumes directly at current USB location")
gxResumeTransport.id="ota-Galaxia_002";gxResumeTransport.arms=0
reject{_=try gxResumeUpdater.resumeGalaxia(gxExperimental,gxResumeDevice,location:0x00100000)}
check(gxResumeTransport.arms==0,"stale USB location must never arm OTA flash")
gxResumeTransport.id="ota-FM-1_900";gxResumeTransport.arms=0
reject{_=try gxResumeUpdater.resumeGalaxia(gxExperimental,try gxResumeUpdater.detect(gxResumeTransport.port),location:0x02300000)}
check(gxResumeTransport.arms==0,"unrelated OTA identity must never arm Galaxia flash")

reject{_=try FirmwarePackage(product:"ELEMENTAL PRO_001",image:img,sha:gxExperimentalHash,loaderHash:"unreviewed-loader").authorizingExperimental(expectedSHA:String(repeating:"b",count:64))}

reject{_=try gxFake.approvingCustom(expectedSHA:gxFake.sha)}
// Synthetic package fixtures use injected hashes solely to exercise the
// stock shape and conversion policy without distributing vendor firmware.
func gxStockFixture(_ identity:String)throws->FirmwarePackage {
    let g=identity=="Galaxia_004"
    let rawSize=g ? 294900 : 376820
    let flash=[UInt8](repeating:0x55,count:g ? 0x42000 : 0x56000)
    let loader=[UInt8](repeating:0x39,count:19958)
    let off=1024, next=1024+flash.count+loader.count
    var table=entry(0,off,flash)+entry(100,off+flash.count,loader)
    for i in 0..<5 {table += entry(101+i,next+i,[UInt8(i)])}
    var head=[UInt8](repeating:0,count:64)
    put(&head,2,2,FirmwarePackage.crc(table));put(&head,4,4,rawSize-20);put(&head,8,2,7)
    head.replaceSubrange(16..<22,with:"AC791N".utf8)
    put(&head,0,2,FirmwarePackage.crc(Array(head.dropFirst(2))))
    var logical=FirmwarePackage.decode(head)+table
    logical += [UInt8](repeating:0,count:off-logical.count)
    logical += flash;logical += loader;logical += [0,1,2,3,4]
    logical += [UInt8](repeating:0,count:rawSize-20-logical.count)
    var wire=[UInt8]()
    for i in 0..<20 {wire += logical[i*47..<i*47+47];wire.append(125)}
    wire += logical.dropFirst(940)
    let pin=FirmwarePackage.galaxiaStockPins.first(where:{$0.value==identity})!.key
    return try FirmwarePackage.parse(wire,sha256:{ $0.count==rawSize ? pin : FirmwarePackage.galaxiaStockLoader })
}
let gxDigest=String(repeating:"a",count:64)
let gxManifest=StereoPedalManifest(schema:1,kind:"pocketfx-stereo-original",original_identity:"Galaxia_004",flash_size:1048576,sha256:gxDigest,files:["flash-1.bin","flash-2.bin"],reads_match:true,flash_id:"856014",chip_key:"980f",loader_git_blob:GalaxiaBackupEvidence.loaderBlob,usb_serial_sha256:gxDigest,usb_location:1)
try GalaxiaBackupEvidence.validateManifest(gxManifest)
let gxExternal=GalaxiaBackupEvidence(url:URL(fileURLWithPath:"/tmp/owned.bin"),identity:"Galaxia_004",sha256:gxDigest,byteCount:1048576)
var gxNative=gxExternal;gxNative.nativeManifest=gxManifest
let gxOriginal=try gxStockFixture("Galaxia_004"),gxOpposite=try gxStockFixture("ELEMENTAL PRO_004")
check(gxOriginal.galaxiaPinned && gxOpposite.galaxiaPinned,"both synthetic stock package shapes")
check(gxOpposite.permits("Galaxia_004"),"opposite-stock package passes identity precheck; native backup and explicit crossflash consent are enforced by update admission")
check(gxNative.permits(gxOriginal,device:"SDK-Galaxia_900"),"same-model original restore via SDK")
check(gxNative.needsCrossflashConsent(gxOpposite,device:"SDK-Galaxia_900"),"opposite target requires consent")
check(!gxNative.permits(gxOpposite,device:"SDK-Galaxia_900") && gxNative.permits(gxOpposite,device:"SDK-Galaxia_900",crossflash:true),"native backup plus explicit crossflash consent")
check(!gxExternal.permits(gxOpposite,device:"SDK-Galaxia_900",crossflash:true),"external backup alone cannot crossflash")
let gxArgs=["--gx-dump","--output","/tmp/gx","--identity","Galaxia_004","--location","1","--serial-sha256",gxDigest]
try BackupRunner.validateAdministratorArguments(gxArgs)
_ = try StereoBackupArguments(gxArgs)
var gxBadArgs=gxArgs;gxBadArgs[4]="FM-1_015"
reject{try BackupRunner.validateAdministratorArguments(gxBadArgs)}
gxBadArgs=gxArgs;gxBadArgs[6]="0"
reject{_=try StereoBackupArguments(gxBadArgs)}
gxBadArgs=gxArgs;gxBadArgs[8]="short"
reject{_=try StereoBackupArguments(gxBadArgs)}
print("PASS: stereo native backup manifest, admin argument gates and synthetic two-hop crossflash policy.")
if let paths=ProcessInfo.processInfo.environment["POCKET_GALAXIA_FIXTURES"] {
    func gxHash(_ bytes:[UInt8])->String {
        let path=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! Data(bytes).write(to:path);defer{try? FileManager.default.removeItem(at:path)}
        let proc=Process(),pipe=Pipe()
        proc.executableURL=URL(fileURLWithPath:"/usr/bin/shasum");proc.arguments=["-a","256",path.path]
        proc.standardOutput=pipe;try! proc.run()
        let out=pipe.fileHandleForReading.readDataToEndOfFile();proc.waitUntilExit()
        precondition(proc.terminationStatus==0)
        return String(data:out,encoding:.utf8)!.split(separator:" ").first.map(String.init)!
    }
    for path in paths.split(separator:":") {
        let raw=Array(try Data(contentsOf:URL(fileURLWithPath:String(path))))
        let p=try FirmwarePackage.parse(raw,sha256:gxHash)
        check(p.galaxiaPinned && p.trusted && p.isGalaxia && p.product=="SDK-Galaxia_900","actual SDK release package")
        check(p.permits("Galaxia_004") && p.permits("ELEMENTAL PRO_004") && p.permits(p.product),"both stereo pedals and SDK reflash")
        check(!p.permits("FM-1_015") && !p.permits("ota-SDK-Galaxia_900") && !p.permits("Pocket AMP_105"),"foreign family and blind resume rejected")
        let b=GalaxiaBackupEvidence(url:URL(fileURLWithPath:"/tmp/owned.bin"),identity:"Galaxia_004",sha256:"test",byteCount:1048576)
        check(b.permits(p,device:"Galaxia_004") && !b.permits(p,device:"ELEMENTAL PRO_004"),"backup model requires same stock model")
        var corrupt=raw;corrupt[corrupt.count-1]^=1
        reject{_=try FirmwarePackage.parse(corrupt,sha256:gxHash)}
        let t=FakeTransport();t.id="ELEMENTAL PRO_004";t.nextLoader="ota-SDK-Galaxia_900";t.nextProduct=p.product
        let up=Updater(t,log:{_ in},progress:{_,_ in})
        let d=try up.detect(t.port)
        reject{_=try up.update(p,d)};check(t.arms==0,"missing USB binding cannot arm")
        t.gxLocation=9
        reject{_=try up.update(p,d,requiredGalaxiaLocation:10)};check(t.arms==0,"preverified USB location cannot change")
        check(gxNative.permits(p,device:"ELEMENTAL PRO_004",crossflash:true) && !gxNative.permits(p,device:"ELEMENTAL PRO_004"),"crossed stock can return to SDK only with original evidence and consent")
        check(try up.update(p,d)==p.product && t.arms==2,"two-phase SDK transfer with physical USB location")
        let ticket=StereoResumeTicket(sourceIdentity:"Galaxia_004",product:p.product,packageSHA:p.sha,backupSHA:gxNative.sha256,location:9)
        check(ticket.permits(p,backup:gxNative,identity:"ota-SDK-Galaxia_900",location:9),"bound explicit SDK resume")
        check(!ticket.permits(p,backup:gxNative,identity:"ota-SDK-Galaxia_900",location:10),"resume different location denied")
        check(!ticket.permits(p,backup:gxExternal,identity:"ota-SDK-Galaxia_900",location:9),"resume unbound backup denied")
        check(!ticket.permits(gxOriginal,backup:gxNative,identity:"ota-SDK-Galaxia_900",location:9),"resume different package denied")
        t.id="ota-SDK-Galaxia_900";t.arms=0;t.gxLocation=9
        let loader=try up.detect(t.port)
        reject{_=try up.resumeGalaxia(p,loader,location:10)}
        check(t.arms==0,"wrong resume location does not arm")
        check(try up.resumeGalaxia(p,loader,location:9)==p.product && t.arms==1,"explicit resume sends only second-stage arm")
        t.id="Galaxia_004";t.arms=0;t.gxLocation=9;t.gxNextLocation=10
        reject{_=try up.update(p,up.detect(t.port))};check(t.arms==1,"different USB location prevents second arm")
    }
    if let candidates=ProcessInfo.processInfo.environment["POCKET_EXPERIMENTAL_FIXTURES"] {
        let expected=["SDK-Galaxia_901","SDK-Galaxia_920"]
        for (index,path) in candidates.split(separator:":").enumerated() {
            let raw=Array(try Data(contentsOf:URL(fileURLWithPath:String(path))))
            let digest=gxHash(raw)
            let input=FirmwareInput(name:String(path),bytes:Data(raw),checksums:[digest])
            let p=try input.verified(hash:gxHash,experimentalGalaxia:true)
            check(p.product==expected[index] && p.permits("Galaxia_002") && p.permits("ota-Galaxia_002") && p.permits("Other_1"),"distribution FWSC experimental admission")
            let area=try p.stereoROMApplication(hash:gxHash)
            check(area.count==0x78000,"distribution FWSC maps to exact WL82 ROM app interval")
            let before=Data(repeating:0x42,count:GalaxiaBackupEvidence.size)
            let target=try StereoFWSCInstallArguments.target(before:before,stock:before,application:area)
            check(target.prefix(0x4000)==before.prefix(0x4000) && target.suffix(from:0x7c000)==before.suffix(from:0x7c000) && target.subdata(in:0x4000..<0x7c000)==area,"ROM install preserves all bytes outside app interval")
        }
        check(candidates.split(separator:":").count==2,"both distribution candidates tested")
        print("PASS: exact public Galaxia Pro Lab 901 and OCCEAN EBB 920 FWSCs admitted and mapped to ROM without hardware.")
    }
    print("PASS: authentic upstream GalaxiaSDK FWSCs, model gates and simulated location-bound OTA.")
}
