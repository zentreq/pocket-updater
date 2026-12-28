// SPDX-License-Identifier: GPL-3.0-only
// Read-only WL82 procedure follows the existing Pocket FX/Pendel helper.
import Foundation
import CryptoKit
import Darwin

enum ROMBackup {
    static let version = "0.3.4"
    static let readerBlob = "3b47cffaf7bd87f27163ca7bf0c7deb0c783ac87"
    static let readerSize = 24064
    static let ram = 0x1C02000
    static let chunk = 512
    static func original(_ identity: String) -> Bool { TankGBackup.original(identity) || identity == "HUSH-I-PRO_056" }
    static func sha256(_ data: Data) -> String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }
    static func verifyReader(_ bytes: [UInt8]) throws {
        let header = Array("blob \(bytes.count)\0".utf8)
        let hash = Insecure.SHA1.hash(data:Data(header + bytes)).map { String(format:"%02x",$0) }.joined()
        guard bytes.count == readerSize, hash == readerBlob,
              sha256(Data(bytes)) == "d41da6126760c9d66660bcc0cac8d27d221806c5e369a8036921efe68dca5376" else { throw FXError("The bundled RAM reader failed its integrity check.") }
    }
    static func emit(_ event: String, _ fields: [String:Any] = [:]) {
        var object = fields; object["event"] = event
        if let data = try? JSONSerialization.data(withJSONObject:object,options:[.sortedKeys]),
           let text = String(data:data,encoding:.utf8) { print(text); fflush(stdout) }
    }
    static func le(_ value: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded:value >> (8*$0)) } }
    static func be(_ value: Int, _ count: Int) -> [UInt8] { Array(le(value,count).reversed()) }
    static func readBE(_ bytes: [UInt8], _ at: Int, _ count: Int) -> Int { (0..<count).reduce(0) { ($0 << 8) | Int(bytes[at+$1]) } }
    static func cdb(_ command: Int, _ args: [UInt8] = []) -> [UInt8] { let bytes = be(command,2)+args; return bytes+Array(repeating:0xff,count:16-bytes.count) }
    static func allow(_ command: [UInt8], count: Int, outgoing: Bool, flashSize: Int) throws {
        if command == [0x12,0,0,0,0x24,0], count == 36, !outgoing { return }
        guard command.count == 16, (1...chunk).contains(count) else { throw FXError("Blocked an invalid backup command.") }
        let opcode = readBE(command,0,2)
        if opcode == 0xFB06, outgoing {
            let address = readBE(command,2,4), length = readBE(command,6,2)
            if address >= ram, address + length <= ram + readerSize, count == length { return }
        } else if opcode == 0xFB08, !outgoing, count == 16, command == cdb(0xFB08,be(ram,4)+be(1,2)) { return }
        else if opcode == 0xFC09, !outgoing, count == 16, command == cdb(0xFC09,be(0xAC6900,4)) { return }
        else if opcode == 0xFC0A, !outgoing, count == 16, command == cdb(0xFC0A) { return }
        else if opcode == 0xFD05, !outgoing {
            let address = readBE(command,2,4), length = readBE(command,6,2)
            if count == length, address <= flashSize, length <= flashSize-address { return }
        }
        throw FXError("Blocked a command outside the read-only flash-backup procedure.")
    }
}

