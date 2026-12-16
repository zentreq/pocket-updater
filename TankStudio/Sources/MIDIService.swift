import Foundation
import CoreMIDI
import IOKit

struct Endpoint: Hashable, Identifiable {
    let source: MIDIEndpointRef, destination: MIDIEndpointRef, name:String
    var id: UInt32 { source }
}
func nameOf(_ ref: MIDIObjectRef, _ key: CFString = kMIDIPropertyDisplayName)->String {
    var s: Unmanaged<CFString>?
    if MIDIObjectGetStringProperty(ref,key,&s)==0,let v=s {return v.takeRetainedValue() as String}
    return ""
}
func usbCount(_ vid:Int,_ pid:Int)->Int {
    guard let matching=IOServiceMatching("IOUSBHostDevice") else{return 0}
    var iterator:io_iterator_t=0
    guard IOServiceGetMatchingServices(kIOMainPortDefault,matching,&iterator)==KERN_SUCCESS else{return 0}
    defer {IOObjectRelease(iterator)}
    var count=0
    while true {
        let o=IOIteratorNext(iterator);if o==0{break}
        defer {IOObjectRelease(o)}
        let v=IORegistryEntryCreateCFProperty(o,"idVendor" as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? NSNumber
        let p=IORegistryEntryCreateCFProperty(o,"idProduct" as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? NSNumber
        if v?.intValue==vid && p?.intValue==pid {count+=1}
    }
    return count
}
func endpoints()->[Endpoint] {
    var out=[Endpoint]()
    for i in 0..<MIDIGetNumberOfDevices() {
        let d=MIDIGetDevice(i);var offline:Int32=0
        if MIDIObjectGetIntegerProperty(d,kMIDIPropertyOffline,&offline)==0 && offline != 0 {continue}
        for j in 0..<MIDIDeviceGetNumberOfEntities(d) {
            let e=MIDIDeviceGetEntity(d,j)
            guard MIDIEntityGetNumberOfSources(e)==1,MIDIEntityGetNumberOfDestinations(e)==1 else{continue}
            let s=MIDIEntityGetSource(e,0),t=MIDIEntityGetDestination(e,0)
            let label=[d,e,s,t].flatMap{[nameOf($0),nameOf($0,kMIDIPropertyName)]}.joined(separator:" ")
            let l=label.lowercased()
            guard s != 0,t != 0, !["iac driver","network","bluetooth"].contains(where:{l.contains($0)}),
                  ["tank pro","tank-pro","usb-midi","usb midi","sinco"].contains(where:{l.contains($0)}) else{continue}
            out.append(Endpoint(source:s,destination:t,name:"\(nameOf(d)) · \(nameOf(e)) · \(nameOf(s))"))
        }
    }
    return out
}
final class MIDILink {
    let endpoint:Endpoint
    private var client:MIDIClientRef=0,input:MIDIPortRef=0,output:MIDIPortRef=0
    private let cond=NSCondition()
    private var splitter=Splitter(), inbox=[[UInt8]](), closed=false
    private var next:UInt8=0
    init(_ ep:Endpoint)throws {
        endpoint=ep
        do {
            try require(MIDIClientCreate("Tank Studio" as CFString,nil,nil,&client)==0,"MIDI client failed.")
            try require(MIDIOutputPortCreate(client,"Tank Studio TX" as CFString,&output)==0,"MIDI output failed.")
            try require(MIDIInputPortCreateWithBlock(client,"Tank Studio RX" as CFString,&input) { [weak self] list,_ in self?.receive(list) }==0,"MIDI input failed.")
            try require(MIDIPortConnectSource(input,ep.source,nil)==0,"MIDI source failed.")
        }catch{close();throw error}
    }
    private func receive(_ list:UnsafePointer<MIDIPacketList>) {
        cond.lock();defer{cond.unlock()}
        guard !closed else{return}
        let delta=MemoryLayout<MIDIPacketList>.offset(of:\.packet)!
        let dataOffset=MemoryLayout<MIDIPacket>.offset(of:\.data)!
        var p=UnsafeRawPointer(list).advanced(by:delta).assumingMemoryBound(to:MIDIPacket.self)
        for _ in 0..<Int(list.pointee.numPackets) {
            let bytes=Array(UnsafeRawBufferPointer(start:UnsafeRawPointer(p).advanced(by:dataOffset),count:Int(p.pointee.length)))
            inbox += splitter.receive(bytes)
            if inbox.count>64 {inbox.removeFirst(inbox.count-64)}
            p=UnsafePointer(MIDIPacketNext(p))
        }
        cond.broadcast()
    }
    func send(_ bytes:[UInt8])throws {
        try require(!bytes.isEmpty && bytes.count<=2048 && endpoints().contains(endpoint),"Selected MIDI device is no longer available.")
        let mem=UnsafeMutableRawPointer.allocate(byteCount:4096,alignment:MemoryLayout<MIDIPacketList>.alignment)
        defer{mem.deallocate()}
        let list=mem.bindMemory(to:MIDIPacketList.self,capacity:1)
        var p=MIDIPacketListInit(list)
        for i in stride(from:0,to:bytes.count,by:240) {
            let a=Array(bytes[i..<min(i+240,bytes.count)])
            // Match Pocket Updater: SDKs differ in the imported pointer optionality.
            let next:UnsafeMutablePointer<MIDIPacket>? = a.withUnsafeBufferPointer { MIDIPacketListAdd(list,4096,p,0,$0.count,$0.baseAddress!) }
            guard let n=next else{throw StudioError.message("MIDI packet too large.")}
            p=n
        }
        try require(MIDISend(output,endpoint.destination,list)==0,"MIDI send failed.")
    }
    private func transact(_ msg:[UInt8], timeout:Double=1.6, match:([UInt8])throws->[UInt8]?)throws->[UInt8] {
        cond.lock();inbox.removeAll();splitter=Splitter();cond.unlock()
        try send(msg)
        cond.lock();defer{cond.unlock()}
        let deadline=Date().addingTimeInterval(timeout)
        while Date()<deadline && !closed {
            while !inbox.isEmpty {if let r=try match(inbox.removeFirst()){return r}}
            if !cond.wait(until:deadline){break}
        }
        throw StudioError.message("No correlated response. Device outcome unknown; reconnect before retrying a change.")
    }
    func stock(_ cmd:UInt8,_ p:[UInt8]=[])throws->[UInt8] {
        try transact(Wire.stock(cmd,p)){Wire.stockReply($0,command:cmd)}
    }
    func lumen(_ op:UInt8,_ args:[UInt8]=[])throws->[UInt8] {
        next=next==127 ? 1:next+1;let id=next
        return try transact(Wire.lumen(op,id:id,args:args)){try Wire.lumenReply($0,op:op,id:id)}
    }
    func stockIdentity()throws->String {Wire.text(try stock(0x11))}
    func region(_ obj:UInt8,_ base:Int,_ size:Int)throws->Data {
        var result=Data();result.reserveCapacity(size)
        for offset in stride(from:0,to:size,by:440) {
            let n=min(440,size-offset), addr=base+offset
            let r=try stock(0x23,[obj]+Wire.le(addr,4)+Wire.le(n,3))
            try require(r.count==n+8 && r[0]==obj && Wire.int(r,1,4)==addr && Wire.int(r,5,3)==n,"Invalid stock region reply.")
            result.append(contentsOf:r.dropFirst(8))
        }
        return result
    }
    func close() {
        cond.lock();if closed{cond.unlock();return};closed=true;cond.broadcast();cond.unlock()
        if input != 0 {MIDIPortDisconnectSource(input,endpoint.source);MIDIPortDispose(input);input=0}
        if output != 0 {MIDIPortDispose(output);output=0}
        if client != 0 {MIDIClientDispose(client);client=0}
    }
    deinit{close()}
}
struct RigSlot:Identifiable,Equatable {let id:Int,kind:Int,subtype:Int,enabled:Bool,values:[UInt8],name:String}
struct RigInfo {let firmware:String,slots:Int,presets:Int,scenes:Int}
struct RigSnapshot {let header:[UInt8],slots:[RigSlot]}
struct Parameter:Identifiable {let id:Int,label:String,min:Int,max:Int,value:Int}
struct Preset:Identifiable {let id:Int,used:Bool,name:String}
enum Rig {
    static func hello(_ l:MIDILink)throws->RigInfo {
        let b=try l.lumen(0)
        try require(b.count>=9 && (1...24).contains(b[1]) && (1...127).contains(b[3]) && [4,8].contains(b[4]),"Unrecognized Lumen HELLO.")
        return RigInfo(firmware:Wire.text(Array(b.dropFirst(8))),slots:Int(b[1]),presets:Int(b[3]),scenes:Int(b[4]))
    }
    static func read(_ l:MIDILink,_ info:RigInfo)throws->RigSnapshot {
        let head=try l.lumen(1);try require(head.count>=16 && head[8]==0,"Rig is busy or header is invalid.")
        var slots=[RigSlot]()
        for i in 0..<info.slots {
            let r=try l.lumen(2,[UInt8(i)])
            // A slot reply has a five-byte header followed by its declared values.
            // Some models return fewer than six values; requiring 11 bytes rejected
            // otherwise valid Lumen replies and prevented device identification.
            let validHeader = r.count >= 5
            let declared = validHeader ? Int(r[4]) : 0
            let validSlot = validHeader && r[0] == UInt8(i) && r[3] <= 1 && declared <= 6 && r.count >= 5 + declared
            let replyHex = r.map { String(format: "%02X", $0) }.joined(separator: " ")
            try require(validSlot, "Invalid slot reply for slot \(i): length=\(r.count), declared values=\(declared), bytes=\(replyHex)")
            var label="Empty"
            if r[1] != 0 {
                let m=try l.lumen(4,[r[1],r[2]])
                try require(m.count>=3 && m[0]==r[1] && m[1]==r[2],"Wrong model reply.")
                label=Wire.text(Array(m.dropFirst(2)))
            }
            slots.append(RigSlot(id:i,kind:Int(r[1]),subtype:Int(r[2]),enabled:r[3]==1,values:Array(r[5..<5+Int(r[4])]),name:label))
        }
        let after=try l.lumen(1)
        try require(head==after,"Rig changed during the read; refresh without touching the pedal.")
        return RigSnapshot(header:head,slots:slots)
    }
    static func parameters(_ l:MIDILink,_ slot:RigSlot)throws->[Parameter] {
        var p=[Parameter]()
        let live=try l.lumen(2,[UInt8(slot.id)])
        try require(live.count>=11 && live[0]==slot.id && live[1]==slot.kind && live[2]==slot.subtype && live[4]==slot.values.count,"Slot changed; refresh.")
        for i in slot.values.indices {
            let m=try l.lumen(3,[UInt8(slot.id),UInt8(i)])
            try require(m.count>=7 && m[0]==slot.id && m[1]==i && m[2]<=m[3] && m[3]<=100 && live[i+5]>=m[2] && live[i+5]<=m[3],"Invalid parameter metadata.")
            p.append(Parameter(id:i,label:Wire.text(Array(m.dropFirst(6))),min:Int(m[2]),max:Int(m[3]),value:Int(live[i+5])))
        }
        return p
    }
}
