// SPDX-License-Identifier: GPL-3.0-only
// OTA state machine adapted from Pocket AMP Tools v0.9.0, lib/src/pedal_updater.dart.
import Foundation

struct DevicePort: Equatable { let source: UInt32, destination: UInt32, name: String }
protocol DeviceLink: AnyObject {
    func send(_ bytes: [UInt8]) throws
    func read(_ seconds: TimeInterval) throws -> OTAFrame?
    func clear()
    func close()
    func diagnostics() -> String
}
extension DeviceLink { func diagnostics() -> String { "No transport counters" } }
protocol DeviceTransport {
    func ports() -> [DevicePort]
    func open(_ port: DevicePort) throws -> DeviceLink
    func galaxiaUSBLocation() throws -> UInt32?
}
extension DeviceTransport {
    func galaxiaUSBLocation() throws -> UInt32? {nil}
}
struct Detected: Equatable { let port: DevicePort; let identity: String }
final class Updater {
    let transport: DeviceTransport
    let log: (String) -> Void
    let progress: (String, Double?) -> Void
    init(_ transport: DeviceTransport, log: @escaping (String)->Void, progress: @escaping (String,Double?)->Void) { self.transport=transport;self.log=log;self.progress=progress }
    func identity(_ link: DeviceLink,allowUnnamedGalaxiaLoader:Bool=false) throws -> String? {
        Thread.sleep(forTimeInterval:0.3)
        link.clear()
        for attempt in 1...4 {
            try link.send(OTA.frame(OTA.identity))
            let end = ProcessInfo.processInfo.systemUptime + 1.0
            while ProcessInfo.processInfo.systemUptime < end {
                if let m = try link.read(max(0,end-ProcessInfo.processInfo.systemUptime)), m.command == OTA.identity {
                    if allowUnnamedGalaxiaLoader,m.payload.count==27,m.payload.allSatisfy({$0==0}) {return "ota-(unnamed)_0"}
                    let id = OTA.asciiZ(m.payload)
                    if !id.isEmpty && id.utf8.allSatisfy({ (32...126).contains($0) }) { return id }
                    log("Rejected identity payload: " + OTA.hex(m.payload))
                }
            }
            log("Identity attempt \(attempt) timed out; " + link.diagnostics())
        }; return nil
    }
    func detect(_ port: DevicePort) throws -> Detected {
        let link = try transport.open(port); defer { link.close() }
        if CubeBabyRead.portCandidate(port), transport.ports() == [port],
           (try? CubeBabyRead.probe(link)) != nil {
            log("\(port.name): Cube Baby AC V0.0.1, SINCO model 0x4FCE")
            return Detected(port:port,identity:CubeBabyRead.identity)
        }
        guard let id = try identity(link), !id.isEmpty else { throw FXError("No valid identity response. Check USB and close other MIDI apps.") }
        log("\(port.name): \(id)"); return Detected(port:port,identity:id)
    }
    func update(_ pkg: FirmwarePackage, _ device: Detected, requiredGalaxiaLocation:UInt32?=nil, onGalaxiaHandoff:(()->Void)?=nil) throws -> String {
        guard pkg.permits(device.identity) else { throw FXError("Unsupported device or firmware, or already updated.") }
        guard transport.ports() == [device.port] else { throw FXError("Disconnect other MIDI hardware and detect the device again.") }
        let location:UInt32?
        if pkg.isGalaxia {
            guard let l=try transport.galaxiaUSBLocation(),l != 0, requiredGalaxiaLocation == nil || requiredGalaxiaLocation == l else {throw FXError("Connect exactly one reviewed Galaxia/Elemental Pro USB device at the verified location.")}
            location=l
        } else {location=nil}
        var link = try transport.open(device.port); defer { link.close() }
        guard try identity(link) == device.identity else { throw FXError("Device identity changed; detect again.") }
        if let location=location {
            guard try transport.galaxiaUSBLocation()==location,transport.ports()==[device.port] else {throw FXError("Stereo pedal USB location or MIDI endpoint changed.")}
        }
        if !device.identity.hasPrefix("ota-") {
            progress("Preparing update loader",0); try link.send(OTA.arm)
            if pkg.isFM1 { Thread.sleep(forTimeInterval:2.0) }
            try serve(link,pkg.image,OTA.loaderEnd,10,"Loading updater",fm1:pkg.isFM1)
            if pkg.isGalaxia {onGalaxiaHandoff?()}
            link.close(); progress("Waiting for update mode",nil)
            // The pinned Pendel BSP's Pocket AMP writer identifies as ota-Pocket AMP_900.
            // Custom installation from the unrelated Fame identity or a pre-existing
            // loader is deliberately disallowed; the current verified backup is required.
            let expected = pkg.isFM1 ? "ota-FM-1_900" : (pkg.usesPendelLoader ? "ota-Pocket AMP_900" : "ota-" + device.identity)
            if let location=location {
                link = try waitForGalaxia(pkg.product,location:location,loader:true,timeout:60,sourceIdentity:device.identity,experimental:pkg.experimentalGalaxia)
            } else {link = try waitFor(expected,40)}
        }
        if let location=location {
            guard try transport.galaxiaUSBLocation()==location,transport.ports().count==1 else {throw FXError("Stereo pedal USB binding lost before write.")}
        }
        progress("Writing firmware",0); try link.send(OTA.arm)
        if pkg.isFM1 { Thread.sleep(forTimeInterval:2.0) }
        try serve(link,pkg.image,OTA.flashEnd,180,"Writing firmware",fm1:pkg.isFM1)
        link.close(); progress("Waiting for restart",nil)
        if let location=location {
            link = try waitForGalaxia(pkg.product,location:location,loader:false,timeout:60,experimental:pkg.experimentalGalaxia)
        } else {link = try waitFor(pkg.product,60)}
        progress("Update complete",1); log("Verified restart: \(pkg.product)")
        if pkg.isGalaxia {log("Stereo pedal restart identity verified; this is not byte-for-byte flash readback or proof of a same-version build.")}
        if pkg.isFM1 { log("FM-1 restart identity only; build suffix and exact flashed bytes cannot be read back via this protocol.") }
        return pkg.product
    }
    // Universal experimental MIDI path. The identity is evidence of a live
    // protocol, not a product allowlist. No blind sends to unresponsive ports.
    // A loader transition must return an OTA identity; report the actual restart.
    func experimentalUpdate(_ pkg:FirmwarePackage,_ device:Detected)throws->String {
        guard pkg.experimentalUserAuthorized,pkg.permits(device.identity),
              transport.ports()==[device.port] else {throw FXError("Select exactly one responsive MIDI device and verify the FWSC.")}
        let stereo=OTA.galaxiaNormal(device.identity) || device.identity.hasPrefix("ota-Galaxia_") || device.identity.hasPrefix("ota-SDK-Galaxia_") || device.identity.hasPrefix("ota-ELEMENTAL PRO_")
        let location:UInt32?
        if stereo {location=try transport.galaxiaUSBLocation()} else {location=nil}
        if stereo && location == nil {throw FXError("Cannot bind this stereo device to its live USB location.")}
        var link=try transport.open(device.port);defer{link.close()}
        guard try identity(link)==device.identity,transport.ports()==[device.port] else{throw FXError("MIDI identity or endpoint changed. Scan again.")}
        if let location=location {guard try transport.galaxiaUSBLocation()==location else{throw FXError("USB location changed.")}}
        if !device.identity.hasPrefix("ota-") {
            progress("Preparing experimental updater",0);try link.send(OTA.arm)
            if pkg.isFM1 {Thread.sleep(forTimeInterval:2)}
            try serve(link,pkg.image,OTA.loaderEnd,10,"Loading updater",fm1:pkg.isFM1)
            link.close()
            progress("Waiting for OTA loader",nil)
            let next=try waitForExperimental(loader:true,location:location,timeout:60)
            link=next.0
            log("Experimental loader identity: "+next.1)
        }
        if let location=location {guard try transport.galaxiaUSBLocation()==location else{throw FXError("USB location changed before flash transfer.")}}
        guard transport.ports().count==1 else{throw FXError("MIDI topology changed before flash transfer.")}
        progress("Writing experimental firmware",0);try link.send(OTA.arm)
        if pkg.isFM1 {Thread.sleep(forTimeInterval:2)}
        try serve(link,pkg.image,OTA.flashEnd,180,"Writing firmware",fm1:pkg.isFM1)
        link.close();progress("Waiting for actual restart identity",nil)
        let back=try waitForExperimental(loader:false,location:location,timeout:60)
        back.0.close()
        log("Observed restart: "+back.1+"; requested package: "+pkg.product+". Identity is not byte-for-byte flash verification.")
        progress("Restart observed",1)
        return back.1
    }
    private func waitForExperimental(loader:Bool,location:UInt32?,timeout:TimeInterval)throws->(DeviceLink,String) {
        let end=ProcessInfo.processInfo.systemUptime+timeout
        while ProcessInfo.processInfo.systemUptime<end {
            let ports=transport.ports()
            guard ports.count<=1 else{throw FXError("Multiple MIDI devices appeared; update stopped.")}
            if let location=location,let observed=try transport.galaxiaUSBLocation(),observed != location {
                throw FXError("A different USB location appeared; update stopped.")
            }
            if let port=ports.first,let link=try? transport.open(port) {
                if let id=try? identity(link,allowUnnamedGalaxiaLoader:loader && location != nil),
                   id.hasPrefix("ota-")==loader,transport.ports()==[port] {
                    if let bound=location {
                        if try transport.galaxiaUSBLocation()==bound {return (link,id)}
                    } else {return (link,id)}
                }
                link.close()
            }
            Thread.sleep(forTimeInterval:0.6)
        }
        throw FXError(loader ? "No responsive OTA loader appeared; flash transfer was not started. Inspect ROM recovery." : "Transfer ended, but no normal-mode restart identity was observed. Do not assume the firmware booted.")
    }
    // Called only after the UI verifies the live-session ticket, exact
    // package digest, backup and explicit owner confirmation.
    func resumeGalaxia(_ pkg:FirmwarePackage,_ device:Detected,location:UInt32)throws->String {
        guard pkg.trusted,(pkg.galaxiaCandidate || pkg.experimentalGalaxia),(device.identity=="ota-SDK-Galaxia_900" || device.identity=="ota-Galaxia_002"),
              location != 0,transport.ports()==[device.port],
              try transport.galaxiaUSBLocation()==location else{throw FXError("SDK resume preconditions failed.")}
        let link=try transport.open(device.port);defer{link.close()}
        guard try identity(link)==device.identity,transport.ports()==[device.port],
              try transport.galaxiaUSBLocation()==location else{throw FXError("SDK loader identity or USB location changed.")}
        progress("Resuming verified firmware",0);try link.send(OTA.arm)
        try serve(link,pkg.image,OTA.flashEnd,180,"Writing firmware")
        link.close();progress("Waiting for restart",nil)
        let back=try waitForGalaxia(pkg.product,location:location,loader:false,timeout:60,experimental:pkg.experimentalGalaxia);back.close()
        progress("Update complete",1);log("Verified restart: "+pkg.product)
        return pkg.product
    }
    // A loader is admitted only during a live same-session handoff, at the
    // original physical USB location. No anonymous or foreign-loader resume.
    private func waitForGalaxia(_ product:String,location:UInt32,loader:Bool,timeout:TimeInterval,sourceIdentity:String?=nil,experimental:Bool=false)throws->DeviceLink {
        let end=ProcessInfo.processInfo.systemUptime+timeout
        let expected=loader ? (OTA.galaxiaSDK(product) ? "ota-SDK-Galaxia_900" : "matching stock Galaxia/Elemental OTA loader") : product
        var lastObservation=""
        log("Galaxia handoff: waiting for "+expected+" at USB location "+String(format:"0x%08X",location))
        while ProcessInfo.processInfo.systemUptime<end {
            let ports=transport.ports()
            guard ports.count<=1 else {throw FXError("Multiple MIDI devices appeared; update stopped.")}
            let current=try transport.galaxiaUSBLocation()
            if let current=current {
                guard current==location else {throw FXError("Different USB location appeared; update stopped.")}
                if let p=ports.first {
                    if let l=try? transport.open(p) {
                        let id=try? identity(l,allowUnnamedGalaxiaLoader:loader && OTA.galaxiaStock(product))
                        if let id=id,
                           (loader ? (experimental ? id.hasPrefix("ota-") : OTA.galaxiaLoader(id,product:product)) : (experimental ? !id.hasPrefix("ota-") : id==product)),
                           // A stock OTA loader is admissible only when it is
                           // the same stock Galaxia unit that initiated handoff.
                           experimental || id != "ota-Galaxia_002" || sourceIdentity == "Galaxia_002" {
                            do {
                                guard transport.ports()==[p],try transport.galaxiaUSBLocation()==location else {
                                    throw FXError("Stereo pedal endpoint changed during identification.")
                                }
                            } catch {l.close();throw error}
                            log("Found "+id+" at original USB location.");return l
                        }
                        let observation="MIDI port "+p.name+" identity "+(id ?? "(no response)")+"; expected "+expected
                        if observation != lastObservation {log("Galaxia handoff: "+observation);lastObservation=observation}
                        l.close()
                    } else {
                        let observation="MIDI port "+p.name+" could not be opened"
                        if observation != lastObservation {log("Galaxia handoff: "+observation);lastObservation=observation}
                    }
                } else if lastObservation != "No MIDI ports at bound USB location" {
                    lastObservation="No MIDI ports at bound USB location"
                    log("Galaxia handoff: "+lastObservation)
                }
            } else if lastObservation != "Galaxia USB device absent" {
                lastObservation="Galaxia USB device absent"
                log("Galaxia handoff: "+lastObservation)
            }
            Thread.sleep(forTimeInterval:0.6)
        }
        throw FXError("Expected "+expected+" not observed at original USB location. Last observation: "+(lastObservation.isEmpty ? "none" : lastObservation)+". No firmware write was started in this phase.")
    }
    private func waitFor(_ expected: String,_ timeout: TimeInterval) throws -> DeviceLink {
        let end = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < end {
            let ports = transport.ports()
            if ports.count > 1 { throw FXError("Multiple MIDI devices appeared. Transfer stopped; do not unplug the updating device.") }
            if let p = ports.first, let l = try? transport.open(p) {
                if let id = try? identity(l), id == expected { log("Found \(expected)"); return l }; l.close()
            }
            Thread.sleep(forTimeInterval:0.6)
        }
        throw FXError("Expected \(expected) did not appear. Keep the device powered. Detect again and resume only if it reports update mode.")
    }
    private func serve(_ link: DeviceLink,_ image: [UInt8],_ finish: Int,_ idle: TimeInterval,_ label: String,fm1:Bool=false) throws {
        let start = ProcessInfo.processInfo.systemUptime; var last = start, seen = Set<Int>(), shown = -1.0
        while true {
            let now = ProcessInfo.processInfo.systemUptime
            guard now-last < idle, now-start < max(120,idle*3) else { throw FXError("\(label): device stopped requesting data. Keep it powered; check detection before resuming.") }
            guard let m = try link.read(0.25), let reply = try OTA.response(m,image:image,finish:finish) else { continue }
            if fm1 && !reply.finished { Thread.sleep(forTimeInterval:0.01) }
            try link.send(reply.bytes)
            if reply.finished {
                let until = ProcessInfo.processInfo.systemUptime + 0.6
                while ProcessInfo.processInfo.systemUptime < until {
                    do {
                        if let again = try link.read(0.1), again.command == OTA.data, again.payload.count == 8,
                           OTA.le(again.payload,1,4) == finish, OTA.le(again.payload,5,3) == 8,
                           let r = try OTA.response(again,image:image,finish:finish) { try link.send(r.bytes) }
                    } catch { break } // endpoint can disappear immediately after acknowledgement
                }
                progress(label,1); log("\(label): phase acknowledged"); return
            }
            if let range = reply.range { seen.formUnion(range) }; last = ProcessInfo.processInfo.systemUptime
            let f = min(0.99,Double(seen.count)/Double(image.count))
            if f-shown >= 0.005 { shown=f; progress(label,f) }
        }
    }
}