struct ROMAccessError: LocalizedError {
    var details: [String:Any]
    let message: String
    init(_ stage: String, _ error: Error, _ context: [String:Any] = [:]) {
        let native = error as NSError
        let code = String(format:"0x%08x",UInt32(truncatingIfNeeded:native.code))
        var value: [String:Any] = ["stage":stage,"transport":"IOUSBHost","helper_version":ROMBackup.version,
            "effective_uid":Int(geteuid()),"platform":ProcessInfo.processInfo.operatingSystemVersionString,
            "vid":"4c4a","pid":"8057","native_domain":native.domain,
            "native_code":native.code,"native_code_hex":code,"message":native.localizedDescription]
        var chain = [[String:Any]](), current: NSError? = native
        for _ in 0..<4 {
            guard let item = current else { break }
            chain.append(["domain":item.domain,"code":item.code,"code_hex":String(format:"0x%08x",UInt32(truncatingIfNeeded:item.code)),"message":item.localizedDescription])
            current = item.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        value["native_errors"] = chain
        context.forEach { value[$0.key] = $0.value }
        details = value
        message = "Native USB operation stopped at \(stage): \(native.domain) \(code): \(native.localizedDescription). See Diagnostics → Copy Log."
    }
    var errorDescription: String? { message }
}

protocol ROMPipe: AnyObject {
    func send(_ bytes: [UInt8], stage: String) throws
    func receive(_ count: Int, stage: String) throws -> [UInt8]
}

protocol ROMCommands: AnyObject {
    var flashSize: Int { get set }
    func transfer(_ command: [UInt8], count: Int, outgoing: [UInt8]?) throws -> [UInt8]
}

final class ROMBulk: ROMCommands {
    let pipe: ROMPipe
    var flashSize = 0
    private var tag: UInt32 = 0
    init(_ pipe: ROMPipe) { self.pipe = pipe }
    func transfer(_ command: [UInt8], count: Int, outgoing: [UInt8]? = nil) throws -> [UInt8] {
        try ROMBackup.allow(command,count:count,outgoing:outgoing != nil,flashSize:flashSize)
        return try perform(command,count:count,outgoing:outgoing,tankWrite:false)
    }
    // The ordinary transfer interface remains read-only. Only a validated
    // immutable plan can call these exact application-sector operations.
    func tankBufferSize() throws -> Int {
        let r=try perform(ROMBackup.cdb(0xFC14),count:16,outgoing:nil,tankWrite:false)
        guard r.count==16,Array(r.prefix(2))==ROMBackup.be(0xFC14,2) else{throw FXError("Tank loader buffer query was not acknowledged.")}
        return ROMBackup.readBE(r,2,4)
    }
    func tankErase(_ address:Int,plan:TankWritePlan)throws {
        guard flashSize==TankGBackup.size,plan.permitsSector(address) else{throw FXError("Blocked erase outside the validated Tank application plan.")}
        _=try perform(ROMBackup.cdb(0xFB01,ROMBackup.be(address,4)),count:16,outgoing:nil,tankWrite:true)
    }
    func tankProgram(_ address:Int,data:Data,plan:TankWritePlan)throws {
        guard flashSize==TankGBackup.size,plan.permitsSector(address),data.count==TankWritePlan.sector,
              data==plan.targetSector(address) else{throw FXError("Blocked write outside the validated Tank application plan or with unexpected data.")}
        let bytes=Array(data), crc=FirmwarePackage.crc(bytes)
        let args=ROMBackup.be(address,4)+ROMBackup.be(bytes.count,2)+[0]+ROMBackup.le(crc,2)
        _=try perform(ROMBackup.cdb(0xFB04,args),count:bytes.count,outgoing:bytes,tankWrite:true)
    }
    func stereoErase(_ address:Int,plan:StereoRestorePlan)throws {
        guard flashSize==GalaxiaBackupEvidence.size,plan.permitsSector(address) else{throw FXError("Blocked stereo erase outside verified changed sectors.")}
        _=try perform(ROMBackup.cdb(0xFB01,ROMBackup.be(address,4)),count:16,outgoing:nil,tankWrite:true)
    }
    func stereoProgram(_ address:Int,data:Data,plan:StereoRestorePlan)throws {
        guard flashSize==GalaxiaBackupEvidence.size,plan.permitsPage(address,data:data) else{throw FXError("Blocked stereo page write outside verified restore plan.")}
        let bytes=Array(data)
        let args=ROMBackup.be(address,4)+ROMBackup.be(bytes.count,2)+[0]+ROMBackup.le(FirmwarePackage.crc(bytes),2)
        _=try perform(ROMBackup.cdb(0xFB04,args),count:bytes.count,outgoing:bytes,tankWrite:true)
    }
    private func perform(_ command:[UInt8],count:Int,outgoing:[UInt8]?,tankWrite:Bool)throws->[UInt8] {
        if let output = outgoing, output.count != count {throw FXError("Invalid USB payload length.")}
        tag &+= 1; if tag == 0 { tag = 1 }
        var wrapper = ROMBackup.le(0x43425355,4)
        wrapper += ROMBackup.le(Int(tag),4)
        wrapper += ROMBackup.le(count,4)
        wrapper += [outgoing == nil ? 0x80 : 0,0,UInt8(command.count)]
        wrapper += command
        wrapper += [UInt8](repeating:0,count:16-command.count)
        try pipe.send(wrapper,stage:tankWrite ? "Firmware restore command wrapper" : "send backup command wrapper")
        let result: [UInt8]
        if let output = outgoing {try pipe.send(output,stage:tankWrite ? "Firmware restore payload" : "send RAM reader chunk");result=[]}
        else {result=try pipe.receive(count,stage:tankWrite ? "Firmware restore reply" : "read backup command data");guard result.count==count else{throw FXError("Short USB data read.")}}
        let status=try pipe.receive(13,stage:tankWrite ? "Firmware restore status" : "read backup command status")
        guard status.count == 13, OTA.le(status,0,4) == 0x53425355, OTA.le(status,4,4) == Int(tag),
              OTA.le(status,8,4) == 0, status[12] == 0 else { throw FXError("USB command status did not confirm a complete transfer.") }
        return result
    }
}

final class ROMReader {
    let transport: ROMCommands
    init(_ transport: ROMCommands) { self.transport = transport }
    var flashSize: Int { transport.flashSize }
    private(set) var tankKey: Int?
    private func response(_ opcode: Int, _ args: [UInt8] = []) throws -> [UInt8] {
        let bytes = try transport.transfer(ROMBackup.cdb(opcode,args),count:16,outgoing:nil)
        guard bytes.count == 16, Array(bytes.prefix(2)) == ROMBackup.be(opcode,2) else { throw FXError("The RAM reader returned an unexpected command response.") }
        return Array(bytes.dropFirst(2))
    }
    func start(_ bytes: [UInt8], verify: ([UInt8]) throws -> Void = ROMBackup.verifyReader, tank: Bool = false, stereo:Bool=false) throws -> Int {
        try verify(bytes)
        let inquiry = try transport.transfer([0x12,0,0,0,0x24,0],count:36,outgoing:nil)
        guard inquiry.count == 36, String(bytes:inquiry[16..<32],encoding:.ascii)?.trimmingCharacters(in:.whitespaces) == "UBOOT1.00" else { throw FXError("USB device is not the expected UBOOT1.00 ROM loader.") }
        if stereo {
            guard String(bytes:inquiry[8..<16],encoding:.ascii)?.trimmingCharacters(in:.whitespaces)=="WL82" else {throw FXError("Expected exact WL82 ROM inquiry.")}
        }
        for offset in stride(from:0,to:bytes.count,by:ROMBackup.chunk) {
            let chunk = Array(bytes[offset..<min(offset+ROMBackup.chunk,bytes.count)])
            var args = ROMBackup.be(ROMBackup.ram+offset,4)
            args += ROMBackup.be(chunk.count,2)
            args.append(0)
            args += ROMBackup.le(FirmwarePackage.crc(chunk),2)
            _ = try transport.transfer(ROMBackup.cdb(0xFB06,args),count:chunk.count,outgoing:chunk)
        }
        _ = try response(0xFB08,ROMBackup.be(ROMBackup.ram,4)+ROMBackup.be(1,2))
        let keyReply = try response(0xFC09,ROMBackup.be(0xAC6900,4))
        if tank || stereo { tankKey = try TankGBackup.chipKey(keyReply) }
        let info = try response(0xFC0A), flashID = OTA.le(info,2,4), capacity = flashID & 255
        guard [0x03,0x16].contains(Int(info[0])), (0x13...0x18).contains(capacity) else { throw FXError("Unsupported flash type or capacity; no flash read was started.") }
        if tank, Int(info[0]) != 3 || capacity != 0x14 { throw FXError("Tank v2 backup requires the expected 1 MiB SPI flash; no flash read started.") }
        if stereo {
            guard flashID==GalaxiaBackupEvidence.flashID,info[0]==3,tankKey==GalaxiaBackupEvidence.key else{throw FXError("Stereo pedal live SPI flash ID or chip key differs; read stopped.")}
        }
        transport.flashSize = 1 << capacity
        return flashID
    }
    func read(_ address: Int, _ count: Int) throws -> [UInt8] {
        try transport.transfer(ROMBackup.cdb(0xFD05,ROMBackup.be(address,4)+ROMBackup.be(count,2)),count:count,outgoing:nil)
    }
}

enum ROMFiles {
    static func validate(_ folder: URL) throws -> (uid_t,gid_t) {
        var value = stat()
        guard lstat(folder.path,&value) == 0, value.st_mode & S_IFMT == S_IFDIR else { throw FXError("Choose a real backup folder, not a symlink.") }
        guard try FileManager.default.contentsOfDirectory(atPath:folder.path).isEmpty else { throw FXError("Choose a new, empty backup folder. Existing backups will not be overwritten.") }
        return (value.st_uid,value.st_gid)
    }
    static func checkDestination(_ folder: URL) throws {
        let owner = try validate(folder)
        let probe = folder.appendingPathComponent(".pocketfx-destination-probe")
        let stream = try exclusive(probe,owner:owner)
        do {
            try stream.close()
            try FileManager.default.removeItem(at:probe)
        } catch {
            try? stream.close()
            try? FileManager.default.removeItem(at:probe)
            throw error
        }
    }
    static func exclusive(_ url: URL, owner: (uid_t,gid_t)) throws -> FileHandle {
        let descriptor = open(url.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0o600)
        guard descriptor >= 0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno)) }
        guard fchmod(descriptor,0o600) == 0 else {
            let error = errno; close(descriptor); throw NSError(domain:NSPOSIXErrorDomain,code:Int(error))
        }
        if geteuid() == 0, fchown(descriptor,owner.0,owner.1) != 0 {
            let error = errno; close(descriptor); throw NSError(domain:NSPOSIXErrorDomain,code:Int(error))
        }
        return FileHandle(fileDescriptor:descriptor,closeOnDealloc:true)
    }
    static func save(_ reader: ROMReader, folder: URL, identity: String, flashID: Int,
                     deadline: TimeInterval = ProcessInfo.processInfo.systemUptime+600,
                     event: (String,[String:Any]) -> Void = ROMBackup.emit) throws {
        guard ROMBackup.original(identity), (524288...16777216).contains(reader.flashSize), reader.flashSize & (reader.flashSize-1) == 0 else { throw FXError("Unsupported original identity or flash size.") }
        let owner = try validate(folder), size = reader.flashSize
        let tank = TankGBackup.supported(identity)
        if tank { guard size == TankGBackup.size, reader.tankKey != nil else { throw FXError("Tank v2 capacity or live chip key not verified.") } }
        var hashes = [String]()
        for pass in 1...2 {
            let partial = folder.appendingPathComponent("flash-\(pass).partial")
            let stream = try exclusive(partial,owner:owner)
            do {
                var digest = SHA256(), distinct = Set<UInt8>()
                for address in stride(from:0,to:size,by:ROMBackup.chunk) {
                    guard ProcessInfo.processInfo.systemUptime <= deadline else { throw FXError("Backup exceeded its time limit; incomplete files are not verified backups.") }
                    let count = min(ROMBackup.chunk,size-address), bytes = try reader.read(address,count)
                    guard bytes.count == count else { throw FXError("Incomplete flash read.") }
                    let data = Data(bytes); try stream.write(contentsOf:data); digest.update(data:data); distinct.formUnion(bytes)
                    if address % 32768 == 0 || address+count == size {
                        event("progress",["pass_number":pass,"fraction":Double((pass-1)*size+address+count)/Double(2*size),"message":"Reading original flash: pass \(pass) of 2"])
                    }
                }
                try stream.synchronize(); try stream.close()
                guard distinct.count > 1 else { throw FXError("The flash read is uniform; it will not be accepted as a backup.") }
                try FileManager.default.moveItem(at:partial,to:folder.appendingPathComponent("flash-\(pass).bin"))
                hashes.append(digest.finalize().map { String(format:"%02x",$0) }.joined())
            } catch { try? stream.close(); throw error }
        }
        guard hashes[0] == hashes[1] else { throw FXError("The two flash reads differ. Keep these files for diagnosis; this is not a verified backup.") }
        if tank {
            let one = try Data(contentsOf:folder.appendingPathComponent("flash-1.bin"))
            let two = try Data(contentsOf:folder.appendingPathComponent("flash-2.bin"))
            guard one == two, ROMBackup.sha256(one) == hashes[0] else { throw FXError("Tank v2 local readback mismatch.") }
            try TankGBackup.validate(one,liveKey:reader.tankKey)
            let note = TankGBackup.bassV2(identity)
                ? "Private Tank-B v2 physical flash backup. NEVER use the original Windows GHR Tank-G installer/restorer on Tank-B. A separate experimental Pocket Updater same-unit app-area recovery is available; keep an offline copy.\n"
                : "Private Tank-G factory flash backup; keep an offline copy. Same-unit application-area restore is a separate experimental action.\n"
            for (name,data) in [("flash_full_1MiB.bin",one),("SHA256SUMS.txt",Data((hashes[0]+" *flash_full_1MiB.bin\n").utf8)),("KEEP THIS FOLDER.txt",Data(note.utf8))] {
                let stream = try exclusive(folder.appendingPathComponent(name),owner:owner)
                defer { try? stream.close() }
                try stream.write(contentsOf:data); try stream.synchronize(); try stream.close()
                guard try Data(contentsOf:folder.appendingPathComponent(name)) == data else { throw FXError("Tank v2 export readback failed.") }
            }
        }
        let manifest: [String:Any] = ["schema":1,"kind":"pocketfx-original-flash","original_identity":identity,
            "flash_size":size,"sha256":hashes[0],"files":["flash-1.bin","flash-2.bin"],"reads_match":true,
            "loader_git_blob":ROMBackup.readerBlob,"flash_id":String(format:"%08x",flashID),
            "tank_ghr_layout_validated":tank,"tank_b_v2_experimental":TankGBackup.bassV2(identity),"created_utc":ISO8601DateFormatter().string(from:Date()),"transport":"IOUSBHost","helper_version":ROMBackup.version]
        let stream = try exclusive(folder.appendingPathComponent("manifest.json"),owner:owner)
        do { try stream.write(contentsOf:JSONSerialization.data(withJSONObject:manifest,options:[.prettyPrinted,.sortedKeys])); try stream.synchronize(); try stream.close() }
        catch { try? stream.close(); throw error }
        event("complete",["folder":folder.path,"sha256":hashes[0],"flash_size":size])
    }
    static func diagnostic(_ folder: URL, _ details: [String:Any]) {
        // Keep the original error even if the destination itself is inaccessible.
        var value = stat()
        guard lstat(folder.path,&value) == 0, value.st_mode & S_IFMT == S_IFDIR else { return }
        do {
            let stream = try exclusive(folder.appendingPathComponent("usb-diagnostic.json"),owner:(value.st_uid,value.st_gid))
            defer { try? stream.close() }
            try stream.write(contentsOf:JSONSerialization.data(withJSONObject:details,options:[.prettyPrinted,.sortedKeys]))
        } catch { }
    }
}


