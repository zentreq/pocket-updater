// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CoreMIDI
import SwiftUI

struct ProbeEndpoint:Identifiable,Equatable {
    let id:MIDIEndpointRef
    let uniqueID:Int32
    let label:String
    let padOutput:Bool
    let online:Bool
    static func name(_ object:MIDIObjectRef,_ key:CFString)->String {
        var s:Unmanaged<CFString>?
        if object != 0,MIDIObjectGetStringProperty(object,key,&s)==0,let s=s{return s.takeRetainedValue() as String}
        return ""
    }
    static func describe(_ ep:MIDIEndpointRef)->Self {
        var entity:MIDIEntityRef=0,device:MIDIDeviceRef=0
        MIDIEndpointGetEntity(ep,&entity)
        if entity != 0 {MIDIEntityGetDevice(entity,&device)}
        var uid:Int32=0,offline:Int32=0
        let uidOK=MIDIObjectGetIntegerProperty(ep,kMIDIPropertyUniqueID,&uid)==0
        for o in [ep,entity,device] where o != 0 {
            var n:Int32=0
            if MIDIObjectGetIntegerProperty(o,kMIDIPropertyOffline,&n)==0,n != 0 {offline=1}
        }
        let parts=[device,entity,ep].filter{$0 != 0}.flatMap{[name($0,kMIDIPropertyName),name($0,kMIDIPropertyDisplayName)]}
        var seen=Set<String>()
        let label=parts.filter{!$0.isEmpty && seen.insert($0).inserted}.joined(separator:" · ")
        let lower=parts.joined(separator:" ").lowercased()
        let family=["smc-pad","smc pad","starrypad"].contains{lower.contains($0)}
        // An identifiable hardware entity is required. No virtual endpoint or private control port.
        let pad=family && entity != 0 && device != 0 && uidOK && uid != 0 && !lower.contains("private") && !lower.contains("iac driver") && !lower.contains("network")
        return .init(id:ep,uniqueID:uid,label:label.isEmpty ? "Endpoint \(ep)":label,padOutput:pad,online:offline==0)
    }
    static func inventory(source:Bool)->[Self] {
        let n=source ? MIDIGetNumberOfSources():MIDIGetNumberOfDestinations()
        return (0..<n).map{source ? MIDIGetSource($0):MIDIGetDestination($0)}.filter{$0 != 0}.map{describe($0)}
    }
}

private final class ProbeBuffer {
    private let lock=NSLock()
    private var parser=ProbeMIDIParser()
    private var events:[ProbeMessage]=[]
    private var dropped=0
    private let start=ProcessInfo.processInfo.systemUptime
    func receive(_ list:UnsafePointer<MIDIPacketList>) {
        lock.lock();defer{lock.unlock()}
        let listOffset=MemoryLayout<MIDIPacketList>.offset(of:\.packet)!
        let dataOffset=MemoryLayout<MIDIPacket>.offset(of:\.data)!
        var packet=UnsafeRawPointer(list).advanced(by:listOffset).assumingMemoryBound(to:MIDIPacket.self)
        let time=ProcessInfo.processInfo.systemUptime-start
        for _ in 0..<Int(list.pointee.numPackets) {
            let bytes=Array(UnsafeRawBufferPointer(start:UnsafeRawPointer(packet).advanced(by:dataOffset),count:Int(packet.pointee.length)))
            var nextParser=parser
            nextParser.feed(bytes,time:time){m in
                if events.count<2048 {events.append(m)}else{dropped+=1}
            }
            parser=nextParser
            packet=UnsafePointer(MIDIPacketNext(packet))
        }
    }
    func drain()->([ProbeMessage],Int) {
        lock.lock();defer{lock.unlock()}
        let result=(events,dropped);events=[];dropped=0;return result
    }
}