// Controller-specific read-only stock SINCO service. No OTA arm, erase, write,
// checksum command, ROM jump or restore is implemented here.
enum PadStockRead {
    static let size = 0x80000, chunk = 256
    static let command: UInt8 = 0x23
    static func knownIdentity(_ id: String) -> Bool {
        id.range(of:"^(SMC-PAD( Pocket)?|STARRYPAD MINI|Mini Pad|SMARTPAD MINI|SK16)_[0-9]{3}$",
                 options:[.regularExpression,.caseInsensitive]) != nil
    }
    static func padName(_ name: String) -> Bool {
        let n = name.lowercased().filter { $0.isLetter || $0.isNumber }
        return ["sinco","smcpad","starrypadmini","smartpadmini","minipad","sk16"].contains(where:{n.contains($0)})
    }
    static func privateName(_ name: String) -> Bool {
        // Explicit labels from CoreTransport distinguish ambiguous endpoints.
        if name.hasPrefix("Pad MIDI ·") { return false }
        if name.hasPrefix("Pad Private ·") { return padName(name) }
        return padName(name) && name.lowercased().contains("private")
    }
    static func eligible(_ ports: [DevicePort], _ device: Detected) -> Bool {
        knownIdentity(device.identity) && privateName(device.port.name) &&
            ports.filter { privateName($0.name) } == [device.port]
    }
    static func request(_ address: Int) throws -> [UInt8] {
        guard address >= 0, address <= size-chunk, address % chunk == 0 else {
            throw FXError("Invalid pad read address.")
        }
        let a = (0..<4).map { UInt8(truncatingIfNeeded: address >> (8*$0)) }
        return OTA.frame(command,[0]+a+[0,1,0])
    }
    static func block(_ frame: OTAFrame, _ address: Int) throws -> Data {
        guard frame.command == command, frame.payload.count == 8+chunk,
              frame.payload[0] == 0, OTA.le(frame.payload,1,4) == address,
              OTA.le(frame.payload,5,3) == chunk else {
            throw FXError("Unexpected or incomplete pad read response at \(String(format:"0x%05x",address)). No backup accepted.")
        }
        return Data(frame.payload.dropFirst(8))
    }
    static func capture(_ transport: DeviceTransport, _ device: Detected,
                        progress: (String,Double)->Void) throws -> (Data,Data) {
        guard eligible(transport.ports(),device) else {
            throw FXError("Select exactly one recognized pad private MIDI port. Disconnect other hardware.")
        }
        let link = try transport.open(device.port); defer { link.close() }
        let u = Updater(transport,log:{_ in},progress:{_,_ in})
        func recheck() throws {
            guard eligible(transport.ports(),device), try u.identity(link) == device.identity else {
                throw FXError("Pad identity or private port changed. No backup accepted.")
            }
        }
        func pass(_ index: Int) throws -> Data {
            try recheck()
            var data=Data(); data.reserveCapacity(size)
            for address in stride(from:0,to:size,by:chunk) {
                if address % 0x4000 == 0 {
                    guard eligible(transport.ports(),device) else { throw FXError("Pad connection changed.") }
                    progress("Reading pad flash view \(index)/2 · \(address/1024) KiB",Double((index-1)*size+address)/Double(2*size))
                }
                var answer: OTAFrame?
                for _ in 0..<3 {
                    link.clear()
                    try link.send(try request(address))
                    if let frame=try link.read(1.0) { answer=frame; break }
                }
                guard let frame=answer else {
                    throw FXError("Pad did not answer read at \(String(format:"0x%05x",address)). No backup accepted.")
                }
                data.append(try block(frame,address))
            }
            try recheck()
            guard data.count == size, let first=data.first, data.contains(where:{$0 != first}) else {
                throw FXError("Incomplete or blank pad flash view.")
            }
            return data
        }
        let a=try pass(1), b=try pass(2)
        guard a == b else { throw FXError("Pad flash views differ. Close editors and retry; no verified backup accepted.") }
        progress("Two matching 512 KiB SINCO reads verified",1)
        return (a,b)
    }
}


