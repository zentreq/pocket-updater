// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AppKit

struct PadSettingsView: View {
    @ObservedObject var model:Model
    @State private var document:PadSettingsDocument?
    @State private var original:PadSettingsDocument?
    @State private var origin:Detected?
    @State private var verified=false
    @State private var profile=0
    @State private var group=2
    @State private var message="Read one supported connected mini pad or open a saved .spp / .spm preset."
    @State private var confirm=false
    @State private var bulkColor:Color = .white
    @State private var bulkScope=1
    private var canApply:Bool {
        guard !model.busy, verified,let a=original,let b=document,origin==model.detected,
              let changes=try? b.changes(from:a) else{return false}
        return !changes.isEmpty
    }
    var body:some View {
        Card(title:"Mini-pad settings",symbol:"slider.horizontal.3") {
            Text("Edit .spp (Pocket) or .spm (Donner) preset files offline. Pocket V100 exports are supported for RGB editing; live USB writes remain restricted to reviewed older firmware layouts. No firmware erase or update command.").foregroundColor(.secondary)
            if model.detected?.identity == "SMC-PAD Pocket_100" {
                Text("V100: open a saved preset to edit its colours. Live LED and performance Bluetooth settings require a verified V100 configuration protocol; no settings commands are sent.").font(.caption).foregroundColor(.secondary)
            }
            HStack {
                Button("Read connected pad"){readDevice()}.disabled(model.busy || model.detected.flatMap{PadPresetLayout.forIdentity($0.identity)} == nil)
                Button("Open preset…"){openPreset(false)}.disabled(model.busy)
            }
            Text(message).textSelection(.enabled)
            if let d=document {
                Text(d.layout.rawValue+" · "+String(d.count)+" profile(s)").font(.headline)
                HStack {
                    Picker("Profile",selection:$profile){ForEach(0..<d.count,id:\.self){Text(String($0+1)).tag($0)}}
                    Picker("Record group",selection:$group){ForEach(0..<7,id:\.self){Text($0==2 ? "3 (default notes 36–51)" : $0==3 ? "4 (default notes 52–67)" : String($0+1)).tag($0)}}
                }
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:8),count:4),spacing:8) {
                    ForEach(0..<16,id:\.self){i in
                        VStack {
                            ColorPicker("",selection:colorBinding(group*16+i),supportsOpacity:false).labelsHidden()
                            Text("Record "+String(group*16+i+1)).font(.caption)
                            Text("Note "+String(d.note(profile:profile,record:group*16+i))).font(.caption)
                        }.padding(6).frame(maxWidth:.infinity).background(Color.primary.opacity(0.06)).cornerRadius(6)
                    }
                }
                VStack(alignment:.leading,spacing:8) {
                    Text("Set all LEDs to one colour").font(.headline)
                    ColorPicker("Colour",selection:$bulkColor,supportsOpacity:false)
                    Picker("Scope",selection:$bulkScope) {
                        Text("Displayed 16 records").tag(0)
                        Text("Entire selected preset (112 records)").tag(1)
                        Text("All loaded presets (\(d.count*112) records)").tag(2)
                    }
                    Button("Set colour"){setBulkColor()}.buttonStyle(.borderedProminent)
                    Text("Changes the loaded preset only. Apply to hardware requires verified live write support.").font(.caption).foregroundColor(.secondary)
                }
                HStack {
                    Button("All 16 white"){setGroup([255,255,255])}
                    Button("All 112 white"){setWholeProfile([255,255,255])}
                    Button("Import RGB…"){openPreset(true)}
                    Button("Export profile…"){exportProfile()}
                    if d.count == 4 {Button("Export all presets…"){exportBank()}}
                }
                Button("Apply RGB to connected pad…"){confirm=true}.buttonStyle(.borderedProminent).disabled(!canApply)
                Text(verified ? "Settings matched the device's CPU-view user partition on read. Apply rechecks and saves an untouched backup first." : "Offline or unverified settings: export/edit available, live writes disabled. Initialize with vendor editor if the user partition is blank.").font(.caption).foregroundColor(.secondary)
            }
            Divider()
            PadAnimationPreview()
        }.disabled(model.busy).alert("Save original settings and apply RGB?",isPresented:$confirm){
            Button("Cancel",role:.cancel){}
            Button("Save backup and apply"){apply()}
        } message:{Text("Close vendor editors. The first implementation writes only region 5 RGB fields, stops at the first missing acknowledgement, and compares final logical and CPU-view bytes. Hardware behavior is not yet verified.")}
    }
    private func colorBinding(_ record:Int)->Binding<Color> {
        Binding(get:{
            let rgb=document?.rgb(profile:profile,record:record) ?? [0,0,0]
            return Color(red:Double(rgb[0])/255,green:Double(rgb[1])/255,blue:Double(rgb[2])/255)
        },set:{c in
            guard let rgb=NSColor(c).usingColorSpace(.deviceRGB) else{return}
            let values=[rgb.redComponent,rgb.greenComponent,rgb.blueComponent].map{UInt8(max(0,min(255,Int(($0*255).rounded()))))}
            if var d=document {try? d.setRGB(values,profile:profile,record:record);document=d}
        })
    }
    private func setBulkColor() {
        guard var d=document,let c=NSColor(bulkColor).usingColorSpace(.deviceRGB) else{return}
        let rgb=[c.redComponent,c.greenComponent,c.blueComponent].map{UInt8(max(0,min(255,Int(($0*255).rounded()))))}
        do {
            switch bulkScope {
            case 0:
                for i in 0..<16 {try d.setRGB(rgb,profile:profile,record:group*16+i)}
                message="Set 16 RGB records."
            case 1:
                try d.setProfileRGB(rgb,profile:profile);message="Set 112 RGB records in selected preset."
            case 2:
                try d.setAllRGB(rgb);message="Set \(d.count*112) RGB records in all loaded presets."
            default: return
            }
            document=d;message += " Other bytes preserved; no device write."
        } catch {message=error.localizedDescription}
    }
    private func exportBank() {
        guard let d=document,d.count==4 else{return}
        let p=NSSavePanel();p.nameFieldStringValue="Pad-four-presets.bin"
        guard p.runModal() == .OK,let url=p.url else{return}
        do {try Data(d.bytes).write(to:url,options:.atomic);message="Four-preset raw bank exported for Pocket Updater; not a vendor single-preset file."}
        catch {message=error.localizedDescription}
    }
    private func setGroup(_ rgb:[UInt8]) {
        guard var d=document else{return}
        for i in 0..<16{try? d.setRGB(rgb,profile:profile,record:group*16+i)}
        document=d
    }
    private func setWholeProfile(_ rgb:[UInt8]) {
        guard var d=document else{return}
        do {
            try d.setProfileRGB(rgb,profile:profile);document=d
            message="Edited all 112 RGB records in profile \(profile+1). Other bytes preserved; no device write."
        } catch {message=error.localizedDescription}
    }
    private func openPreset(_ colorsOnly:Bool) {
        let p=NSOpenPanel();p.canChooseDirectories=false;p.allowsMultipleSelection=false
        guard p.runModal() == .OK,let url=p.url else{return}
        do {
            let attr=try FileManager.default.attributesOfItem(atPath:url.path)
            guard (attr[.size] as? NSNumber)?.intValue ?? 0 <= 18892 else{throw FXError("Preset file too large")}
            let d=try PadSettingsDocument.open(Data(contentsOf:url))
            if colorsOnly {
                guard var current=document else{return}
                try current.importColors(d,profile:profile);document=current;message="Imported RGB only; other bytes preserved."
            } else {profile=0;document=d;original=nil;origin=nil;verified=false;message="Opened offline preset. Export changes or read device before applying RGB."}
        }catch{message=error.localizedDescription}
    }
    private func exportProfile(){
        guard let d=document else{return}
        let p=NSSavePanel();p.nameFieldStringValue="Pad-profile-"+String(profile+1)+"."+d.layout.fileExtension
        guard p.runModal() == .OK,let url=p.url else{return}
        do {try d.profile(profile).write(to:url,options:.atomic);message="Profile exported; no device write."}catch{message=error.localizedDescription}
    }
    private func readDevice(){
        guard !model.busy,let selected=model.detected else{return}
        verified=false;origin=nil;original=nil
        model.busy=true;model.flashing=true;AppDelegate.updating=true;model.status="Reading mini-pad logical settings…"
        DispatchQueue.global(qos:.userInitiated).async {
            let r=Result{try PadSettingsUSB.readConnected(CoreTransport(),selected)}
            DispatchQueue.main.async{
                switch r {
                case .success(let pair):
                    profile=0;document=pair.0;original=pair.0;origin=selected;verified=pair.1
                    message=pair.1 ? "Read and matched all four profiles." : "Read four logical profiles; CPU-view differs. Live writes disabled."
                case .failure(let e):message=e.localizedDescription
                }
                model.status=message;model.log += "\nPad settings: "+message+"\n";model.busy=false;model.flashing=false;AppDelegate.updating=false
            }
        }
    }
    private func apply(){
        guard canApply,let a=original,let b=document,let selected=origin else{return}
        let p=NSSavePanel();p.nameFieldStringValue="Original-pad-settings.bin"
        guard p.runModal() == .OK,let url=p.url else{return}
        do {try Data(a.bytes).write(to:url,options:.withoutOverwriting);guard try Data(contentsOf:url)==Data(a.bytes) else{throw FXError("Backup file verification failed")}}
        catch{message=error.localizedDescription;return}
        model.busy=true;model.flashing=true;AppDelegate.updating=true;model.status="Applying changed RGB fields…";model.fraction=0
        DispatchQueue.global(qos:.userInitiated).async{
            let r=Result{try PadSettingsUSB.apply(CoreTransport(),selected,original:a,edited:b,progress:{p in DispatchQueue.main.async{model.fraction=p}})}
            DispatchQueue.main.async{
                switch r {
                case .success(let d):document=d;original=d;message="RGB applied and logical/CPU-view readback matched. Persistence after power cycle not yet checked."
                case .failure(let e):verified=false;message="Stopped: "+e.localizedDescription+" Read device again; the saved original settings are retained."
                }
                model.status=message;model.log += "\nPad settings: "+message+"\n";model.busy=false;model.flashing=false;AppDelegate.updating=false;model.fraction=nil
            }
        }
    }
}