enum StereoNativeBackup {
    static func capture(_ reader:ROMReader,flashID:Int,args:StereoBackupArguments)throws {
        guard flashID==GalaxiaBackupEvidence.flashID,reader.tankKey==GalaxiaBackupEvidence.key,
              reader.flashSize==GalaxiaBackupEvidence.size else{throw FXError("Stereo-pedal flash geometry or key not verified.")}
        let owner=try ROMFiles.validate(args.output),size=reader.flashSize
        let deadline=ProcessInfo.processInfo.systemUptime+600
        func save(_ name:String,_ data:Data)throws {
            let path=args.output.appendingPathComponent(name)
            let handle=try ROMFiles.exclusive(path,owner:owner)
            defer{try? handle.close()}
            try handle.write(contentsOf:data);try handle.synchronize();try handle.close()
            guard try Data(contentsOf:path)==data else{throw FXError("Stereo-pedal local file readback differs.")}
        }
        func pass(_ n:Int)throws->Data {
            var data=Data();data.reserveCapacity(size)
            for address in stride(from:0,to:size,by:ROMBackup.chunk) {
                guard ProcessInfo.processInfo.systemUptime<=deadline else{throw FXError("Stereo-pedal capture timed out.")}
                let bytes=try reader.read(address,ROMBackup.chunk)
                guard bytes.count==ROMBackup.chunk else{throw FXError("Incomplete stereo-pedal read.")}
                data.append(contentsOf:bytes)
                if address%32768==0 || address+ROMBackup.chunk==size {
                    ROMBackup.emit("progress",["message":"Original stereo-pedal flash: pass \(n)/2","fraction":Double((n-1)*size+address+ROMBackup.chunk)/Double(size*2)])
                }
            }
            try save("flash-\(n).bin",data)
            return data
        }
        let a=try pass(1),b=try pass(2)
        guard a==b else{throw FXError("Independent stereo-pedal flash reads differ. Both files retained; no verified manifest.")}
        try GalaxiaBackupEvidence.validateStock(a,identity:args.identity,hash:ROMBackup.sha256)
        let digest=ROMBackup.sha256(a)
        let m=StereoPedalManifest(schema:1,kind:"pocketfx-stereo-original",original_identity:args.identity,flash_size:size,sha256:digest,
            files:["flash-1.bin","flash-2.bin"],reads_match:true,flash_id:"856014",chip_key:"980f",loader_git_blob:ROMBackup.readerBlob,
            usb_serial_sha256:args.serialSHA,usb_location:args.location)
        try save("flash_full_1MiB.bin",a)
        try save("SHA256SUMS.txt",Data((digest+" *flash_full_1MiB.bin\n").utf8))
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        try save("manifest.json",try encoder.encode(m))
        ROMBackup.emit("complete",["folder":args.output.path,"sha256":digest,"flash_size":size])
    }
}