// Read-only Cube Baby AC V0.0.1 profile. Protocol and observed model/layout values:
// https://github.com/walbertfreitas/cubebaby-editor/blob/main/docs/PROTOCOL.md (MIT).
// The reported capacity is from the vendor table, not a JEDEC physical measurement.
// Only SINCO identity (0x11) and bounded read (0x23) commands are used.
enum CubeBabyRead {
    static let identity = "Cube Baby AC_001"
    static let size = 0x80000, chunk = 113, irBase = 0x69000, irSize = 0x8000, presetSize = 48
    static let command: UInt8 = 0x23
    static let modelInfo: [UInt8] = [1,0,0,0,0xce,0x4f,0,0,0,0,3,0,0,0,6,0,0,0x90,6,0]
    static func portCandidate(_ port: DevicePort) -> Bool {
        port.name == "USB2.0 Device" || port.name.hasPrefix("USB2.0 Device MIDI ")
    }
    static func eligible(_ ports: [DevicePort], _ device: Detected) -> Bool {
        device.identity == identity && portCandidate(device.port) && ports == [device.port]
    }
    static func request(bank: Int,address: Int,count: Int) throws -> [UInt8] {
        let limit = bank == 0 ? size : bank == 5 ? presetSize : 0
        guard count > 0, count <= chunk, address >= 0, address <= limit-count else {
            throw FXError("Cube Baby read outside the reviewed bank or block size.")
        }
        let a = (0..<4).map { UInt8(truncatingIfNeeded:address >> ($0*8)) }
        let n = (0..<3).map { UInt8(truncatingIfNeeded:count >> ($0*8)) }
        return OTA.frame(command,[UInt8(bank)]+a+n)
    }
    static func block(_ frame: OTAFrame,bank: Int,address: Int,count: Int) throws -> Data {
        guard frame.command == command, frame.payload.count == 8+count,
              Int(frame.payload[0]) == bank, OTA.le(frame.payload,1,4) == address,
              OTA.le(frame.payload,5,3) == count else {
            throw FXError("Unexpected Cube Baby memory response. No verified backup accepted.")
        }
        return Data(frame.payload.dropFirst(8))
    }
    private static func transact(_ link: DeviceLink,_ bytes:[UInt8],_ cmd:UInt8) throws -> OTAFrame {
        link.clear()
        try link.send(bytes)
        let end = ProcessInfo.processInfo.systemUptime+2
        while ProcessInfo.processInfo.systemUptime < end {
            guard let reply = try link.read(max(0,end-ProcessInfo.processInfo.systemUptime)) else {break}
            if reply.command == cmd {return reply}
        }
        throw FXError("Cube Baby read command timed out. No verified backup accepted.")
    }
    static func probe(_ link: DeviceLink) throws -> [UInt8] {
        let response = try transact(link,OTA.frame(OTA.identity),OTA.identity)
        let signature = Array("SINCO-CubeBaby     ".utf8)
        guard response.payload.count == signature.count+8,
              Array(response.payload.prefix(signature.count)) == signature,
              response.payload[signature.count] == 1 else {
            throw FXError("Not the reviewed Cube Baby V0.0.1 identity.")
        }
        let f = try transact(link,request(bank:0,address:0x2100,count:20),command)
        let info = try block(f,bank:0,address:0x2100,count:20)
        guard Array(info) == modelInfo else {
            throw FXError("Cube Baby AC model or flash geometry did not match 0x4FCE. Read stopped.")
        }
        return response.payload
    }
    static func capture(_ transport: DeviceTransport,_ device: Detected,full: Bool,
                        preserve: (String,Data)throws->Void = {_,_ in},
                        progress: (String,Double)->Void) throws -> [String:Data] {
        guard eligible(transport.ports(),device) else {
            throw FXError("Identify exactly one Cube Baby AC and disconnect other MIDI hardware.")
        }
        let link = try transport.open(device.port); defer {link.close()}
        let initial = try probe(link)
        let started = ProcessInfo.processInfo.systemUptime
        let deadline = started + 1800
        func recheck() throws {
            guard eligible(transport.ports(),device), try probe(link) == initial else {
                throw FXError("Cube Baby identity or connection changed.")
            }
        }
        func read(_ bank:Int,_ start:Int,_ length:Int,_ label:String,_ base:Double,_ scale:Double) throws -> Data {
            var data = Data();data.reserveCapacity(length)
            var address = start
            while address < start+length {
                guard ProcessInfo.processInfo.systemUptime < deadline else {throw FXError("Cube Baby read exceeded its time limit.")}
                let offset = address-start
                if offset/chunk % 128 == 0 {
                    guard eligible(transport.ports(),device) else {throw FXError("Cube Baby connection changed.")}
                    let f=base+scale*Double(offset)/Double(length)
                    let elapsed=ProcessInfo.processInfo.systemUptime-started
                    let eta = f>0.02 ? " · ~"+String(Int(max(0,elapsed*(1-f)/f)/60)+1)+" min remaining" : ""
                    progress(label+" · "+String(offset/1024)+" KiB"+eta,f)
                }
                let count = min(chunk,start+length-address)
                let f = try transact(link,request(bank:bank,address:address,count:count),command)
                data.append(try block(f,bank:bank,address:address,count:count))
                address += count
            }
            return data
        }
        func pair(_ bank:Int,_ start:Int,_ length:Int,_ label:String,_ base:Double,_ scale:Double) throws -> Data {
            try recheck()
            let a = try read(bank,start,length,label+" 1/2",base,scale/2)
            try recheck()
            let b = try read(bank,start,length,label+" 2/2",base+scale/2,scale/2)
            try recheck()
            guard a.count == length, a == b else {throw FXError("Cube Baby "+label+" reads differ.")}
            return a
        }
        let userScale:Double = full ? 0.1 : 1
        let presets = try pair(5,0,presetSize,"Presets",0,userScale*0.1)
        let irs = try pair(0,irBase,irSize,"IR sectors",userScale*0.1,userScale*0.9)
        var files = ["presets.bin":presets,"irs.bin":irs]
        try preserve("presets.bin",presets);try preserve("irs.bin",irs)
        if full {
            try recheck()
            let a = try read(0,0,size,"Firmware bank 0 · 1/2",0.1,0.45)
            try preserve("bank0-1.bin",a)
            try recheck()
            let b = try read(0,0,size,"Firmware bank 0 · 2/2",0.55,0.45)
            try preserve("bank0-2.bin",b)
            try recheck()
            guard a.count == size && b.count == size else {throw FXError("Cube Baby bank read is incomplete. Captures retained, not verified.")}
            guard let first=a.first,a.contains(where:{$0 != first}) else {throw FXError("Cube Baby bank read is uniform. Captures retained, not verified.")}
            var problems=[String]()
            if a != b {
                var differences=0,firstAddress: Int?
                for i in 0..<size where a[i] != b[i] {differences+=1;if firstAddress==nil{firstAddress=i}}
                problems.append("bank passes differ at "+String(differences)+" bytes; first offset "+String(format:"0x%05x",firstAddress ?? 0))
            }
            if Data(a[0x2100..<0x2114]) != Data(modelInfo) || Data(b[0x2100..<0x2114]) != Data(modelInfo) {
                problems.append("bank slice at 0x2100 differs from the direct model-info response (may be a command-specific overlay)")
            }
            if Data(a[irBase..<irBase+irSize]) != irs || Data(b[irBase..<irBase+irSize]) != irs {
                problems.append("bank IR sectors differ from independent IR reads")
            }
            guard problems.isEmpty else {throw FXError("Cube Baby unverified bank capture: "+problems.joined(separator:"; ")+". Completed reads retained for diagnosis.")}
            files["bank0-1.bin"] = a;files["bank0-2.bin"] = b
        }
        progress("Cube Baby matching reads complete",1)
        return files
    }
}