final class HardwareProbe:ObservableObject {
    @Published private(set) var sources:[ProbeEndpoint]=[]
    @Published private(set) var destinations:[ProbeEndpoint]=[]
    @Published var inputID:MIDIEndpointRef=0 {didSet{if oldValue != inputID{stopListening()}}}
    @Published var outputID:MIDIEndpointRef=0 {didSet{if oldValue != outputID{disarm()}}}
    @Published private(set) var listening=false
    @Published private(set) var armed=false
    @Published private(set) var events:[ProbeMessage]=[]
    @Published private(set) var statistics=ProbeStatistics()
    @Published private(set) var dropped=0
    @Published private(set) var observations:[ProbeObservation]=[]
    @Published private(set) var status="Select a MIDI input or output."
    @Published private(set) var activePulse=false
    @Published var deviceLabel=""
    @Published var presetBank=""
    private var client:MIDIClientRef=0,input:MIDIPortRef=0,output:MIDIPortRef=0
    private var connected:ProbeEndpoint?
    private var selectedOutput:ProbeEndpoint?
    private var buffer:ProbeBuffer?
    private var timer:Timer?
    private var pulseTimer:DispatchWorkItem?
    private var pulse:(ProbeEndpoint,ProbeNote)?
    private var lastTest:(ProbeEndpoint,ProbeNote,Bool)?
    private var captureSource:ProbeEndpoint?
    private let start=ProcessInfo.processInfo.systemUptime
    var eligibleOutput:Bool {destinations.contains{$0.id==outputID && $0.online && $0.padOutput}}
    var hasLastTest:Bool {lastTest != nil}
    var canTest:Bool {armed && !activePulse && pulse == nil && selectedOutput?.id==outputID}
    private func check(_ s:OSStatus,_ operation:String)throws {
        if s != 0 {throw ProbeError("\(operation): CoreMIDI \(s)")}
    }
    private func ensureClient()throws {
        if client==0 {try check(MIDIClientCreate("Pocket Updater Hardware Probe" as CFString,nil,nil,&client),"Create probe client")}
    }
    func refresh() {
        stop();sources=ProbeEndpoint.inventory(source:true);destinations=ProbeEndpoint.inventory(source:false)
        inputID=0;outputID=0;status="Inventory refreshed. Select exact endpoints again; no commands sent."
    }
    private func current(_ endpoint:ProbeEndpoint,source:Bool)->Bool {
        ProbeEndpoint.inventory(source:source).contains{$0==endpoint && $0.online}
    }
    func listen() {
        stopListening()
        guard let e=sources.first(where:{$0.id==inputID && $0.online}),current(e,source:true) else{status="Select an online input.";return}
        do {
            try ensureClient()
            let b=ProbeBuffer();buffer=b
            try check(MIDIInputPortCreateWithBlock(client,"Probe listen" as CFString,&input){list,_ in b.receive(list)},"Create input")
            try check(MIDIPortConnectSource(input,e.id,nil),"Connect selected input")
            connected=e;captureSource=e;events=[];statistics=ProbeStatistics();dropped=0;listening=true
            timer=Timer.scheduledTimer(withTimeInterval:0.15,repeats:true){[weak self] _ in self?.drain()}
            status="Listening only to selected input. Arrival times are host callback times."
        }catch{stopListening();status=error.localizedDescription}
    }
    private func drain() {
        guard let b=buffer,let e=connected else{return}
        let (batch,lost)=b.drain()
        dropped+=lost
        var stats=statistics
        for m in batch {stats.add(m)}
        statistics=stats
        events.append(contentsOf:batch)
        if events.count>4096 {dropped+=events.count-4096;events.removeFirst(events.count-4096)}
        if !current(e,source:true) {stopListening();status="Input changed/disconnected. Select it again."}
    }
    func stopListening() {
        timer?.invalidate();timer=nil
        if input != 0 {
            if let e=connected {MIDIPortDisconnectSource(input,e.id)}
            MIDIPortDispose(input);input=0
        }
        buffer=nil;connected=nil;listening=false
    }
    func arm() {
        disarm()
        guard let e=destinations.first(where:{$0.id==outputID && $0.padOutput && $0.online}),current(e,source:false) else{status="Select an identifiable non-private pad hardware output.";return}
        do {
            try ensureClient();try check(MIDIOutputPortCreate(client,"Probe LED output" as CFString,&output),"Create output")
            selectedOutput=e;armed=true
            status="Armed \(e.label). Tests send ordinary MIDI notes; sound or routing may occur."
        }catch{disarm();status=error.localizedDescription}
    }
    private func send(_ bytes:[UInt8],to e:ProbeEndpoint)throws {
        guard output != 0,e.padOutput,current(e,source:false),bytes.count==3 else{throw ProbeError("Output changed; no MIDI sent.")}
        let size=128
        let raw=UnsafeMutableRawPointer.allocate(byteCount:size,alignment:MemoryLayout<MIDIPacketList>.alignment)
        defer{raw.deallocate()}
        let list=raw.bindMemory(to:MIDIPacketList.self,capacity:1)
        let packet=MIDIPacketListInit(list)
        let next=bytes.withUnsafeBufferPointer{MIDIPacketListAdd(list,size,packet,0,$0.count,$0.baseAddress!)}
        guard next != nil else{throw ProbeError("Could not build MIDI packet")}
        try check(MIDISend(output,e.id,list),"Send selected MIDI note")
    }
    func test(channel:Int,note:Int,velocity:Int,realOff:Bool) {
        guard canTest,let e=selectedOutput else{return}
        do {
            let n=try ProbeNote(channel:channel,note:note,velocity:velocity)
            // Track before sending so uncertain delivery still receives targeted cleanup.
            pulse=(e,n);activePulse=true
            try send(n.on,to:e)
            lastTest=(e,n,realOff)
            status="Sent \(n.on.map{String(format:"%02X",$0)}.joined(separator:" ")); observe pad. Release after 1 second."
            let work=DispatchWorkItem{[weak self] in self?.finishPulse(real:realOff)}
            pulseTimer=work;DispatchQueue.main.asyncAfter(deadline:.now()+1,execute:work)
        }catch{let m=error.localizedDescription;disarm();status=m+"; stopped."}
    }
    private func finishPulse(real:Bool) {
        pulseTimer?.cancel();pulseTimer=nil
        guard let (e,n)=pulse else{activePulse=false;return}
        pulse=nil;activePulse=false
        do {
            try send(n.off(real:real),to:e)
            // When testing real Note Off, send the known alternative only after
            // a separate explicit clear; this lets the user observe the result.
            if real {pulse=(e,n);status="Sent real Note Off. Observe whether it cleared, then use Clear / disarm."}
            else {status="Sent Note On velocity zero. Record observed color/brightness/release."}
        }catch{armed=false;status=error.localizedDescription+"; release not confirmed. Check controller/power cycle if needed."}
    }
    func clear() {
        // Only clear the note that this app tested, never the whole 0–127 range.
        if pulse != nil {finishPulse(real:false)}
        else if let (e,n,_)=lastTest,e==selectedOutput,armed {
            do{try send(n.off(real:false),to:e);status="Sent targeted Note On velocity zero."}catch{status=error.localizedDescription}
        }
    }
    func disarm() {
        pulseTimer?.cancel();pulseTimer=nil
        if pulse != nil {finishPulse(real:false)}
        if output != 0 {MIDIPortDispose(output);output=0}
        selectedOutput=nil;armed=false;activePulse=false
    }
    func stop(){stopListening();disarm()}
    func record(_ result:String) {
        guard let (e,n,real)=lastTest,!result.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,observations.count<512 else{return}
        observations.append(.init(time:ProcessInfo.processInfo.systemUptime-start,endpoint:e.label,uniqueID:e.uniqueID,channel:n.channel,note:n.note,velocity:n.velocity,realNoteOff:real,result:String(result.prefix(400))))
        status="Recorded observation locally."
    }
    func export(to url:URL)throws {
        struct Export:Encodable {
            let format:String,device:String,presetBank:String
            let source:String?,sourceUniqueID:Int32?
            let events:[ProbeMessage],statistics:ProbeStatistics,dropped:Int
            let observations:[ProbeObservation]
        }
        let e=Export(format:"pocket-updater-hardware-probe-v1",device:String(deviceLabel.prefix(120)),presetBank:String(presetBank.prefix(120)),source:captureSource?.label,sourceUniqueID:captureSource?.uniqueID,events:events,statistics:statistics,dropped:dropped,observations:observations)
        let encoder=JSONEncoder();encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        try encoder.encode(e).write(to:url,options:.atomic)
        status="Exported local observations; keep endpoint identifiers and captures private."
    }
    func clearCapture() {
        guard !listening,!armed else{return}
        events=[];statistics=ProbeStatistics();dropped=0;observations=[];lastTest=nil;captureSource=nil
    }
    deinit {
        timer?.invalidate();pulseTimer?.cancel()
        if input != 0 {MIDIPortDispose(input)}
        if output != 0 {MIDIPortDispose(output)}
        if client != 0 {MIDIClientDispose(client)}
    }
}