// Local animation lab. This never sends LED, firmware or script commands.
private struct PadAnimationPreview:View {
    @State private var pattern:PadLEDPattern = .wave
    @State private var color:Color = .white
    @State private var interval:Double = 0.25
    @State private var running=false
    @State private var start=Date()
    @State private var message=""
    private let order=[12,13,14,15,8,9,10,11,4,5,6,7,0,1,2,3]
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Text("LED animation lab").font(.headline)
            Text("Preview monochrome or coloured patterns on a virtual 4 × 4 pad. Offline only; not a device script or live LED output.").foregroundColor(.secondary)
            HStack {
                Picker("Pattern",selection:$pattern){ForEach(PadLEDPattern.allCases,id:\.self){Text($0.rawValue).tag($0)}}
                ColorPicker("Colour",selection:$color,supportsOpacity:false)
            }
            HStack {
                Text("Step")
                Slider(value:$interval,in:0.2...1.0,step:0.05)
                Text("\(Int(interval*1000)) ms").monospacedDigit()
            }
            if running {
                TimelineView(.periodic(from:start,by:0.05)){ context in
                    preview(frame:Int(max(0,context.date.timeIntervalSince(start))/interval))
                }
            } else {preview(frame:0)}
            HStack {
                Button(running ? "Stop preview" : "Play preview"){start=Date();running.toggle()}
                Button("Export animation JSON…"){exportAnimation()}
            }
            if !message.isEmpty {Text(message).font(.caption).textSelection(.enabled)}
            Text("JSON describes timed RGB frames in PAD1–PAD16 order. It is not a vendor SPY1 script. Hardware playback needs a verified scripting or volatile LED protocol.").font(.caption).foregroundColor(.secondary)
        }.onDisappear {running=false}
    }
    private func preview(frame:Int)->some View {
        let levels=pattern.levels(frame:frame)
        return LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:6),count:4),spacing:6) {
            ForEach(order,id:\.self){ i in
                ZStack {
                    RoundedRectangle(cornerRadius:8).fill(Color.black.opacity(0.9))
                    RoundedRectangle(cornerRadius:8).fill(color.opacity(Double(levels[i])/255))
                    Text(String(i+1)).font(.caption2).foregroundColor(levels[i]>140 ? .black : .white)
                }.aspectRatio(1,contentMode:.fit)
            }
        }.frame(maxWidth:260).padding(10).background(Color.gray.opacity(0.15)).cornerRadius(12)
    }
    private func exportAnimation() {
        guard let c=NSColor(color).usingColorSpace(.deviceRGB) else{return}
        let rgb=[c.redComponent,c.greenComponent,c.blueComponent].map{UInt8(max(0,min(255,Int(($0*255).rounded()))))}
        do {
            let frames=try pattern.rgbFrames(color:rgb)
            let json:[String:Any]=["format":"pocket-updater-led-animation-v1","pattern":pattern.rawValue,"stepMilliseconds":Int((interval*1000).rounded()),"padOrder":"PAD1 bottom left to PAD16 top right, row-major bottom-up","frames":frames.map{$0.map{$0.map{Int($0)}}}]
            let bytes=try JSONSerialization.data(withJSONObject:json,options:[.prettyPrinted,.sortedKeys])
            let p=NSSavePanel();p.nameFieldStringValue="Pocket-"+pattern.rawValue.replacingOccurrences(of:" ",with:"-")+".json"
            guard p.runModal() == .OK,let url=p.url else{return}
            try bytes.write(to:url,options:.atomic);message="Exported local animation frames. No hardware commands sent."
        } catch {message=error.localizedDescription}
    }
}
