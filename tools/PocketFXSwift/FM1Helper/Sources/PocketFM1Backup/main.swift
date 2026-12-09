// SPDX-License-Identifier: GPL-3.0-only
// Actual backup engine: pinned FM1Kit / FM1Rescue (MIT). No FlashPlan or write API.
import Foundation
import CryptoKit
import Darwin
import FM1Kit
import FM1Rescue

struct BackupFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message=message }
    var errorDescription: String? { message }
}
func emit(_ event:String,_ fields:[String:Any]=[:]) {
    var f=fields; f["event"]=event
    if let d=try? JSONSerialization.data(withJSONObject:f,options:[.sortedKeys]),
       let s=String(data:d,encoding:.utf8) { print(s);fflush(stdout) }
}
func sha(_ data:Data)->String {SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
func normal(_ id:String)->Bool {
    id=="FM-1_015" || id=="FM-1_016" || id.range(of:"^FM-1_9([0-9]{2}|[0-9]{7})$",options:.regularExpression) != nil
}
func be(_ a:[UInt8],_ at:Int,_ n:Int)->Int {(0..<n).reduce(0){($0<<8)|Int(a[at+$1])}}
func crc16(_ data:[UInt8],_ start:UInt16=0)->UInt16 {
    var c=start
    for b in data { c ^= UInt16(b)<<8;for _ in 0..<8 {c=c & 0x8000 == 0 ? c<<1 : (c<<1)^0x1021} }
    return c
}
func scramble(_ data:[UInt8])->[UInt8] {
    let phrase:[UInt8]=[0xc3,0xcf,0xc0,0xe8,0xce,0xd2,0xb0,0xae,0xc4,0xe3,0xa3,0xac,0xd3,0xf1,0xc1,0xd6]
    var c=crc16([0xff,0xff],0xffff)
    return data.enumerated().map { i,b in c=crc16([phrase[i%16]],c);return b^UInt8(truncatingIfNeeded:c) }
}
struct Loaders {
    let images:[Int:[UInt8]]
    static func verify(_ directory:URL)throws->Loaders {
        var images=[Int:[UInt8]]()
        for (name,address,size,digest) in [
            ("mflr-loader-a.bin",0x01c20000,6016,"ae0cdf4965cc2438a362e933ccf11d41159322d67f2dc630a61ab84cc58e04d7"),
            ("mflr-loader-b.bin",0x01c28000,6020,"6f9d97fcd3b16a74dd2b056ebca5e516c56a1c789a4b46b5afdd824d42fd684f")
        ] {
            let url=directory.appendingPathComponent(name)
            let v=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard v.isRegularFile==true,v.isSymbolicLink != true,v.fileSize==size else {throw BackupFailure("Invalid FM-1 RAM loader resource.")}
            let data=try Data(contentsOf:url)
            guard data.count==size,sha(data)==digest else {throw BackupFailure("FM-1 RAM loader SHA-256 mismatch.")}
            images[address]=Array(data)
        }
        return Loaders(images:images)
    }
}

// Read-only capability wrapper around the library's real and simulated connections.
// The only outbound data accepted is the exact reviewed scrambled RAM loader.
// Refuse all flash writes, erases, key writes, arbitrary jumps, and other opcodes.
final class BackupOnlyConnection: DownloadModeConnection {
    let base:any DownloadModeConnection
    let loaders:Loaders
    private var slot:Int?
    private var loaded=0
    private var jumped=false
    private var restorePlan:FlashPlan?
    private var erased=Set<Int>()
    private let deadline=ProcessInfo.processInfo.systemUptime+600
    init(_ base:any DownloadModeConnection,loaders:Loaders){self.base=base;self.loaders=loaders}
    func close(){base.close()}
    func armRestore(_ plan:FlashPlan)throws {
        guard jumped,restorePlan==nil,plan.purpose == .restore,plan.target.count==0x100000,
              plan.original.bytes.count==0x100000,let id=plan.original.uniqueID,
              id.range(of:"^[0-9a-f]{16}$",options:.regularExpression) != nil else {
            throw BackupFailure("Restore plan not authorized.")
        }
        restorePlan=plan;erased.removeAll()
    }
    func disarmRestore(){restorePlan=nil;erased.removeAll()}
    private func planned(_ address:Int,_ length:Int,_ plan:FlashPlan)->Bool {
        guard address>=0,length>0,address<=0x100000,length<=0x100000-address else{return false}
        let sectors=Set(plan.sectors)
        return stride(from:address/4096*4096,to:address+length,by:4096).allSatisfy{sectors.contains($0)}
    }
    func execute(_ c:[UInt8],_ phase:DataPhase)throws(DownloadModeError)->[UInt8] {
        guard restorePlan != nil || ProcessInfo.processInfo.systemUptime<=deadline else {throw .transferFailed("backup deadline reached")}
        if c==[0x12,0,0,0,36,0],phase == .receive(36) {return try base.execute(c,phase)}
        guard c.count==16 else {throw .commandFailed("blocked invalid command")}
        let op=be(c,0,2), address=be(c,2,4)
        switch op {
        case 0xfb06:
            guard !jumped,case .send(let block)=phase,be(c,6,2)==block.count,
                  c[8]==0,Int(c[9])|(Int(c[10])<<8)==Int(crc16(block)),
                  c[11...].allSatisfy({$0==0xff}) else {throw .commandFailed("blocked RAM write")}
            let start=slot ?? address
            guard let image=loaders.images[start],address==start+loaded,loaded<image.count,
                  block.count==min(512,image.count-loaded),
                  block==scramble(Array(image[loaded..<loaded+block.count])) else {throw .commandFailed("unapproved RAM loader bytes")}
            let reply=try base.execute(c,phase)
            slot=start;loaded+=block.count
            return reply
        case 0xfb08:
            guard !jumped,phase == .receive(16),let start=slot,let image=loaders.images[start],
                  loaded==image.count,address==start,be(c,6,2)==1,c[8...].allSatisfy({$0==0xff}) else {throw .commandFailed("blocked arbitrary RAM jump")}
            let reply=try base.execute(c,phase);jumped=true;return reply
        case 0xfc40,0xfc0a,0xfc42:
            guard phase == .receive(16),c[2...].allSatisfy({$0==0xff}) else {throw .commandFailed("blocked query")}
            let result=try base.execute(c,phase)
            // Require a freshly loaded, hash-verified reader, not an already running binary.
            if op==0xfc40,!jumped,result.count==16,Array(result[2..<6])==Array("MFLR".utf8) {throw .otherLoaderRunning}
            return result
        case 0xfc09:
            guard jumped,phase == .receive(16),address==0xac6900,c[6...].allSatisfy({$0==0xff}) else {throw .commandFailed("blocked key request")}
        case 0xfd05:
            let n=be(c,6,2)
            guard jumped,n>0,n<=16384,address>=0,address<=0x100000,n<=0x100000-address,
                  phase == .receive(n),c[8...].allSatisfy({$0==0xff}) else {throw .commandFailed("blocked flash read range")}
        case 0xfc41:
            let n=be(c,6,4)
            guard jumped,n>0,address>=0,address<=0x100000,n<=0x100000-address,
                  phase == .receive(16),c[10...].allSatisfy({$0==0xff}) else {throw .commandFailed("blocked CRC range")}
        case 0xfb00,0xfb01:
            let n=op==0xfb00 ? 65536 : 4096
            guard let plan=restorePlan,jumped,address%n==0,planned(address,n,plan),
                  phase == .receive(16),c[6...].allSatisfy({$0==0xff}) else {throw .commandFailed("erase outside confirmed restore plan")}
            let result=try base.execute(c,phase)
            if result.count==16 && be(result,0,2)==op {erased.formUnion(stride(from:address,to:address+n,by:4096))}
            return result
        case 0xfb04:
            guard let plan=restorePlan,jumped,case .send(let block)=phase,
                  block.count>0,block.count<=4096,be(c,6,2)==block.count,
                  c[8]==0,(Int(c[9])|(Int(c[10])<<8))==Int(crc16(block)),
                  c[11...].allSatisfy({$0==0xff}),planned(address,block.count,plan),
                  address/4096==(address+block.count-1)/4096,erased.contains(address/4096*4096),
                  block==Array(plan.target[address..<address+block.count]) else {throw .commandFailed("program outside exact confirmed restore bytes")}
        case 0xfc14:
            guard restorePlan != nil,jumped,phase == .receive(16),c[2...].allSatisfy({$0==0xff}) else{throw .commandFailed("blocked write-buffer query")}
        case 0xfc43,0xfc44,0xfc45:
            // Optional display writes are deliberately suppressed; GUI reports progress.
            throw .commandFailed("display command disabled")
        default: throw .commandFailed("command filter refused opcode "+String(format:"%04x",op))
        }
        return try base.execute(c,phase)
    }
}

// The privileged process only creates fixed names in the chosen new private
// user-owned directory. Pin the directory descriptor; never follow output links.
final class Destination {
    let fd:Int32
    let owner:uid_t
    let group:gid_t
    init(_ path:String)throws {
        guard path.hasPrefix("/"),!path.utf8.contains(0) else {throw BackupFailure("Choose an absolute backup folder.")}
        let f=Darwin.open(path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
        guard f>=0 else {throw BackupFailure("Cannot open the new backup folder.")}
        var s=stat()
        guard fstat(f,&s)==0,s.st_mode & S_IFMT == S_IFDIR,s.st_uid != 0,s.st_mode & 0o077 == 0 else {
            Darwin.close(f);throw BackupFailure("Backup destination must be a private user-owned directory.")
        }
        do {
            guard try FileManager.default.contentsOfDirectory(atPath:path).isEmpty else {throw BackupFailure("Choose an empty backup folder.")}
        } catch {Darwin.close(f);throw error}
        fd=f;owner=s.st_uid;group=s.st_gid
    }
    deinit{Darwin.close(fd)}
    func write(_ name:String,_ data:Data)throws {
        guard ["fm1.bin","fm1.json",".fm1-probe"].contains(name) else {throw BackupFailure("Invalid backup filename.")}
        let f=openat(fd,name,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0o600)
        guard f>=0 else {throw BackupFailure("Backup output already exists or could not be created: "+name)}
        let h=FileHandle(fileDescriptor:f,closeOnDealloc:true)
        defer {try? h.close()}
        guard fchmod(f,0o600)==0, (geteuid() != 0 || fchown(f,owner,group)==0) else {throw BackupFailure("Cannot set backup file ownership.")}
        try h.write(contentsOf:data);try h.synchronize()
    }
    func probe()throws {
        try write(".fm1-probe",Data())
        guard unlinkat(fd,".fm1-probe",0)==0 else {throw BackupFailure("Could not remove destination probe.")}
    }
}
func readBackup(_ conn:BackupOnlyConnection,progress:(Double)->Void)throws->FlashBackup {
    defer {conn.close()}
    let session=try FlashSession(connection:conn)
    guard session.chipKey==0x980f,[UInt32(0x856014),UInt32(0xb36014)].contains(session.flashID) else {
        throw BackupFailure("Unexpected FM-1 chip key or flash JEDEC ID; no backup accepted.")
    }
    let b=try session.backUp(progress:progress)
    guard b.bytes.count==0x100000,let first=b.bytes.first,b.bytes.contains(where:{$0 != first}) else {throw BackupFailure("Uniform or incomplete flash.")}
    return b
}
func save(_ b:FlashBackup,_ dest:Destination,identity:String,announce:Bool=true)throws {
    let bytes=Data(b.bytes),hash=sha(bytes)
    guard hash==b.sha256 else {throw BackupFailure("Independent SHA-256 differs.")}
    // Compatible with FM1Kit's FlashBackup(contentsOf:) and M-Flasher fields.
    let json:[String:Any]=["model":"FM-1","firmware":identity,"original_identity":identity,
        "bootloader":b.bootloaderDescription,"chip key":String(format:"0x%04X",b.chipKey),
        "flash":String(format:"0x%06X",b.flashID),"unit id":b.uniqueID ?? "–",
        "loader":b.loaderVersion,"sha256":hash,"saved":ISO8601DateFormatter().string(from:Date()),
        "tool":"Pocket Updater / FM1Kit","flash_size":bytes.count,"reads_match":true,"chip_crc32_match":true,
        "fm1kit_commit":"408ac4c0e7b7cec0ffb0b008431108bb24074261"]
    try dest.write("fm1.bin",bytes)
    try dest.write("fm1.json",JSONSerialization.data(withJSONObject:json,options:[.prettyPrinted,.sortedKeys]))
    if announce {emit("complete",["sha256":hash,"flash_size":bytes.count,"unit_id":b.uniqueID ?? "unknown"])}
}

// Read only fixed, user-owned regular files through a pinned directory FD.
// No path supplied by a manifest is followed; no privileged data is returned.
func readOwned(_ fd:Int32,_ name:String,_ owner:uid_t,_ limit:Int)throws->Data {
    let f=openat(fd,name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK)
    guard f>=0 else{throw BackupFailure("Cannot open "+name)}
    let h=FileHandle(fileDescriptor:f,closeOnDealloc:true);defer{try? h.close()}
    var s=stat()
    guard fstat(f,&s)==0,s.st_mode & S_IFMT == S_IFREG,s.st_uid==owner,s.st_size>0,s.st_size<=limit else {
        throw BackupFailure("Unsafe or oversized backup file: "+name)
    }
    let data=try h.read(upToCount:limit+1) ?? Data()
    guard data.count==Int(s.st_size) else{throw BackupFailure("Backup changed while reading.")}
    return data
}
func readTarget(_ path:String,owner:uid_t,expected:String)throws->FlashBackup {
    guard path.hasPrefix("/") else{throw BackupFailure("Invalid target directory.")}
    let fd=Darwin.open(path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW)
    guard fd>=0 else{throw BackupFailure("Cannot open selected backup directory.")}
    defer{Darwin.close(fd)}
    var s=stat()
    guard fstat(fd,&s)==0,s.st_uid==owner,owner != 0 else{throw BackupFailure("Backup source and destination must belong to the same non-root user.")}
    let data=try readOwned(fd,"fm1.bin",owner,1048576)
    let meta=try readOwned(fd,"fm1.json",owner,65536)
    guard data.count==1048576,sha(data)==expected,let j=try JSONSerialization.jsonObject(with:meta) as? [String:Any],
          j["model"] as? String=="FM-1",j["sha256"] as? String==expected,j["flash_size"] as? Int==1048576,
          j["reads_match"] as? Bool==true,j["chip_crc32_match"] as? Bool==true,
          j["chip key"] as? String=="0x980F",let id=j["unit id"] as? String,
          id.range(of:"^[0-9a-f]{16}$",options:.regularExpression) != nil,id != "0000000000000000",id != "ffffffffffffffff",
          let flash=j["flash"] as? String,["0x856014","0xB36014"].contains(flash),
          let flashID=UInt32(flash.dropFirst(2),radix:16),let identity=j["original_identity"] as? String,normal(identity),
          j["fm1kit_commit"] as? String=="408ac4c0e7b7cec0ffb0b008431108bb24074261" else{
        throw BackupFailure("Backup metadata or checksum is invalid.")
    }
    let target=FlashBackup(bytes:Array(data),uniqueID:id,chipKey:0x980f,flashID:flashID,
        loaderVersion:j["loader"] as? String ?? "",date:Date())
    guard target.model == .fm1,target.bootloaderDescription != "unreadable",
          target.firmware.identities.contains(identity),target.firmware.files != .missing,
          target.firmware.files != .incomplete else{throw BackupFailure("Backup does not contain a recognizable FM-1 bootloader and firmware.")}
    // A snapshot from a running device can have modified app data and stale
    // file CRCs. Explicit known-working-snapshot confirmation is required in UI.
    if target.firmware.files == .damaged {
        emit("diagnostic",["details":["stage":"target application CRC warning","message":"Stored app file CRC differs; restoring explicitly confirmed known-working snapshot, not pristine FWSC."]])
    }
    return target
}
func requireSameUnit(_ target:FlashBackup,_ current:FlashBackup)throws {
    guard let id=target.uniqueID,let actual=current.uniqueID,
          id.range(of:"^[0-9a-f]{16}$",options:.regularExpression) != nil,
          id != "0000000000000000",id != "ffffffffffffffff",id==actual,
          target.chipKey==current.chipKey,target.chipKey==0x980f,
          target.flashID==current.flashID,[UInt32(0x856014),UInt32(0xb36014)].contains(current.flashID),
          target.bytes.count==0x100000,current.bytes.count==0x100000,
          target.model != .otherModel,current.model != .otherModel else {
        throw BackupFailure("Physical unit ID, chip key, flash chip or model does not match. Nothing written.")
    }
}
func makePlan(_ target:FlashBackup,_ current:FlashBackup)throws->FlashPlan {
    try requireSameUnit(target,current)
    let plan=try FlashPlan.restoring(target,onto:current)
    guard plan.target==target.bytes else{throw BackupFailure("Full same-unit plan changed the target bytes. Nothing written.")}
    return plan
}
func executePlan(_ plan:FlashPlan,_ session:FlashSession,_ conn:BackupOnlyConnection)throws {
    guard session.uniqueID==plan.original.uniqueID,session.chipKey==plan.original.chipKey,
          session.flashID==plan.original.flashID else{throw BackupFailure("Live unit changed before write.")}
    try conn.armRestore(plan)
    defer{conn.disarmRestore()}
    try session.write(plan){f in emit("progress",["fraction":0.35+0.45*min(1,max(0,f)),"message":"Restoring changed flash sectors — do not disconnect or power off"])}
    conn.disarmRestore()
    let verified=try session.backUp{f in emit("progress",["fraction":0.80+0.20*f,"message":"Verifying entire restored flash twice and chip CRC-32…"])}
    guard verified.bytes==plan.target,verified.uniqueID==plan.original.uniqueID,
          verified.flashID==plan.original.flashID,verified.chipKey==plan.original.chipKey else{
        throw BackupFailure("Full post-write readback differs. Keep power connected; restoration not verified.")
    }
}
func rawRestore(_ args:[String],loaders:Loaders)throws {
    guard args.count==9,args[1]=="--output",args[3]=="--identity",args[5]=="--source",args[7]=="--sha256",
          normal(args[4]),args[8].range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
          geteuid()==0 else {throw BackupFailure("Explicit administrator same-unit restore arguments required.")}
    let dest=try Destination(args[2]);try dest.probe()
    let target=try readTarget(args[6],owner:dest.owner,expected:args[8])
    let usb=try USBDownloadModeConnection.open(waitingUpTo:.seconds(30))
    defer{usb.close()}
    let conn=BackupOnlyConnection(usb,loaders:loaders)
    let session=try FlashSession(connection:conn)
    guard session.uniqueID==target.uniqueID,session.uniqueID != nil,session.chipKey==target.chipKey,session.flashID==target.flashID else {
        throw BackupFailure("Physical unit ID, chip key or flash chip mismatch. No flash write or erase issued.")
    }
    let current=try session.backUp{f in emit("progress",["fraction":0.30*f,"message":"Matched physical unit; reading current flash twice…"])}
    guard current.model == .fm1 else{throw BackupFailure("Current flash does not identify a normal FM-1. Emergency recovery is not this operation.")}
    let plan=try makePlan(target,current)
    // Save and independently read back the pre-write rollback copy BEFORE
    // permitting any erase/program opcode.
    try save(current,dest,identity:args[4],announce:false)
    let saved=try readOwned(dest.fd,"fm1.bin",dest.owner,1048576)
    let meta=try readOwned(dest.fd,"fm1.json",dest.owner,65536)
    guard saved==Data(current.bytes),let j=try JSONSerialization.jsonObject(with:meta) as? [String:Any],
          j["sha256"] as? String==current.sha256,j["unit id"] as? String==current.uniqueID else {
        throw BackupFailure("Pre-write backup could not be verified. Nothing written.")
    }
    emit("rollback_saved",["sha256":current.sha256,"sectors":plan.sectors.count,
         "boot_changes":plan.sectors.contains(where:{$0<0x4000}),"factory_changes":plan.sectors.contains(0xff000)])
    do {try executePlan(plan,session,conn)}
    catch {throw BackupFailure("Restore did not verify; keep the FM-1 powered. Pre-write backup is saved. "+error.localizedDescription)}
    emit("complete",["sha256":target.sha256,"flash_size":1048576,"sectors":plan.sectors.count,"full_readback":true])
    emit("helper_exit",["status":0])
}
func rawRestoreTests(_ loaders:Loaders)throws {
    let sim=SimulatedDownloadMode()
    let conn=BackupOnlyConnection(sim,loaders:loaders);defer{conn.close()}
    let session=try FlashSession(connection:conn)
    let current=try session.backUp()
    var bytes=current.bytes;bytes[0x4000]^=1;bytes[0x9a123]^=2
    let target=FlashBackup(bytes:bytes,uniqueID:current.uniqueID,chipKey:current.chipKey,flashID:current.flashID,loaderVersion:current.loaderVersion,date:Date())
    let foreign=FlashBackup(bytes:bytes,uniqueID:"aabbccddeeff1234",chipKey:current.chipKey,flashID:current.flashID,loaderVersion:"1.3",date:Date())
    var refused=false
    do{_=try makePlan(foreign,current)}catch{refused=true}
    guard refused,sim.flashWrites==0,sim.erasedSectors.isEmpty else{throw BackupFailure("Foreign-unit restore was not refused.")}
    let plan=try makePlan(target,current)
    guard plan.sectors==[0x4000,0x9a000] else{throw BackupFailure("Wrong changed sector list.")}
    // After authorizing, deliberately try an off-plan erase; must be blocked.
    try conn.armRestore(plan)
    var c=[UInt8](repeating:0xff,count:16);c[0]=0xfb;c[1]=0x01;c[2]=0;c[3]=0;c[4]=0;c[5]=0
    refused=false
    do{_=try conn.execute(c,.receive(16))}catch{refused=true}
    conn.disarmRestore()
    guard refused,sim.erasedSectors.isEmpty else{throw BackupFailure("Off-plan erase accepted.")}
    try executePlan(plan,session,conn)
    guard sim.flash==bytes,Set(sim.erasedSectors)==Set(plan.sectors),sim.flashWrites>0 else{throw BackupFailure("Raw restore simulator failed full comparison.")}
    let noop=try makePlan(target,session.backUp())
    guard noop.isEmpty else{throw BackupFailure("Identical image should have no changed sectors.")}
    emit("ready",["tests":"same-unit raw restore, off-plan erase refusal, foreign unit refusal, changed sectors and full readback"])
}

func run()throws {
    let args=Array(CommandLine.arguments.dropFirst())
    // Resolve resources relative to the signed application executable; do not
    // accept a user-supplied loader path.
    let resources=URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/FM1Kit")
    let loaders=try Loaders.verify(resources)
    if args.first=="--fm1-restore" {try rawRestore(args,loaders:loaders);return}
    if args==["--fm1-self-test"] {
        guard geteuid() != 0 else {throw BackupFailure("Simulation must not run as root.")}
        let sim=SimulatedDownloadMode()
        let guarded=BackupOnlyConnection(sim,loaders:loaders)
        for opcode in [0xfb00,0xfb01,0xfb04,0xfc43,0xfc44,0xfc45,0xffff] {
            var c=Array(repeating:UInt8(0xff),count:16);c[0]=UInt8(opcode>>8);c[1]=UInt8(opcode&255)
            do {_=try guarded.execute(c,.receive(16));throw BackupFailure("Write opcode accepted.")}
            catch is DownloadModeError {}
        }
        let b=try readBackup(guarded,progress:{_ in})
        guard b.bytes==sim.flash,sim.flashWrites==0,sim.blockErases==0,sim.erasedSectors.isEmpty,sim.isClosed else {throw BackupFailure("Simulated backup differs or wrote flash.")}
        let bad=SimulatedDownloadMode();bad.corruptsReadsAfter=64
        do {_=try readBackup(BackupOnlyConnection(bad,loaders:loaders),progress:{_ in});throw BackupFailure("Corrupt second read accepted.")}
        catch is DownloadModeError {}
        let wrong=SimulatedDownloadMode();wrong.chipKey=0x1234
        var rejected=false
        do {_=try readBackup(BackupOnlyConnection(wrong,loaders:loaders),progress:{_ in})} catch {rejected=true}
        guard rejected else {throw BackupFailure("Foreign chip key accepted.")}
        try rawRestoreTests(loaders)
        emit("ready",["simulated":true,"tests":"real FM1Kit backup, command allow-list, corrupt read and foreign key refusal"])
        emit("helper_exit",["status":0]);return
    }
    if args==["--fm1-preflight"] {
        guard USBDownloadModeConnection.deviceCount()==0 else {throw BackupFailure("A device is already in ROM mode. Disconnect it and identify only the FM-1 in normal mode.")}
        emit("ready",["rom_devices":0]);emit("helper_exit",["status":0]);return
    }
    guard args.count==5,["--fm1-check-output","--fm1-dump"].contains(args[0]),
          args[1]=="--output",args[3]=="--identity",normal(args[4]),geteuid()==0 else {throw BackupFailure("Only explicit FM-1 administrator backup and destination check are authorized.")}
    let dest=try Destination(args[2])
    if args[0]=="--fm1-check-output" {
        try dest.probe();emit("ready",["destination_checked":true]);emit("helper_exit",["status":0]);return
    }
    emit("diagnostic",["details":["stage":"FM1Kit USB download mode capture","reader":"m-bootloader 1.3","read_only":true]])
    let usb=try USBDownloadModeConnection.open(waitingUpTo:.seconds(30))
    defer {usb.close()}
    let b=try readBackup(BackupOnlyConnection(usb,loaders:loaders)){f in
        emit("progress",["fraction":f,"message":"Reading FM-1 flash twice and verifying chip CRC-32…"])
    }
    try save(b,dest,identity:args[4])
    emit("helper_exit",["status":0])
}
do {try run()} catch {
    emit("error",["message":error.localizedDescription])
    emit("helper_exit",["status":1]);exit(1)
}

