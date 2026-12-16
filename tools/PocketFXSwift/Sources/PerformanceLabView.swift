// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import CoreMIDI

struct PerformanceLabView:View {
    @ObservedObject var lab:PerformanceLab
    let available:Bool
    @State private var mode:PerformanceMode = .animation
    @State private var two=true
    @State private var sourceA:MIDIEndpointRef=0
    @State private var sourceB:MIDIEndpointRef=0
    @State private var outputA:MIDIEndpointRef=0
    @State private var outputB:MIDIEndpointRef=0
    @State private var instrument:MIDIEndpointRef=0
    @State private var channelA=10
    @State private var channelB=10
    @State private var notesA=(36...51).map{String($0)}.joined(separator:",")
    @State private var notesB=(36...51).map{String($0)}.joined(separator:",")
    @State private var velocityA=5
    @State private var velocityB=5
    @State private var pattern:PerformancePattern = .chase
    @State private var interval=0.25
    @State private var clock=0
    @State private var verified=false
    @State private var confirm=false
    @State private var error=""
    private let order=[12,13,14,15,8,9,10,11,4,5,6,7,0,1,2,3]
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            setup
            if mode == .merge {mergeCard}else{mappingCard;sequenceCard}
            actionCard
            if !available{Text("Finish USB or Bluetooth OTA/management activity first.").foregroundColor(.secondary)}
        }.disabled(!available)
        .onAppear{if available{lab.refresh()}}
        .onDisappear{lab.stop()}
        .onChange(of:available){v in if !v{lab.stop()}}
    }
    private var setup:some View {
        Card(title:"Performance Lab",symbol:"music.note.list") {
            Text("Mac-hosted MIDI merge and LED playback. USB and system-connected BLE MIDI when exposed as identifiable hardware endpoints. This does not create direct pad-to-pad Bluetooth connections.").foregroundColor(.secondary)
            Button("Refresh endpoints"){lab.refresh();sourceA=0;sourceB=0;outputA=0;outputB=0;instrument=0;verified=false}.disabled(lab.running)
            Picker("Mode",selection:$mode){ForEach(PerformanceMode.allCases,id:\.self){m in Text(m.rawValue).tag(m)}}.disabled(lab.running)
                .onChange(of:mode){_ in verified=false}
            Toggle("Use two physical pads",isOn:$two).disabled(lab.running).onChange(of:two){_ in verified=false}
            Text("Use Hardware Probe first to confirm the incoming LED note/channel and palette value for each pad. The defaults are candidates, not verified V100 mappings.").font(.caption).foregroundColor(.secondary)
        }
    }
    private func endpoint(_ label:String,_ selected:Binding<MIDIEndpointRef>,_ list:[ProbeEndpoint])->some View {
        Picker(label,selection:selected) {
            Text("Select…").tag(MIDIEndpointRef(0))
            ForEach(list){e in Text(e.label+" · \(e.uniqueID) / \(e.id)").tag(e.id)}
        }.onChange(of:selected.wrappedValue){_ in verified=false}
    }
    private var mergeCard:some View {
        Card(title:"Two pads → one instrument",symbol:"arrow.triangle.merge") {
            VStack(alignment:.leading,spacing:8) {
                endpoint("Pad A input",$sourceA,lab.padSources)
                if two {endpoint("Pad B input",$sourceB,lab.padSources)}
                endpoint("Instrument output",$instrument,lab.instrumentDestinations)
                Picker("Clock and transport",selection:$clock) {
                    Text("Do not forward").tag(0)
                    Text("Pad A only").tag(1)
                    if two {Text("Pad B only").tag(2)}
                }
                Text("Preserves channels, merges notes without premature release when both pads hold the same note, forwards pressure, pitch bend, program and most CC. No SysEx, pedal CC64–69, channel-mode messages or duplicated clock. No LED feedback is sent in this mode.").font(.caption).foregroundColor(.secondary)
            }.disabled(lab.running)
        }
    }
    private var mappingCard:some View {
        Card(title:"Physical pad mappings",symbol:"square.grid.4x3.fill") {
            VStack(alignment:.leading,spacing:10) {
                endpoint("Pad A output",$outputA,lab.padDestinations)
                if mode == .reactive{endpoint("Pad A input",$sourceA,lab.padSources)}
                Stepper("A channel \(channelA)",value:$channelA,in:1...16).onChange(of:channelA){_ in verified=false}
                TextField("A notes PAD1–16",text:$notesA).onChange(of:notesA){_ in verified=false}
                Stepper("A on palette value \(velocityA)",value:$velocityA,in:1...127).onChange(of:velocityA){_ in verified=false}
                if two {
                    Divider()
                    endpoint("Pad B output",$outputB,lab.padDestinations)
                    if mode == .reactive{endpoint("Pad B input",$sourceB,lab.padSources)}
                    Stepper("B channel \(channelB)",value:$channelB,in:1...16).onChange(of:channelB){_ in verified=false}
                    TextField("B notes PAD1–16",text:$notesB).onChange(of:notesB){_ in verified=false}
                    Stepper("B on palette value \(velocityB)",value:$velocityB,in:1...127).onChange(of:velocityB){_ in verified=false}
                }
                Toggle("I verified both the lit value and Note On zero release on the selected pad(s), in the current preset/bank.",isOn:$verified)
                Text("Binary on/off patterns use one observed palette index per pad; no assumed brightness curve. Select a white value if measured. Starting clears the mapped notes and stopping clears them again; previous transient LED states are not restored. Keep external instruments disconnected for LED tests.").font(.caption).foregroundColor(.secondary)
            }.disabled(lab.running)
        }
    }
    private var sequenceCard:some View {
        Card(title:mode == .animation ? "LED sequences":"Reactive feedback",symbol:"sparkles") {
            if mode == .animation {
                Picker("Pattern",selection:$pattern){ForEach(PerformancePattern.allCases,id:\.self){p in Text(p.rawValue).tag(p)}}.disabled(lab.running)
                Stepper("Frame interval \(Int(interval*1000)) ms",value:$interval,in:0.1...2,step:0.05).disabled(lab.running)
            }else{
                Text("A press lights its corresponding mapped pad for up to 200 ms; releases clear it. A brief echo suppression window reduces feedback loops but may suppress rapid repeat strikes. No MIDI merge while this experiment runs.").font(.caption).foregroundColor(.secondary)
            }
            HStack(alignment:.top,spacing:12) {
                panel(0)
                if two{panel(1)}
            }
            Text("Preview shows commanded states, not measured hardware LEDs.").font(.caption).foregroundColor(.secondary)
        }
    }
    private func panel(_ i:Int)->some View {
        VStack(alignment:.leading,spacing:4) {
            Text(i==0 ? "Pad A":"Pad B").font(.headline)
            LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:4),spacing:3){
                ForEach(order,id:\.self){j in
                    let on=lab.preview.indices.contains(i) && lab.preview[i][j]
                    RoundedRectangle(cornerRadius:5).fill(on ? Color.white:Color.gray.opacity(0.35))
                        .frame(height:30).overlay(Text("\(j+1)").font(.caption).foregroundColor(on ? .black:.primary))
                }
            }
        }
    }
    private var actionCard:some View {
        Card(title:"Session",symbol:"play.circle") {
            HStack {
                Button("Start…"){confirm=true}.disabled(lab.running || (mode != .merge && !verified))
                Button("Stop / clear"){lab.stop()}.disabled(!lab.running)
            }
            Text("Received \(lab.received) · sent \(lab.sent)").monospacedDigit()
            Text(lab.status).textSelection(.enabled)
            if !error.isEmpty {Text(error).foregroundColor(.secondary)}
        }.alert("Start selected MIDI session?",isPresented:$confirm){
            Button("Start"){start()}
            Button("Cancel",role:.cancel){}
        }message:{Text("Confirm the physical endpoints and disconnect unwanted MIDI routes. LED tests can trigger sound. No firmware or persistent configuration writes.")}
    }
    private func start() {
        do {
            error=""
            let ins:[MIDIEndpointRef]=mode == .animation ? []:(two ? [sourceA,sourceB]:[sourceA])
            let outs:[MIDIEndpointRef]=mode == .merge ? [instrument]:(two ? [outputA,outputB]:[outputA])
            var maps=[PerformanceMap]()
            if mode != .merge {
                guard verified else{return}
                maps.append(try PerformanceMap(channel:channelA,notes:notesA,velocity:velocityA))
                if two{maps.append(try PerformanceMap(channel:channelB,notes:notesB,velocity:velocityB))}
            }
            lab.start(mode:mode,sourceIDs:ins,outputIDs:outs,maps:maps,pattern:pattern,interval:interval,clockSource:clock==0 || (!two && clock==2) ? nil:clock-1)
        }catch{self.error=error.localizedDescription}
    }
}
