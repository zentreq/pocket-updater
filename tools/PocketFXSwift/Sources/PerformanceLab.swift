// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CoreMIDI
import SwiftUI

enum PerformanceMode:String,CaseIterable {
    case merge="Merge MIDI to one instrument"
    case animation="Synchronized LED sequences"
    case reactive="Reactive pad LED feedback"
}

final class PerformanceLab:ObservableObject {
    @Published private(set) var sources:[ProbeEndpoint]=[]
    @Published private(set) var destinations:[ProbeEndpoint]=[]
    @Published private(set) var running=false
    @Published private(set) var status="Refresh MIDI endpoints."
    @Published private(set) var preview=[[Bool]]()
    @Published private(set) var received=0
    @Published private(set) var sent=0
    private var client:MIDIClientRef=0
    private var output:MIDIPortRef=0
    private var inputs:[(MIDIPortRef,ProbeEndpoint,ProbeBuffer,Int)]=[]
    private var endpoints:[ProbeEndpoint]=[]
    private var maps:[PerformanceMap]=[]
    private var mode:PerformanceMode = .animation
    private var clockSource:Int?
    private var pattern:PerformancePattern = .chase
    private var merge=PerformanceMerge()
    private var timer:Timer?
    private var step=0
    private var nextFrame:Double=0
    private var interval:Double=0.25
    private var touched=Set<Int>()
    private var lit=[[Bool]]()
    private var reactiveUntil=[[Double]]()
    private var echoUntil=[[Double]]()
    private var transportStarted=false
    private var stopping=false
    private func check(_ s:OSStatus,_ operation:String)throws {
        if s != 0 {throw ProbeError("\(operation): CoreMIDI \(s)")}
    }
    private func current(_ e:ProbeEndpoint,source:Bool)->Bool {
        ProbeEndpoint.inventory(source:source).contains{$0==e && $0.online}
    }
    private func device(_ ep:MIDIEndpointRef)->MIDIDeviceRef {
        var entity:MIDIEntityRef=0,d:MIDIDeviceRef=0
        MIDIEndpointGetEntity(ep,&entity)
        if entity != 0 {MIDIEntityGetDevice(entity,&d)}
        return d
    }
    private func physical(_ e:ProbeEndpoint)->Bool {
        let s=e.label.lowercased()
        return e.online && e.uniqueID != 0 && device(e.id) != 0 &&
          !s.contains("private") && !s.contains("iac driver") && !s.contains("network")
    }
    var padSources:[ProbeEndpoint] {sources.filter{$0.padOutput && $0.online}}
    var padDestinations:[ProbeEndpoint] {destinations.filter{$0.padOutput && $0.online}}
    var instrumentDestinations:[ProbeEndpoint] {destinations.filter{physical($0) && !$0.padOutput}}
    func refresh() {
        stop();sources=ProbeEndpoint.inventory(source:true);destinations=ProbeEndpoint.inventory(source:false)
        status="Select exact endpoints. No automatic connections."
    }
    private func select(_ id:MIDIEndpointRef,source:Bool,pad:Bool)throws->ProbeEndpoint {
        let list=source ? sources:destinations
        guard let e=list.first(where:{$0.id==id}),physical(e),(!pad || e.padOutput),current(e,source:source) else {
            throw ProbeError("Endpoint missing, changed, private or not an identifiable hardware port.")
        }
        return e
    }
    func start(mode selectedMode:PerformanceMode,sourceIDs:[MIDIEndpointRef],outputIDs:[MIDIEndpointRef],
               maps selectedMaps:[PerformanceMap],pattern selectedPattern:PerformancePattern,interval selectedInterval:Double,clockSource selectedClock:Int?) {
        guard !running,!stopping else{return}
        do {
            let ins=try sourceIDs.map{try select($0,source:true,pad:true)}
            let outs=try outputIDs.map{try select($0,source:false,pad:selectedMode != .merge)}
            guard Set(ins.map{$0.id}).count==ins.count,Set(outs.map{$0.id}).count==outs.count,
                  Set(ins.map{device($0.id)}).count==ins.count,Set(outs.map{device($0.id)}).count==outs.count else{
                throw ProbeError("Select distinct physical pads, not two ports of the same device.")
            }
            switch selectedMode {
            case .merge:
                guard (1...2).contains(ins.count),outs.count==1,!outs[0].padOutput,
                      !ins.contains(where:{device($0.id)==device(outs[0].id)}) else{throw ProbeError("Choose one or two pads and a separate instrument output.")}
            case .animation:
                guard ins.isEmpty,(1...2).contains(outs.count),selectedMaps.count==outs.count else{throw ProbeError("Choose one or two mapped pad outputs.")}
            case .reactive:
                guard (1...2).contains(ins.count),ins.count==outs.count,selectedMaps.count==outs.count,
                      zip(ins,outs).allSatisfy({device($0.0.id)==device($0.1.id)}) else{throw ProbeError("Pair each input with the output of the same physical pad.")}
            }
            guard selectedInterval.isFinite,(0.1...2).contains(selectedInterval) else{throw ProbeError("Invalid LED interval")}
            mode=selectedMode;endpoints=outs;maps=selectedMaps;pattern=selectedPattern;interval=selectedInterval;clockSource=selectedClock
            received=0;sent=0;step=0;merge=PerformanceMerge();touched=[];transportStarted=false
            lit=outs.map{_ in Array(repeating:false,count:16)}
            reactiveUntil=outs.map{_ in Array(repeating:0.0,count:16)}
            echoUntil=reactiveUntil;preview=lit
            if client==0 {try check(MIDIClientCreate("Pocket Updater Performance" as CFString,nil,nil,&client),"Create performance client")}
            try check(MIDIOutputPortCreate(client,"Performance output" as CFString,&output),"Create output")
            for (i,e) in ins.enumerated() {
                let b=ProbeBuffer();var port:MIDIPortRef=0
                try check(MIDIInputPortCreateWithBlock(client,"Pad \(i+1)" as CFString,&port){list,_ in b.receive(list)},"Create input")
                inputs.append((port,e,b,i))
                try check(MIDIPortConnectSource(port,e.id,nil),"Connect selected pad")
            }
            let now=ProcessInfo.processInfo.systemUptime
            // Start from a known commanded state. This deliberately clears the
            // 16 confirmed mapped addresses on each pad, not all MIDI notes.
            if mode != .merge {
                for i in maps.indices {
                    for j in 0..<16 {
                        touched.insert(i*16+j)
                        echoUntil[i][j]=now+0.15
                        try send(maps[i].message(j,on:false),to:endpoints[i],verify:true)
                    }
                }
            }
            nextFrame=now;running=true
            timer=Timer.scheduledTimer(withTimeInterval:0.01,repeats:true){[weak self] _ in self?.tick()}
            status="Running · \(mode.rawValue). LED appearance is not measured by the Mac."
        }catch{let reason=error.localizedDescription;stop();status=reason}
    }
    private func send(_ bytes:[UInt8],to e:ProbeEndpoint,verify:Bool=false)throws {
        guard output != 0,!bytes.isEmpty,bytes.count<=3,!verify || current(e,source:false) else{throw ProbeError("Output unavailable")}
        let size=128
        let raw=UnsafeMutableRawPointer.allocate(byteCount:size,alignment:MemoryLayout<MIDIPacketList>.alignment)
        defer{raw.deallocate()}
        let list=raw.bindMemory(to:MIDIPacketList.self,capacity:1)
        let packet=MIDIPacketListInit(list)
        _=bytes.withUnsafeBufferPointer{MIDIPacketListAdd(list,size,packet,0,$0.count,$0.baseAddress!)}
        try check(MIDISend(output,e.id,list),"Send MIDI")
        sent+=1
    }
    private func tick() {
        guard running else{return}
        let now=ProcessInfo.processInfo.systemUptime
        do {
            // Validate current endpoints before each drain/frame; no auto reconnect.
            let currentOut=ProbeEndpoint.inventory(source:false).filter{$0.online}
            let currentIn=inputs.isEmpty ? []:ProbeEndpoint.inventory(source:true).filter{$0.online}
            guard endpoints.allSatisfy({currentOut.contains($0)}),inputs.allSatisfy({currentIn.contains($0.1)}) else{throw ProbeError("MIDI endpoint changed/disconnected")}
            var batch=[(ProbeMessage,Int)]()
            for (_,_,b,i) in inputs {
                let (events,dropped)=b.drain()
                guard dropped==0,events.count<=512 else{throw ProbeError("Input overload; stopped to avoid stuck notes")}
                batch.append(contentsOf:events.map{($0,i)})
            }
            // ProbeBuffer clocks start at port creation; do not claim cross-port timestamps
            // are globally synchronized. Preserve per-port ordering, drain in fixed order.
            received+=batch.count
            if mode == .merge {
                for (m,i) in batch {
                    for b in merge.process(m,source:i,clockSource:clockSource) {
                        if b==[0xfa] || b==[0xfb] {transportStarted=true}
                        if b==[0xfc] {transportStarted=false}
                        try send(b,to:endpoints[0])
                    }
                }
            } else if mode == .animation {
                if now>=nextFrame {
                    try apply(pattern.frame(step:step,panels:maps.count),now:now)
                    step=(step+1)%100_000;nextFrame=now+interval
                }
            } else {
                for (m,i) in batch {
                    guard maps.indices.contains(i),let pad=maps[i].index(m.bytes),now>=echoUntil[i][pad] else{continue}
                    // Short, bounded light pulse. Do not feed outgoing LED messages back into MIDI routing.
                    if m.bytes[0]&0xf0==0x90,m.bytes[2]>0 {reactiveUntil[i][pad]=now+0.20}
                    else {reactiveUntil[i][pad]=0}
                }
                if now>=nextFrame {
                    let desired=reactiveUntil.map{$0.map{$0>now}}
                    try apply(desired,now:now);nextFrame=now+0.05
                }
            }
        }catch{let reason=error.localizedDescription;stop();status=reason+" · stopped; inspect instrument and LEDs."}
    }
    private func apply(_ desired:[[Bool]],now:Double)throws {
        for i in maps.indices {
            for j in 0..<16 where desired[i][j] != lit[i][j] {
                touched.insert(i*16+j)
                echoUntil[i][j]=now+0.15
                try send(maps[i].message(j,on:desired[i][j]),to:endpoints[i])
                lit[i][j]=desired[i][j]
            }
        }
        preview=lit
    }
    func stop() {
        guard !stopping else{return}
        stopping=true;timer?.invalidate();timer=nil;running=false
        var failed=false
        if output != 0 {
            if mode == .merge,let e=endpoints.first {
                let releases=merge.release()
                for b in releases {do{try send(b,to:e,verify:true)}catch{failed=true}}
                if transportStarted {do{try send([0xfc],to:e,verify:true)}catch{failed=true}}
            } else {
                for k in touched.sorted() where maps.indices.contains(k/16) && endpoints.indices.contains(k/16) {
                    do{try send(maps[k/16].message(k%16,on:false),to:endpoints[k/16],verify:true)}catch{failed=true}
                }
            }
        }
        for (port,e,_,_) in inputs {MIDIPortDisconnectSource(port,e.id);MIDIPortDispose(port)}
        inputs=[];if output != 0 {MIDIPortDispose(output);output=0}
        endpoints=[];maps=[];lit=[];preview=[];touched=[];transportStarted=false;stopping=false
        status=failed ? "Stopped; some targeted releases could not be sent. Check hardware." : "Stopped. Targeted note/LED releases sent where required."
    }
    deinit {
        timer?.invalidate()
        for (p,_,_,_) in inputs {MIDIPortDispose(p)}
        if output != 0 {MIDIPortDispose(output)}
        if client != 0 {MIDIClientDispose(client)}
    }
}
