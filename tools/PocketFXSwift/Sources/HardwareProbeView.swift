// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AppKit
import CoreMIDI
import UniformTypeIdentifiers

struct HardwareProbeView:View {
    @ObservedObject var probe:HardwareProbe
    let available:Bool
    @State private var channel=10
    @State private var note=36
    @State private var velocity=5
    @State private var realOff=false
    @State private var result=""
    @State private var confirm=false
    @State private var exportError=""
    private let padOrder=[12,13,14,15,8,9,10,11,4,5,6,7,0,1,2,3]
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            inventoryCard
            inputCard
            ledCard
            captureCard
            Text(probe.status).textSelection(.enabled)
            if !available {Text("Finish USB or Bluetooth management/OTA activity before using the probe.").foregroundColor(.secondary)}
        }.disabled(!available)
        .onAppear{if available{probe.refresh()}}
        .onDisappear{probe.stop()}
        .onChange(of:available){v in if !v{probe.stop()}}
    }
    private var inventoryCard:some View {
        Card(title:"Hardware Probe",symbol:"waveform.path.ecg") {
            Text("Independent CoreMIDI diagnostics. USB or system-connected BLE MIDI when exposed by macOS. No SysEx transmissions, firmware commands or persistent settings writes. Close other MIDI apps and disconnect external instruments before LED tests.").foregroundColor(.secondary)
            Button("Refresh MIDI endpoints"){probe.refresh()}
            Text("\(probe.sources.count) input(s) · \(probe.destinations.count) output(s)").font(.caption)
            Picker("Input",selection:$probe.inputID){
                Text("Select…").tag(MIDIEndpointRef(0))
                ForEach(probe.sources){e in Text(endpointLabel(e)).tag(e.id)}
            }.disabled(probe.listening)
            Picker("Output",selection:$probe.outputID){
                Text("Select…").tag(MIDIEndpointRef(0))
                ForEach(probe.destinations){e in Text(endpointLabel(e)+(e.padOutput ? "" : " · no LED send")).tag(e.id)}
            }.disabled(probe.armed)
            Text("Outputs must be identifiable SMC-PAD/Starrypad hardware entities, not private or virtual ports. Same names may identify different units: connect one pad at a time.").font(.caption).foregroundColor(.secondary)
        }
    }
    private func endpointLabel(_ e:ProbeEndpoint)->String {
        e.label+" · ID \(e.uniqueID) / ref \(e.id)"+(e.online ? "" : " · offline")
    }
    private var inputCard:some View {
        Card(title:"MIDI input monitor",symbol:"arrow.down.circle") {
            HStack {
                Button("Listen"){probe.listen()}.disabled(probe.listening || probe.inputID==0)
                Button("Stop listening"){probe.stopListening()}.disabled(!probe.listening)
            }
            Text("Press pads softly and firmly, hold for aftertouch, change banks; on MIXER turn knobs, move faders and test DAW/User modes. Input-only; no routing. SysEx payloads omitted.").font(.caption).foregroundColor(.secondary)
            Text("Retained events: \(probe.events.count) · omitted/evicted: \(probe.dropped)").monospacedDigit()
            ScrollView {
                VStack(alignment:.leading,spacing:3){
                    ForEach(probe.statistics.counts.keys.sorted(),id:\.self){k in
                        Text("\(k): \(probe.statistics.counts[k] ?? 0)")
                    }
                    ForEach(probe.statistics.noteRanges.keys.sorted().prefix(32).map{$0},id:\.self){k in
                        if let r=probe.statistics.noteRanges[k] {Text("\(k): velocity \(r.min)–\(r.max), strikes \(r.count)")}
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).font(.system(size:11,design:.monospaced))
            }.frame(maxHeight:150)
            ScrollView {
                Text(eventText).font(.system(size:11,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
            }.frame(maxHeight:180)
        }
    }
    private var eventText:String {
        probe.events.suffix(80).map{m in
            String(format:"%.3f",m.time)+" · "+m.kind+" · "+m.hex+(m.sysexBytes.map{" · \($0) bytes"} ?? "")
        }.joined(separator:"\n")
    }
    private var ledCard:some View {
        Card(title:"LED feedback / palette probe",symbol:"square.grid.4x3.fill") {
            Text("Manually measure Note On feedback. Velocity may select a palette rather than brightness. The Pocket manual does not define Led=255. This probe does not modify that field.").foregroundColor(.secondary)
            HStack {
                Button("Arm selected pad output…"){confirm=true}.disabled(probe.armed || !probe.eligibleOutput)
                Button("Disarm / clear"){probe.disarm()}.disabled(!probe.armed)
            }
            Stepper("MIDI channel \(channel)",value:$channel,in:1...16)
            Stepper("MIDI note \(note)",value:$note,in:0...127)
            Stepper("Velocity / palette index \(velocity)",value:$velocity,in:1...127)
            Toggle("Test real Note Off (instead of Note On zero)",isOn:$realOff)
            HStack {
                Button("Test selected note"){test(note)}.disabled(!probe.canTest)
                Button("Clear last tested note"){probe.clear()}.disabled(!probe.armed || !probe.hasLastTest)
                Button("Next palette value"){velocity=min(127,velocity+1)}.disabled(probe.activePulse || velocity==127)
            }
            Text("Pocket candidate grid · notes 36–51; manual confirms physical order, not actual note map. Click one cell to send a one-second test, then release.").font(.caption).foregroundColor(.secondary)
            LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:4),spacing:6){
                ForEach(padOrder,id:\.self){i in
                    Button{note=36+i;test(note)}label:{
                        VStack{Text("PAD \(i+1)");Text("Note \(36+i)").font(.caption)}
                            .frame(maxWidth:.infinity,minHeight:44)
                    }.disabled(!probe.canTest)
                }
            }
            TextField("Observed color, brightness, release behavior…",text:$result)
            Button("Record observation"){probe.record(result);result=""}.disabled(!probe.hasLastTest || result.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            Text("A successful send is not LED confirmation. Note Off may be ignored; clear/disarm sends Note On zero to the tested note. If disconnected, cleanup cannot be guaranteed.").font(.caption).foregroundColor(.secondary)
        }.alert("Arm MIDI output?",isPresented:$confirm){
            Button("Arm"){probe.arm()}
            Button("Cancel",role:.cancel){}
        }message:{Text("Confirm the selected endpoint is your isolated physical pad, not a synth, routed DAW or private management port. Ordinary MIDI notes may trigger sound. No settings writes.")}
    }
    private func test(_ n:Int){probe.test(channel:channel,note:n,velocity:velocity,realOff:realOff)}
    private var captureCard:some View {
        Card(title:"Research capture",symbol:"doc.on.doc") {
            TextField("Physical device / firmware",text:$probe.deviceLabel)
            TextField("Preset and bank / USB or BLE",text:$probe.presetBank)
            Text("\(probe.observations.count) manual LED observations")
            HStack {
                Button("Export JSON…"){export()}
                Button("Clear capture"){probe.clearCapture()}.disabled(probe.listening || probe.armed)
            }
            if !exportError.isEmpty {Text(exportError).textSelection(.enabled)}
            Text("Local export only. Endpoint IDs, labels and MIDI activity may be private. No automatic upload.").font(.caption).foregroundColor(.secondary)
        }
    }
    private func export() {
        let p=NSSavePanel();p.allowedContentTypes=[.json];p.nameFieldStringValue="hardware-probe.json"
        guard p.runModal() == .OK,let url=p.url else{return}
        do{try probe.export(to:url);exportError=""}catch{exportError=error.localizedDescription}
    }
}
