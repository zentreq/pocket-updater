// SPDX-License-Identifier: GPL-3.0-only
// Unprivileged official FWSC restore only; never linked to the privileged ROM helper.
import Foundation
import FM1Kit
import Darwin

struct RestoreError:LocalizedError {
    let message:String
    init(_ message:String){self.message=message}
    var errorDescription:String?{message}
}
func emit(_ event:String,_ fields:[String:Any]=[:]) {
    var f=fields;f["event"]=event
    if let d=try? JSONSerialization.data(withJSONObject:f,options:[.sortedKeys]),
       let s=String(data:d,encoding:.utf8){print(s);fflush(stdout)}
}
func read(_ url:URL,_ maximum:Int)throws->Data {
    let v=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
    guard v.isRegularFile==true,v.isSymbolicLink != true,let n=v.fileSize,n>0,n<=maximum else {throw RestoreError("Invalid input file.")}
    let h=try FileHandle(forReadingFrom:url);defer{try? h.close()}
    let d=try h.read(upToCount:maximum+1) ?? Data()
    guard d.count==n else{throw RestoreError("File changed during verification.")}
    return d
}
func official(_ data:Data,expected:String)throws->FwscPackage {
    let p=try FwscPackage(data:data)
    guard p.sha256==expected,let release=OfficialFirmware.matching(p),
          OfficialFirmware.official.contains(release),p.identity==release.identity,
          p.isFirmware,p.loaderSHA256==OfficialFirmware.stockLoaderSHA256 else {
        throw RestoreError("Only exact official FM-1 V15/V16 packages and their stock loader are accepted.")
    }
    if release==OfficialFirmware.v15 && !p.hasFactoryVoices {throw RestoreError("Official V15 voice data failed validation.")}
    return p
}
func verifyBackup(_ folder:URL,source:String,sha:String)throws {
    let v=try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
    guard v.isDirectory==true,v.isSymbolicLink != true else{throw RestoreError("Invalid backup folder.")}
    let meta=try read(folder.appendingPathComponent("fm1.json"),65536)
    guard let j=try JSONSerialization.jsonObject(with:meta) as? [String:Any],
          j["model"] as? String=="FM-1",j["original_identity"] as? String==source,
          j["flash_size"] as? Int==1048576,j["reads_match"] as? Bool==true,j["chip_crc32_match"] as? Bool==true,
          j["chip key"] as? String=="0x980F",j["flash"] as? String=="0x856014",
          let uid=j["unit id"] as? String,uid.range(of:"^[0-9a-f]{16}$",options:.regularExpression) != nil,
          j["fm1kit_commit"] as? String=="408ac4c0e7b7cec0ffb0b008431108bb24074261",
          j["sha256"] as? String==sha else {throw RestoreError("A matching verified same-unit Pocket Updater backup with the P25Q80 chip is required.")}
    let d=try read(folder.appendingPathComponent("fm1.bin"),1048576)
    guard d.count==1048576,let first=d.first,d.contains(where:{$0 != first}),FwscPackage.sha256Hex(d)==sha else{
        throw RestoreError("Backup integrity check failed.")
    }
}
// Restrict discovery to a single paired port throughout the operation. Never
// silently select a second device. The owner must keep the same unit connected.
final class ExclusiveTransport:MIDITransport,@unchecked Sendable {
    let base:any MIDITransport
    private let lock=NSLock()
    private var blocked=false
    let allowed:Set<String>
    let source:String
    let loader:String
    init(_ base:any MIDITransport,source:String,target:String,loader:String){
        self.base=base;self.source=source;self.loader=loader;allowed=[source,target,loader]
    }
    private func mark(_ count:Int)->Bool {
        lock.lock();defer{lock.unlock()}
        if count>1 {blocked=true}
        return !blocked && count==1
    }
    func ports()async->[MIDIPortDescriptor]{
        let p=await base.ports()
        return mark(p.count) ? p : []
    }
    func open(_ port:MIDIPortDescriptor)async throws->any MIDIConnection {
        let p=await ports()
        guard p==[port] else{throw RestoreError("MIDI device set changed or is ambiguous.")}
        return RestoreConnection(try await base.open(port),allowed:allowed,source:source,loader:loader)
    }
    func changes()->AsyncStream<Void>{base.changes()}
}
final class RestoreConnection:MIDIConnection,@unchecked Sendable {
    let base:any MIDIConnection
    let allowed:Set<String>,source:String,loader:String
    private let lock=NSLock()
    private var identity:String?
    init(_ base:any MIDIConnection,allowed:Set<String>,source:String,loader:String){self.base=base;self.allowed=allowed;self.source=source;self.loader=loader}
    var port:MIDIPortDescriptor{base.port}
    var isLost:Bool{base.isLost}
    func drain(){base.drain()}
    func close(){base.close()}
    private func set(_ id:String){lock.lock();identity=id;lock.unlock()}
    private func current()->String?{lock.lock();defer{lock.unlock()};return identity}
    func send(_ sysex:[UInt8])throws{
        if sysex==FM1Message.upgradeCommand {
            guard let id=current(),id==source || id==loader else{throw RestoreError("Unexpected restore-stage identity.")}
        }
        try base.send(sysex)
    }
    func receive(timeout:Duration)async->[UInt8]? {
        guard let message=await base.receive(timeout:timeout) else{return nil}
        if let id=FM1Identity(handshakeReply:message) {
            set(id.text)
            if !allowed.contains(id.text){return nil}
        }
        return message
    }
}
final class Progress:@unchecked Sendable {
    let lock=NSLock()
    private var progress=InstallProgress()
    let voices:Bool
    init(voices:Bool){self.voices=voices}
    func record(_ event:UpdateEvent){
        lock.lock();defer{lock.unlock()}
        progress.record(event)
        emit("progress",["fraction":progress.fraction*(voices ? 0.85 : 1),"message":progress.stage.title])
    }
}
func restore(_ p:FwscPackage,transport:any MIDITransport,source:String,loader:String,timing:UpdaterTiming = .standard,chip:UInt32=0x856014)async throws {
    let exclusive=ExclusiveTransport(transport,source:source,target:p.product,loader:loader)
    let ports=await exclusive.ports()
    guard ports.count==1,let port=ports.first else{throw RestoreError("Connect only one FM-1 MIDI port.")}
    let updater=FM1Updater(transport:exclusive,timing:timing,alsoProbing:[port.name])
    guard let s=try await updater.summary(),s.identity.text==source,!s.identity.isLoader,
          s.flashChipID==nil || s.flashChipID==chip else{throw RestoreError("Connected FM-1 identity or reported chip changed.")}
    let check=try await updater.check(p)
    guard check.device.text==source,check.kind == .switchingFirmware else{throw RestoreError("Not a supported normal-mode stock firmware switch.")}
    let progress=Progress(voices:p.identity == .officialV15)
    let result=try await updater.install(p,options:InstallOptions(confirmsSwitchingFirmware:true)){progress.record($0)}
    guard result==p.identity else{throw RestoreError("Unexpected restart identity.")}
    emit("firmware_installed",["identity":result.text])
    if p.identity == .officialV15 {
        emit("progress",["fraction":0.85,"message":"Restoring V15 factory voice banks…"])
        do {
            try await updater.restoreFactoryVoices(from:p){f in
                emit("progress",["fraction":0.85+0.15*f,"message":"Restoring V15 factory voice banks…"])
            }
        } catch {throw RestoreError("V15 firmware restarted, but factory voice restore failed: "+error.localizedDescription+". Do not assume the voice banks are complete.")}
    }
    emit("complete",["identity":result.text,"factory_voices_restored":p.identity == .officialV15])
}
@MainActor func run()async throws {
    guard geteuid() != 0 else{throw RestoreError("Stock MIDI restore must never run with administrator privileges.")}
    let args=Array(CommandLine.arguments.dropFirst())
    if args.count==2,args[0]=="--self-test" {
        let data=try read(URL(fileURLWithPath:args[1]),2097152)
        let p=try official(data,expected:OfficialFirmware.v15.sha256)
        var corrupted=data;corrupted[corrupted.count-20]^=1
        var rejected=false
        do{_=try official(corrupted,expected:p.sha256)}catch{rejected=true}
        guard rejected else{throw RestoreError("Corrupt package accepted.")}
        var o=SimulatedFM1.Options()
        o.installedIdentity=FM1Identity(text:"FM-1_97010201")!
        o.flashChipID=0x856014;o.writesBackwards=true;o.requestInterval = .zero;o.rebootDuration = .milliseconds(25)
        o.stagingRequestCount=8
        let sim=SimulatedFM1(options:o);sim.prepare(for:p)
        var t=UpdaterTiming()
        t.loaderBoot = .milliseconds(60);t.firmwareBoot = .milliseconds(60)
        t.scanInterval = .milliseconds(20);t.finishSettle = .milliseconds(30)
        t.handshakeWait = .milliseconds(200);t.fullIdentityWait = .milliseconds(20)
        t.responseDelay = .zero;t.writeIdleLimit = .seconds(10)
        try await restore(p,transport:sim,source:o.installedIdentity.text,loader:FM1Identity(model:"ota-FM-1",version:9).text,timing:t)
        guard sim.currentIdentity==p.identity, FwscPackage.sha256Hex(Data(sim.currentVoices))=="ecad0b8620f9d784d46c8da1e3c5de02c40214649ed8dec218026431046aad25" else {
            throw RestoreError("Actual V15 simulator identity or factory voices differ.")
        }
        emit("ready",["tests":"actual stock V15 parsed, simulated firmware restore and exact voice banks, corrupt FWSC rejected"]);return
    }
    guard args.count==10,args[0]=="--restore-stock",args[2]=="--sha256",args[4]=="--identity",
          args[6]=="--backup-folder",args[8]=="--backup-sha256",
          args[5].range(of:"^FM-1_9([0-9]{2}|[0-9]{7})$",options:.regularExpression) != nil else{
        throw RestoreError("Only explicit official stock restore from a normal custom FM-1 is supported.")
    }
    let p=try official(read(URL(fileURLWithPath:args[1]),2097152),expected:args[3])
    try verifyBackup(URL(fileURLWithPath:args[7]),source:args[5],sha:args[9])
    let transport=try CoreMIDITransport(clientName:"Pocket Updater Stock Restore")
    try await restore(p,transport:transport,source:args[5],loader:"ota-FM-1_015")
}
do{try await run();emit("helper_exit",["status":0])}
catch{emit("error",["message":error.localizedDescription]);emit("helper_exit",["status":1]);exit(1)}
