import SwiftUI
import AppKit

enum Section: String,CaseIterable,Identifiable {case device="Connection",rig="Live Rig",presets="Presets",recovery="Recovery",images="Firmware Images",logs="Activity";var id:String{rawValue}
    var icon:String{switch self{case .device:return "cable.connector";case .rig:return "slider.horizontal.3";case .presets:return "music.note.list";case .recovery:return "externaldrive.badge.timemachine";case .images:return "doc.badge.gearshape";case .logs:return "list.bullet.rectangle"}}
}
@main struct TankStudioApp:App {
    @StateObject private var model=StudioModel()
    var body: some Scene {
        WindowGroup { StudioView(model:model).frame(minWidth:900,minHeight:620) }
            .commands {
                CommandGroup(replacing:.appTermination) {
                    Button("Quit Tank Studio") {if !model.busy{NSApplication.shared.terminate(nil)}}.keyboardShortcut("q").disabled(model.busy)
                }
            }
    }
}
private func studioBodyFont() -> Font {
    for name in ["UniversNextPro-Regular","UniversNextPro","UniversLTStd","UniversLTStd-55","UniversLTPro-55Roman","Univers"] {
        if NSFont(name:name,size:13) != nil {return .custom(name,size:13,relativeTo:.body)}
    }
    return .body
}
struct StudioView: View {
    @ObservedObject var model:StudioModel
    @State private var section:Section? = .device
    @State private var confirmROM=false
    @State private var confirmBackup=false
    @State private var confirmSave=false
    @State private var confirmLoad=false
    var body:some View {
        NavigationSplitView {
            VStack(alignment:.leading,spacing:0) {
                HStack(spacing:10){Image(nsImage:NSApplication.shared.applicationIconImage).resizable().interpolation(.high).frame(width:44,height:44).accessibilityHidden(true);VStack(alignment:.leading){Text("Tank Studio").font(.title2.bold());Text("M-VAVE Tank Pro").font(.caption).foregroundStyle(.secondary)}}
                    .padding(18)
                List(selection:$section) {
                    ForEach(Section.allCases) { item in
                        HStack(spacing:10) {
                            Image(systemName:item.icon)
                                .frame(width:22,alignment:.center)
                                .accessibilityHidden(true)
                            Text(item.rawValue)
                                .lineLimit(1)
                                .fixedSize(horizontal:true,vertical:false)
                                .layoutPriority(1)
                        }
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .contentShape(Rectangle())
                        .tag(item)
                        .help(item.rawValue)
                        .accessibilityLabel(item.rawValue)
                    }
                }
                .listStyle(.sidebar)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                VStack(alignment:.leading,spacing:6){Label(model.mode,systemImage:model.mode=="Not identified" ? "circle.dotted":"circle.fill").foregroundStyle(model.mode=="Not identified" ? Color.secondary:Color.primary).font(.caption.bold());Text("Native arm64 · v0.6").font(.caption2).foregroundStyle(.secondary)}
                    .padding(18)
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
            .navigationSplitViewColumnWidth(min:220,ideal:250,max:320)
        } detail: {
            VStack(spacing:0){
                HStack{
                    Text(section?.rawValue ?? "Connection").font(.title2.bold())
                    Spacer()
                    if model.busy{ProgressView().controlSize(.small);Text("Working").foregroundStyle(.secondary)}
                    Button("Refresh USB",systemImage:"arrow.clockwise"){model.refreshUSB()}.disabled(model.busy)
                }.padding(20)
                Divider()
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        switch section ?? .device {
                        case .device:devicePage
                        case .rig:rigPage
                        case .presets:presetPage
                        case .recovery:recoveryPage
                        case .images:imagePage
                        case .logs:logPage
                        }
                    }.frame(maxWidth:1050,alignment:.leading).padding(24)
                }
                Divider()
                HStack(alignment:.top,spacing:8) {Image(systemName:model.busy ? "hourglass":"info.circle");Text(model.status).lineLimit(5).textSelection(.enabled);Spacer()}.foregroundStyle(.secondary).font(.caption).padding(12)
            }
        }
        .font(studioBodyFont())
        .tint(.gray)
        .onAppear{model.refreshUSB()}
        .confirmationDialog("Enter stock recovery mode?",isPresented:$confirmROM,titleVisibility:.visible){
            Button("Send Recovery Command",role:.destructive){model.enterROM()}
        } message:{Text("Close other MIDI apps and save edits first. The command requests a reboot into volatile WL83 ROM. No flash write is sent. Stock MIDI entry has been observed; independent power-on recovery is not yet verified.")}
        .confirmationDialog("Read physical NOR?",isPresented:$confirmBackup,titleVisibility:.visible){
            Button("Read Both Passes"){model.physicalBackup()}
        } message:{Text("The administrator helper uploads the reviewed loader to RAM and reads 8 MiB twice. Allow removable-volume access if macOS asks, and ignore disk-initialisation prompts. Keep the pedal connected until the helper stops. NAND and restoration are excluded.")}
        .confirmationDialog("Persist this preset?",isPresented:$confirmSave,titleVisibility:.visible){
            Button("Save Preset",role:.destructive){model.savePreset()}
        } message:{Text("This writes Lumen settings on the pedal. It can overwrite the selected preset.")}
        .confirmationDialog("Load selected preset?",isPresented:$confirmLoad,titleVisibility:.visible){
            Button("Load Preset",role:.destructive){model.loadPreset()}
        } message:{Text("Unsaved rig edits may be lost.")}
    }
    func card<C:View>(_ title:String,@ViewBuilder content:()->C)->some View {
        VStack(alignment:.leading,spacing:14){Text(title).font(.headline);content()}
            .padding(18).frame(maxWidth:.infinity,alignment:.leading)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(.quaternary))
    }
    var devicePage:some View {
        VStack(alignment:.leading,spacing:18){
            card("USB device"){
                HStack(spacing:18){
                    Label("Normal USB  \(model.normal)",systemImage:"cable.connector").font(.callout)
                    Label("WL83 ROM  \(model.rom)",systemImage:"cpu").font(.callout)
                    Spacer()
                    Button("Scan & Identify"){model.scan()}.buttonStyle(.borderedProminent).disabled(model.busy)
                }
                Picker("MIDI entity",selection:$model.selected){
                    Text("Select a port").tag(UInt32(0))
                    ForEach(model.ports){Text($0.name).tag($0.id)}
                }.onChange(of:model.selected){model.invalidate()}.disabled(model.busy)
                Text("Normal 3654:7756 · Recovery 4C4A:2942. A normal-mode identity response is required before device operations.").font(.caption).foregroundStyle(.secondary)
                LabeledContent("Identity",value:model.mode)
                if let info=model.spec {LabeledContent("Firmware",value:info.firmware);LabeledContent("Rig",value:"\(info.slots) slots · \(info.presets) presets · \(info.scenes) scenes")}
            }
            card("Stock user storage"){
                Text("Capture the preset bank, names and global settings twice without rebooting. This is not the physical flash image.").foregroundStyle(.secondary)
                Button("Back Up Stock Presets & Settings",systemImage:"square.and.arrow.down"){model.logicalBackup()}.disabled(model.busy || !model.mode.hasPrefix("TANK PRO_"))
            }
            card("Next steps"){
                Text("For an untouched v040 unit, verify your stock file and RAM loader in Recovery, then make the full NOR backup. For a Lumen device, open Live rig to inspect its current configuration.")
                if !model.mode.hasPrefix("TANK PRO_") {
                    Text("Scan and identify a stock Tank Pro to enable preset backup.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Open Recovery"){section = .recovery}
            }
        }
    }
    var rigPage:some View {
        VStack(alignment:.leading,spacing:18){
            if let snapshot=model.snapshot,model.mode=="Lumen"{
                HStack{
                    Text("Preset \(Int(snapshot.header[2])+1) · Scene \(Int(snapshot.header[4])+1)").font(.headline)
                    if snapshot.header[3] != 0 {Text("Unsaved").font(.caption).foregroundStyle(.orange)}
                    Spacer();Button("Read Live Rig"){model.readRig()}.disabled(model.busy)
                }
                LazyVGrid(columns:[GridItem(.adaptive(minimum:150),spacing:12)],spacing:12){
                    ForEach(snapshot.slots){slot in
                        VStack(alignment:.leading,spacing:10){
                            HStack{Text(String(format:"%02d",slot.id+1)).font(.caption.monospacedDigit()).foregroundStyle(.secondary);Spacer();Text(slot.kind == 0 ? "Empty" : (slot.enabled ? "On" : "Bypassed"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)}
                            Text(slot.name).font(.headline).lineLimit(2)
                            Spacer(minLength:0)
                            HStack{Button("Parameters"){model.readParams(slot)}.disabled(slot.kind==0 || model.busy);Spacer(minLength:2);Button(slot.enabled ? "Bypass":"Enable"){model.bypass(slot)}.disabled(slot.kind==0 || model.busy)}
                                .controlSize(.small)
                        }.padding(13).frame(minHeight:104).frame(maxWidth:.infinity,alignment:.leading)
                            .background(model.selectedSlot==slot.id ? Color.primary.opacity(0.13):Color.secondary.opacity(0.07),in:RoundedRectangle(cornerRadius:10))
                    }
                }
                if let id=model.selectedSlot{
                    card("Slot \(id+1) · Parameters"){
                        if model.params.isEmpty{Text("No parameters loaded.").foregroundStyle(.secondary)}
                        ForEach(model.params){p in
                            HStack{
                                Text(p.label).frame(width:130,alignment:.leading)
                                Slider(value:Binding(get:{model.parameterValues[p.id] ?? Double(p.value)},set:{model.parameterValues[p.id]=$0}),in:Double(p.min)...Double(max(p.min+1,p.max)),step:1)
                                    .accessibilityLabel(Text(p.label))
                                    .accessibilityValue(Text(String(Int(model.parameterValues[p.id] ?? Double(p.value)))))
                                    .disabled(p.max==p.min || model.busy)
                                Text("\(Int(model.parameterValues[p.id] ?? Double(p.value)))").monospacedDigit().frame(width:35)
                                Button("Apply"){model.apply(p)}
                                    .accessibilityLabel(Text("Apply \(p.label)"))
                                    .disabled(model.busy || p.max==p.min)
                            }
                        }
                    }
                }
            }else{card("Connect Lumen"){Text("Scan an already installed Lumen Tank Pro to read the live rig. No demo data is presented as hardware state.");Button("Identify Device"){section = .device}}}
        }
    }
    var presetPage:some View {
        VStack(alignment:.leading,spacing:18){
            if let spec=model.spec,model.mode=="Lumen" {
                card("Preset and scene"){
                    HStack{
                        Picker("Preset",selection:$model.selectedPreset){ForEach(0..<spec.presets,id:\.self){i in Text("\(i+1)").tag(i)}}
                        Button("Load"){confirmLoad=true}
                        Picker("Scene",selection:$model.selectedScene){ForEach(0..<spec.scenes,id:\.self){i in Text("\(i+1)").tag(i)}}
                        Button("Recall"){model.recallScene()}
                    }.disabled(model.busy)
                    HStack{TextField("Optional preset name · max 15 ASCII",text:$model.saveName);Button("Save…"){confirmSave=true}.disabled(model.busy || model.saveName.utf8.count>15 || !model.saveName.utf8.allSatisfy{(32...126).contains($0)})}
                }
                card("Preset catalogue"){
                    Button("Read Preset Names"){model.readPresets()}.disabled(model.busy)
                    ForEach(model.presets){p in
                        Button{model.selectedPreset=p.id}label:{HStack{Text(String(format:"%02d",p.id+1)).monospacedDigit().foregroundStyle(.secondary);Text(p.used ? p.name:"Empty");Spacer();if model.selectedPreset==p.id{Image(systemName:"checkmark.circle.fill").foregroundStyle(Color.primary)}}}.buttonStyle(.plain)
                        Divider()
                    }
                }
            }else{card("Lumen required"){Text("Identify an already installed Lumen device first.")}}
        }
    }
    var recoveryPage:some View {
        VStack(alignment:.leading,spacing:18){
            card("1. Verify recovery inputs"){
                HStack{Image(systemName:model.stockOK ? "checkmark.seal.fill":"doc").foregroundStyle(model.stockOK ? Color.primary:Color.secondary);Text(model.stockFile?.lastPathComponent ?? "Original stock v040 FWSC");Spacer();Button("Choose…"){model.selectStock()}}
                HStack{Image(systemName:model.loaderOK ? "checkmark.seal.fill":"doc").foregroundStyle(model.loaderOK ? Color.primary:Color.secondary);Text(model.loaderFile?.lastPathComponent ?? "Reviewed wl83loader.bin");Spacer();Button("Choose…"){model.selectLoader()}}
            }.disabled(model.busy)
            card("2. Enter WL83 recovery"){
                Text("Stock v040 only. Sends the discovered six-byte SysEx reboot request, then waits for the ROM USB ID. No flash writes.")
                Text("F0 22 24 35 7D F7").font(.system(.body,design:.monospaced)).textSelection(.enabled)
                if !model.stockOK || !model.loaderOK {
                    Text("Choose both verified files above to enable recovery.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if model.mode != "TANK PRO_040" {
                    Text("Identify a Tank Pro running stock v040 before entering recovery.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack{Button("Enter ROM…"){confirmROM=true}.buttonStyle(.borderedProminent).disabled(model.busy || model.mode != "TANK PRO_040" || !model.stockOK || !model.loaderOK);Button("Check USB State"){model.refreshUSB()}.disabled(model.busy)}
            }
            card("3. Read and verify 8 MiB NOR"){
                Text("Requires one 4C4A:2942 device and administrator permission. Two full physical reads, exact byte comparison and SHA-256 manifest. Supports Winbond EF4017 and GigaDevice C84017.")
                HStack{Button("Back Up Physical NOR…"){confirmBackup=true}.buttonStyle(.borderedProminent).disabled(model.busy || model.rom != 1 || model.normal != 0 || !model.stockOK || !model.loaderOK);Button("Verify Backup…"){model.verifyBackup()}.disabled(model.busy)}
                if let f=model.backupFolder{Text(f.lastPathComponent).font(.caption).textSelection(.enabled)}
                if model.backupVerified{Label("Backup verified",systemImage:"checkmark.seal.fill").foregroundStyle(.primary)}
                Text("Keep the full folder private. NAND and firmware restore are not supported. Do not initialise or format the WL83 disk.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    var imagePage:some View {
        VStack(alignment:.leading,spacing:18){
            card("Inspect Tank Pro PRCT"){
                Text("Import a raw Lumen .bin/.prct image. To compare protected areas and sector changes, validate stock v040 first.")
                HStack{Button("Choose Stock Reference…"){model.selectStock()};Button("Inspect Image…"){model.inspectImage()}.buttonStyle(.borderedProminent)}.disabled(model.busy)
                if let f=model.imageFile{Text(f.lastPathComponent).font(.headline)}
                if !model.reportText.isEmpty{Text(model.reportText).font(.system(.callout,design:.monospaced)).textSelection(.enabled)}
            }
            card("WL83 PRCT installation"){
                Text("For GigaDevice C84017 / 8 MiB with byte-exact stock v040 only. Verify the reviewed loader and stock file, then enter WL83 ROM. Installation saves and verifies two fresh NOR backups and computes its own sector plan before writing. A separate live dry run is optional. Choose a new private folder and authorise USB access.")
                HStack{
                    Button("Live Dry Run…"){model.prctRecovery()}.buttonStyle(.borderedProminent).disabled(!model.prctDryRunBlockers.isEmpty)
                    Button("Install PRCT…"){model.prctRecovery(install:true)}.disabled(!PRCTInstaller.hardwareWritesEnabled || !model.prctDryRunBlockers.isEmpty)
                }
                if !model.prctDryRunBlockers.isEmpty {
                    VStack(alignment:.leading,spacing:6) {
                        ForEach(model.prctDryRunBlockers,id:\.self) { reason in
                            Label(reason,systemImage:"info.circle").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if !model.prctPlanText.isEmpty{Text(model.prctPlanText).font(.system(.caption,design:.monospaced)).textSelection(.enabled)}
                if !PRCTInstaller.hardwareWritesEnabled{Label(PRCTInstaller.lockReason,systemImage:"lock.shield").foregroundStyle(.orange)}
                else{Label("Independent ROM recovery required · hardware-tested profile only",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)}
                Text("No bootloader, chip-key, OTP, whole-chip erase, or NAND write. Full readback does not prove that the new firmware boots.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    var logPage:some View {
        card("Session activity"){
            Button("Copy Log"){NSPasteboard.general.clearContents();NSPasteboard.general.setString(model.log.joined(separator:"\n"),forType:.string)}
            Text(model.log.isEmpty ? "No activity yet.":model.log.joined(separator:"\n\n")).font(.system(.callout,design:.monospaced)).textSelection(.enabled)
        }
    }
}