// Explicit restore only. Read-only backup entry points cannot reach this job.
enum StereoNativeRestore {
    static func run(_ reader:ROMReader,bulk:ROMBulk,flashID:Int,args:StereoRestoreArguments,stock:Data)throws {
        guard ROMBackup.sha256(stock)==args.sha else{throw FXError("Original backup digest differs.")}
        try apply(reader,bulk:bulk,flashID:flashID,folder:args.output,stock:stock,application:nil,packageSHA:nil)
    }
    static func install(_ reader:ROMReader,bulk:ROMBulk,flashID:Int,args:StereoFWSCInstallArguments,stock:Data,application:Data)throws {
        try apply(reader,bulk:bulk,flashID:flashID,folder:args.output,stock:stock,application:application,packageSHA:args.sha)
    }
    private static func apply(_ reader:ROMReader,bulk:ROMBulk,flashID:Int,folder:URL,stock:Data,application:Data?,packageSHA:String?)throws {
        guard flashID==GalaxiaBackupEvidence.flashID,reader.tankKey==GalaxiaBackupEvidence.key,
              reader.flashSize==GalaxiaBackupEvidence.size else{throw FXError("Stereo live geometry differs.")}
        let owner=try ROMFiles.validate(folder),size=reader.flashSize
        func save(_ name:String,_ data:Data)throws {
            let path=folder.appendingPathComponent(name)
            let h=try ROMFiles.exclusive(path,owner:owner);defer{try? h.close()}
            try h.write(contentsOf:data);try h.synchronize();try h.close()
            guard try Data(contentsOf:path)==data else{throw FXError("Rollback file readback differs.")}
        }
        func readAll(_ label:String,_ base:Double,_ scale:Double)throws->Data {
            let deadline=ProcessInfo.processInfo.systemUptime+600
            var data=Data();data.reserveCapacity(size)
            for address in stride(from:0,to:size,by:ROMBackup.chunk) {
                guard ProcessInfo.processInfo.systemUptime<=deadline else{throw FXError("Stereo restore read timed out.")}
                let bytes=try reader.read(address,ROMBackup.chunk)
                guard bytes.count==ROMBackup.chunk else{throw FXError("Short stereo flash read.")}
                data.append(contentsOf:bytes)
                if address%32768==0 || address+ROMBackup.chunk==size {
                    ROMBackup.emit("progress",["message":label,"fraction":base+scale*Double(address+ROMBackup.chunk)/Double(size)])
                }
            }
            return data
        }
        let a=try readAll("Preserving current flash (1/2)",0,0.15);try save("before-1.bin",a)
        let b=try readAll("Preserving current flash (2/2)",0.15,0.15);try save("before-2.bin",b)
        guard a==b,let first=a.first,a.contains(where:{$0 != first}) else{throw FXError("Pre-restore reads differ or are blank; nothing written.")}
        let target:Data
        if let application=application {target=try StereoFWSCInstallArguments.target(before:a,stock:stock,application:application)}
        else {target=stock}
        let targetSHA=ROMBackup.sha256(target)
        let plan=try StereoRestorePlan(before:a,stock:target)
        var record:[String:Any]=["kind":application == nil ? "pocketfx-stereo-pre-restore" : "pocketfx-stereo-pre-fwsc-install",
                                 "sha256":ROMBackup.sha256(a),"target_sha256":targetSHA,"bytes":size,"sectors":plan.sectors.count]
        if let packageSHA=packageSHA {record["fwsc_sha256"]=packageSHA}
        try save("rollback.json",try JSONSerialization.data(withJSONObject:record,options:[.sortedKeys,.prettyPrinted]))
        ROMBackup.emit("rollback_saved",["sectors":plan.sectors.count])
        let deadline=ProcessInfo.processInfo.systemUptime+900
        for (i,address) in plan.sectors.enumerated() {
            guard ProcessInfo.processInfo.systemUptime<=deadline else{throw FXError("Restore write timed out. Keep the pedal powered.")}
            try bulk.stereoErase(address,plan:plan)
            for off in stride(from:address,to:address+StereoRestorePlan.sector,by:StereoRestorePlan.page) {
                let page=target.subdata(in:off..<off+StereoRestorePlan.page)
                if page.contains(where:{$0 != 0xff}) {try bulk.stereoProgram(off,data:page,plan:plan)}
            }
            ROMBackup.emit("progress",["message":"\(application == nil ? "Restoring original stock" : "Installing FWSC app"): sector \(i+1)/\(plan.sectors.count)","fraction":0.3+0.4*Double(i+1)/Double(plan.sectors.count)])
        }
        let restored=try readAll("Verifying restored full flash (1/2)",0.7,0.15)
        guard restored==target else{throw FXError("Flash readback does not match target. Keep power connected.")}
        let again=try readAll("Verifying restored full flash (2/2)",0.85,0.15)
        guard again==target else{throw FXError("Second full readback differs. Keep power connected.")}
        try save(application == nil ? "restored.sha256" : "installed.sha256",Data((targetSHA+"\n").utf8))
        ROMBackup.emit("complete",["sha256":targetSHA,"flash_size":size,"sectors":plan.sectors.count])
    }
}