// Tank Pro (AC792N/WL83) is a separate, read-only SINCO profile.
// Protocol and bounds: unlikelytheorist/mvave-re, MIT, e09e4109bdf192529577d6fa2e14bb1d5dd6f217,
// tank-pro/README.md and tank_pro_tool.py. Live reads demonstrated on 038/040.
// USB 3654:7756 is also used by other models; only the exact live identity admits reads.
enum TankProRead {
    static let command: UInt8 = 0x23
    static let chunk = 0x400
    static let usrPresetOffset = 0x21C000
    enum Region: CaseIterable, Hashable {
        case presets, nam, styleuser, usr, drumuser, drumnote
        var name: String {
            switch self {
            case .presets: return "presets"
            case .nam: return "active-nam"
            case .styleuser: return "styleuser"
            case .usr: return "usr"
            case .drumuser: return "drumuser"
            case .drumnote: return "drumnote"
            }
        }
        var area: UInt8 {
            switch self {
            case .presets: return 4
            case .nam, .usr: return 5
            case .styleuser, .drumuser, .drumnote: return 6
            }
        }
        var base: Int {
            switch self {
            case .usr: return 0x70000000
            case .drumuser: return 0x10000000
            case .drumnote: return 0x20000000
            default: return 0
            }
        }
        var size: Int {
            switch self {
            case .presets: return 120 * 0x184
            case .nam: return 0x4000
            case .styleuser, .drumuser: return 0x20000
            case .usr: return 0x2BB000
            case .drumnote: return 0x300000
            }
        }
    }
    static func knownIdentity(_ id: String) -> Bool {
        id == "TANK PRO_038" || id == "TANK PRO_040"
    }
    static func eligible(_ ports: [DevicePort], _ device: Detected) -> Bool {
        knownIdentity(device.identity) && ports == [device.port]
    }
    static func regions(full: Bool) -> [Region] {
        full ? Region.allCases : [.presets,.nam,.styleuser]
    }
    static func request(_ region: Region, offset: Int, count: Int) throws -> [UInt8] {
        guard (1...chunk).contains(count), offset >= 0, offset <= region.size-count else {
            throw FXError("Tank Pro read exceeds its documented region.")
        }
        let address = region.base + offset
        let a = (0..<4).map { UInt8(truncatingIfNeeded:address >> (8*$0)) }
        let n = (0..<3).map { UInt8(truncatingIfNeeded:count >> (8*$0)) }
        return OTA.frame(command,[region.area]+a+n)
    }
    static func block(_ frame: OTAFrame, _ region: Region, offset: Int, count: Int) throws -> Data {
        guard (1...chunk).contains(count), offset >= 0, offset <= region.size-count,
              frame.command == command, frame.payload.count == 8+count,
              frame.payload[0] == region.area, OTA.le(frame.payload,1,4) == region.base+offset,
              OTA.le(frame.payload,5,3) == count else {
            throw FXError("Tank Pro read response did not match \(region.name) at \(String(format:"0x%X",offset)). No verified backup accepted.")
        }
        return Data(frame.payload.dropFirst(8))
    }
    struct Result {
        let hashesNeeded: Int
        // RAM presets may have unsaved edits; retain both independent views.
        let savedPresetsMatchRAM: Bool?
    }
    static func capture(_ transport: DeviceTransport, _ device: Detected, full: Bool,
                        preserve: (String,Data) throws -> Void,
                        progress: (String,Double)->Void) throws -> Result {
        guard eligible(transport.ports(),device) else {
            throw FXError("Identify exactly one Tank Pro v038/v040 in normal mode. Disconnect other MIDI hardware.")
        }
        let selected = regions(full:full)
        let total = 2 * selected.reduce(0) { $0 + $1.size }
        var done = 0
        var first = [Region:Data]()
        let u = Updater(transport,log:{_ in},progress:{_,_ in})
        func pass(_ index: Int) throws {
            guard eligible(transport.ports(),device) else { throw FXError("Tank Pro connection changed.") }
            let link = try transport.open(device.port); defer { link.close() }
            func recheck() throws {
                guard eligible(transport.ports(),device), try u.identity(link) == device.identity else {
                    throw FXError("Tank Pro identity or MIDI connection changed.")
                }
            }
            try recheck()
            for region in selected {
                var data = Data(); data.reserveCapacity(region.size)
                for offset in stride(from:0,to:region.size,by:chunk) {
                    if offset % 0x4000 == 0 {
                        guard eligible(transport.ports(),device) else { throw FXError("Tank Pro connection changed.") }
                        progress("Tank Pro \(region.name) · pass \(index)/2 · \(offset/1024)/\(region.size/1024) KiB",Double(done)/Double(total))
                    }
                    let n = min(chunk,region.size-offset)
                    let packet = try request(region,offset:offset,count:n)
                    var answer: OTAFrame?
                    for _ in 0..<3 {
                        link.clear()
                        try link.send(packet)
                        let until = ProcessInfo.processInfo.systemUptime+2.0
                        while ProcessInfo.processInfo.systemUptime < until {
                            guard let reply = try link.read(max(0,until-ProcessInfo.processInfo.systemUptime)) else { break }
                            if reply.command == command { answer=reply; break }
                        }
                        if answer != nil { break }
                    }
                    guard let reply = answer else {
                        throw FXError("Tank Pro timed out reading \(region.name) at \(String(format:"0x%X",offset)).")
                    }
                    data.append(try block(reply,region,offset:offset,count:n))
                    done += n
                }
                try preserve("\(region.name)-\(index).bin",data)
                if region == .presets || region == .usr {
                    guard let initial=data.first, data.contains(where:{$0 != initial}) else {
                        throw FXError("Tank Pro \(region.name) was uniformly blank. No verified backup accepted.")
                    }
                }
                if index == 1 { first[region]=data }
                else if first[region] != data {
                    throw FXError("Tank Pro \(region.name) reads differ. Close editors and avoid editing the pedal. Both completed reads retained.")
                }
            }
            try recheck()
        }
        try pass(1); try pass(2)
        var match: Bool?
        if let usr=first[.usr], let ram=first[.presets] {
            match = usr.subdata(in:usrPresetOffset..<usrPresetOffset+ram.count) == ram
        }
        progress("Tank Pro user data: two matching reads",1)
        return Result(hashesNeeded:selected.count*2,savedPresetsMatchRAM:match)
    }
}

// Offline exact-file identification. Never produces a FirmwarePackage or a write permit.
// Stock archive digests only; no proprietary firmware or device serial is distributed.
enum TankProStock {
    static func identity(size: Int, sha256: String) -> String? {
        switch (size,sha256.lowercased()) {
        case (1314452,"fa0fce51d11eba39fad639f45e6c3f9fadc2cf728092b9fbf6d0909dab98f7c1"): return "TANK PRO_036"
        case (1326740,"6776a69fdef4c502d9e4ce415651e648897d1872e27b7556903cb2d7733f92ec"): return "TANK PRO_040"
        default: return nil
        }
    }
}

