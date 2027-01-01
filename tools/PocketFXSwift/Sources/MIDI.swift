// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CoreMIDI

private func checkMIDI(_ status: OSStatus,_ action: String) throws { if status != 0 { throw FXError("\(action) (CoreMIDI \(status)).") } }
private func midiName(_ object: MIDIObjectRef) -> String {
    var s: Unmanaged<CFString>?
    if MIDIObjectGetStringProperty(object,kMIDIPropertyDisplayName,&s) == 0, let s = s { return s.takeRetainedValue() as String }
    return "MIDI device \(object)"
}
// DisplayName can hide the actual USB-MIDI cable/endpoint name.
private func midiRawName(_ object: MIDIObjectRef) -> String {
    var s: Unmanaged<CFString>?
    if MIDIObjectGetStringProperty(object,kMIDIPropertyName,&s) == 0, let s = s { return s.takeRetainedValue() as String }
    return ""
}
final class CoreTransport: DeviceTransport {
    private var client: MIDIClientRef = 0
    init() throws { try checkMIDI(MIDIClientCreate("Pocket Updater" as CFString,nil,nil,&client),"Create MIDI client") }
    deinit { MIDIClientDispose(client) }
    func ports() -> [DevicePort] {
        var result = [DevicePort]()
        for i in 0..<MIDIGetNumberOfDevices() {
            let d = MIDIGetDevice(i); var offline: Int32 = 0
            if MIDIObjectGetIntegerProperty(d,kMIDIPropertyOffline,&offline) == 0 && offline != 0 { continue }
            let name = midiName(d), lower = name.lowercased()
            if lower.contains("iac driver") || lower.contains("network") || lower.contains("bluetooth") { continue }
            for j in 0..<MIDIDeviceGetNumberOfEntities(d) {
                let e = MIDIDeviceGetEntity(d,j)
                // Only pair source and destination from the same entity, never unrelated ports.
                guard MIDIEntityGetNumberOfSources(e) == 1, MIDIEntityGetNumberOfDestinations(e) == 1 else { continue }
                let src = MIDIEntityGetSource(e,0), dst = MIDIEntityGetDestination(e,0)
                if src != 0 && dst != 0 {
                    let endpoint=midiName(src), destination=midiName(dst)
                    let entity=midiName(e)+" "+midiRawName(e)
                    let inputNames=endpoint+" "+midiRawName(src)
                    let outputNames=destination+" "+midiRawName(dst)
                    let allNames=name+" "+midiRawName(d)+" "+entity+" "+inputNames+" "+outputNames
                    let padFamily=PadStockRead.padName(allNames)
                    // Same-entity one-to-one pairing remains mandatory. An explicit
                    // private entity name, or matching private IN and OUT names,
                    // is evidence of a service pair; never guess from cable number.
                    let privatePair=padFamily && (entity.lowercased().contains("private") ||
                        (inputNames.lowercased().contains("private") && outputNames.lowercased().contains("private")))
                    let label: String
                    if padFamily {
                        let prefix=privatePair ? "Pad Private" : "Pad MIDI"
                        label="\(prefix) · \(name) · entity \(j+1) · IN \(inputNames) / OUT \(outputNames)"
                    } else { label=name.hasPrefix("MIDI device ") ? endpoint : name }
                    result.append(DevicePort(source:src,destination:dst,name:label))
                }
            }
        }
        // Some SDK USB MIDI interfaces appear only in the global endpoint list.
        // Never pair arbitrary globals: require one known SDK USB device, no
        // normal entity pairs, exactly one global input/output, matching names
        // and a subsequent exact SysEx identity before any write.
        if result.isEmpty,let devices=try? JieliUSBInventory.snapshot(),
           devices.filter({JieliROMRoute.knownNormal.contains($0.id) || JieliROMRoute.romIDs.contains($0.id)}).count==1,
           devices.contains(where:{$0.id==JieliROMRoute.galaxiaSDKUSB && $0.location != 0}),
           MIDIGetNumberOfSources()==1,MIDIGetNumberOfDestinations()==1 {
            let src=MIDIGetSource(0),dst=MIDIGetDestination(0)
            let input=midiName(src),output=midiName(dst)
            let names=[input,output,midiRawName(src),midiRawName(dst)]
            if src != 0,dst != 0,input==output,names.contains(where:{$0.lowercased().contains("galaxia") || $0.lowercased()=="usb composite device"}) {
                result.append(DevicePort(source:src,destination:dst,name:input))
            }
        }
        return result
    }
    // Read-only inventory, for troubleshooting only. Never admits an excluded port.
    func inventory() -> String {
        var lines = ["CoreMIDI inventory: \(MIDIGetNumberOfDevices()) devices, \(MIDIGetNumberOfSources()) global sources, \(MIDIGetNumberOfDestinations()) global destinations."]
        for i in 0..<MIDIGetNumberOfDevices() {
            let d=MIDIGetDevice(i); var offline:Int32=0
            let hasOffline=MIDIObjectGetIntegerProperty(d,kMIDIPropertyOffline,&offline)==0
            let name=midiName(d), lower=name.lowercased()
            let excluded=lower.contains("iac driver") || lower.contains("network") || lower.contains("bluetooth")
            let reason=hasOffline && offline != 0 ? "offline; excluded" : excluded ? "virtual/network/Bluetooth name; excluded" : "inspect entities"
            lines.append("Device: \(name) (raw: \(midiRawName(d))) [\(reason)]")
            for j in 0..<MIDIDeviceGetNumberOfEntities(d) {
                let e=MIDIDeviceGetEntity(d,j)
                let ns=MIDIEntityGetNumberOfSources(e), nd=MIDIEntityGetNumberOfDestinations(e)
                lines.append("  Entity: \(midiName(e)) (raw: \(midiRawName(e))) · \(ns) source(s), \(nd) destination(s)\(ns == 1 && nd == 1 ? "" : " — not a one-to-one pair")")
                for k in 0..<ns { let ep=MIDIEntityGetSource(e,k); lines.append("    IN: \(midiName(ep)) (raw: \(midiRawName(ep))) [\(ep)]") }
                for k in 0..<nd { let ep=MIDIEntityGetDestination(e,k); lines.append("    OUT: \(midiName(ep)) (raw: \(midiRawName(ep))) [\(ep)]") }
            }
        }
        // Also show global endpoints absent from the device/entity enumeration.
        for i in 0..<MIDIGetNumberOfSources() { let ep=MIDIGetSource(i);lines.append("Global IN: \(midiName(ep)) [\(ep)]") }
        for i in 0..<MIDIGetNumberOfDestinations() { let ep=MIDIGetDestination(i);lines.append("Global OUT: \(midiName(ep)) [\(ep)]") }
        return lines.joined(separator:"\n")
    }
    func galaxiaUSBLocation() throws -> UInt32? {
        let devices=try JieliUSBInventory.snapshot()
        // SDK and stereo OTA have distinct USB IDs. A connected HUSH/FM-1
        // shares 4C4A:C755 with stock Galaxia and cannot authenticate it.
        // Never select that shared ID for a Galaxia firmware handoff.
        let known=devices.filter{[JieliROMRoute.galaxiaSDKUSB,JieliROMRoute.stereoOTAUSB].contains($0.id) || JieliROMRoute.romIDs.contains($0.id)}
        guard !known.isEmpty else {return nil}
        guard known.count==1,let match=known.first,
              [JieliROMRoute.galaxiaSDKUSB,JieliROMRoute.stereoOTAUSB].contains(match.id),
              match.location != 0,devices.filter({$0.location==match.location}).count==1 else {
            throw FXError("Ambiguous or unexpected stereo-pedal USB topology.")
        }
        return match.location
    }
    func reopenedAfterUSBHandoff() throws -> DeviceTransport { try CoreTransport() }
    func open(_ port: DevicePort) throws -> DeviceLink { try CoreLink(client:client,port:port) }
    // Read-only Lumen HELLO discrimination, matching Tank Studio's stock-only gate.
    func tankProHasLumenReply(_ link:DeviceLink)throws->Bool {
        guard let core=link as? CoreLink else{throw FXError("Cannot verify stock-only Tank Pro MIDI link.")}
        return try core.probeLumenHello()
    }
}
private final class CoreLink: DeviceLink {
    private var input: MIDIPortRef = 0, output: MIDIPortRef = 0
    private let port: DevicePort
    private let condition = NSCondition()
    private var queue = [OTAFrame](), splitter = SysExSplitter(), closed = false
    private var lumenProbeID: UInt8?
    private var lumenProbeSeen=false
    private var receivedPackets = 0, receivedFrames = 0, rejectedFrames = 0
    private var trace = [String]()
    private func note(_ s: String) { if trace.count == 12 { trace.removeFirst() }; trace.append(s) }
    func diagnostics() -> String {
        condition.lock(); defer { condition.unlock() }
        return "MIDI packets=\(receivedPackets), SysEx=\(receivedFrames), rejected=\(rejectedFrames)" + (trace.isEmpty ? "" : "; recent RX/TX headers: " + trace.joined(separator:" | "))
    }
    init(client: MIDIClientRef,port: DevicePort) throws {
        self.port=port
        do {
            try checkMIDI(MIDIOutputPortCreate(client,"Pocket Updater output" as CFString,&output),"Open MIDI output")
            try checkMIDI(MIDIInputPortCreateWithBlock(client,"Pocket Updater input" as CFString,&input) { [weak self] list,_ in self?.receive(list) },"Open MIDI input")
            try checkMIDI(MIDIPortConnectSource(input,port.source,nil),"Connect MIDI source")
        } catch { close(); throw error }
    }
    private func receive(_ list: UnsafePointer<MIDIPacketList>) {
        condition.lock(); defer { condition.unlock() }
        guard !closed else { return }
        let listOffset = MemoryLayout<MIDIPacketList>.offset(of: \.packet)!
        let dataOffset = MemoryLayout<MIDIPacket>.offset(of: \.data)!
        var packet = UnsafeRawPointer(list).advanced(by:listOffset).assumingMemoryBound(to:MIDIPacket.self)
        for _ in 0..<Int(list.pointee.numPackets) {
            let bytes = Array(UnsafeRawBufferPointer(start:UnsafeRawPointer(packet).advanced(by:dataOffset),count:Int(packet.pointee.length)))
            receivedPackets += 1
            note("RX packet \(bytes.count)B: " + OTA.hex(Array(bytes.prefix(12))))
            for raw in splitter.feed(bytes) {
                receivedFrames += 1
                // Notice even malformed or negative correlated Lumen replies:
                // uncertainty must block the stock software reboot.
                if let id=lumenProbeID,raw.count>=9,
                   Array(raw.prefix(5)) == [0xf0,0x7d,0x4f,0x58,0x78],
                   raw[6]==id,raw[7]==0 {lumenProbeSeen=true}
                if let m = OTA.parse(raw), queue.count < 4096 { queue.append(m); note("RX command 0x" + String(m.command,radix:16) + " payload \(m.payload.count)B") } else { rejectedFrames += 1; note("RX rejected SysEx \(raw.count)B: " + OTA.hex(Array(raw.prefix(12)))) }
            }
            packet = UnsafePointer(MIDIPacketNext(packet))
        }
        condition.broadcast()
    }
    func probeLumenHello()throws->Bool {
        let id=UInt8.random(in:1...127)
        condition.lock()
        lumenProbeID=id;lumenProbeSeen=false
        condition.unlock()
        defer{condition.lock();lumenProbeID=nil;lumenProbeSeen=false;condition.unlock()}
        // Tank Studio Wire.lumen(op:0,id:...), no persistent command.
        try send([0xf0,0x7d,0x4f,0x58,0x38,1,id,0,0xf7])
        condition.lock();defer{condition.unlock()}
        let until=Date().addingTimeInterval(2)
        while !lumenProbeSeen && !closed {
            if !condition.wait(until:until){break}
        }
        if closed{throw FXError("MIDI link closed during Lumen HELLO probe.")}
        return lumenProbeSeen
    }
    func clear() { condition.lock(); queue.removeAll(keepingCapacity:true); splitter=SysExSplitter(); receivedPackets=0;receivedFrames=0;rejectedFrames=0;trace.removeAll(keepingCapacity:true); condition.unlock() }
    func read(_ seconds: TimeInterval) throws -> OTAFrame? {
        condition.lock(); defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(seconds)
        while queue.isEmpty && !closed { if !condition.wait(until:deadline) { break } }
        if closed { throw FXError("MIDI connection closed.") }; return queue.isEmpty ? nil : queue.removeFirst()
    }
    func send(_ bytes: [UInt8]) throws {
        condition.lock(); let isClosed=closed; note("TX \(bytes.count)B: " + OTA.hex(Array(bytes.prefix(12)))); condition.unlock()
        guard !isClosed, !bytes.isEmpty, bytes.count <= 608 else { throw FXError("Invalid MIDI send.") }
        let size = 2048
        let raw = UnsafeMutableRawPointer.allocate(byteCount:size,alignment:MemoryLayout<MIDIPacketList>.alignment)
        defer { raw.deallocate() }; let list = raw.bindMemory(to:MIDIPacketList.self,capacity:1)
        var p = MIDIPacketListInit(list)
        // Split into standard-sized CoreMIDI packets while keeping the SysEx byte stream intact.
        for start in stride(from:0,to:bytes.count,by:240) {
            let chunk = Array(bytes[start..<min(start+240,bytes.count)])
            let next: UnsafeMutablePointer<MIDIPacket>? = chunk.withUnsafeBufferPointer { MIDIPacketListAdd(list,size,p,0,$0.count,$0.baseAddress!) }
            guard let next = next else { throw FXError("Could not construct MIDI packet.") }; p=next
        }
        try checkMIDI(MIDISend(output,port.destination,list),"Send MIDI")
    }
    func close() {
        condition.lock(); if closed { condition.unlock(); return }; closed=true; condition.broadcast(); condition.unlock()
        if input != 0 { MIDIPortDisconnectSource(input,port.source); MIDIPortDispose(input); input=0 }
        if output != 0 { MIDIPortDispose(output); output=0 }
    }
    deinit { close() }
}


