import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum Page: String, CaseIterable {
    case devices = "USB devices", trace = "DFU trace lab", bulk = "Bulk trace lab", firmware = "Firmware library", backups = "Backup verification", preflight = "Update preflight", log = "Session log"
    var icon: String {
        switch self { case .devices:return "cable.connector"; case .trace:return "waveform"; case .bulk:return "arrow.left.arrow.right"; case .firmware:return "shippingbox"; case .backups:return "externaldrive"; case .preflight:return "checklist"; case .log:return "doc.text" }
    }
}

final class Workspace: ObservableObject {
    @Published var firmware: [Firmware] = []
    @Published var selectedID: String?
    @Published var comparisonID: String = ""
    @Published var usb: USBReport?
    @Published var trace: DFUTraceReport?
    @Published var bulkTrace: BulkTraceReport?
    @Published var busy = false
    @Published var target: Pedal = .velrix
    @Published var flash: Int = 0
    @Published var sram: Int = 0
    @Published var backups: [URL] = []
    @Published var backupReport: BackupReport?
    @Published var entries: [String] = []
    @Published var error: String?
    var selected: Firmware? { firmware.first { $0.id == selectedID } }
    var comparison: Firmware? { firmware.first { $0.id == comparisonID } }
    var plan: Preflight { Preflight(target: target,candidate:selected,flash:flash == 0 ? nil : flash,sram:sram == 0 ? nil : sram,backup:backupReport) }
    func log(_ msg: String) { entries.append("[\(ISO8601DateFormatter().string(from:Date()))] " + msg) }
    func fail(_ msg: String) { error=msg; log("ERROR: "+msg) }
    func pick(multiple: Bool, suffix: String? = nil) -> [URL] {
        let p = NSOpenPanel(); p.allowsMultipleSelection=multiple; p.canChooseDirectories=false
        if let s = suffix, let t = UTType(filenameExtension:s) { p.allowedContentTypes=[t] }
        return p.runModal() == .OK ? p.urls : []
    }
    func save(_ data: Data, suggested: String) {
        let p=NSSavePanel(); p.nameFieldStringValue=suggested; p.canCreateDirectories=true
        guard p.runModal() == .OK, let url=p.url else { return }
        do { try data.write(to:url,options:.atomic); log("Exported " + url.lastPathComponent) }
        catch { fail(error.localizedDescription) }
    }
    func saveJSON<T: Encodable>(_ value:T, _ suggested:String) {
        do { save(try pretty(value),suggested:suggested) } catch { fail(error.localizedDescription) }
    }
    func importFirmware() {
        let urls=pick(multiple:true); guard !urls.isEmpty else { return }
        busy=true
        DispatchQueue.global(qos:.userInitiated).async {
            let results = urls.map { url -> Result<Firmware,Error> in Result { try Firmware.parse(url:url) } }
            DispatchQueue.main.async {
                for (idx,result) in results.enumerated() {
                    switch result {
                    case .success(let f):
                        if !self.firmware.contains(where:{$0.id==f.id}) { self.firmware.append(f) }
                        self.selectedID=f.id
                        self.log("Verified \(f.info.file): \(f.info.model) \(f.info.version), SHA-256 \(f.id)")
                    case .failure(let e): self.fail(urls[idx].lastPathComponent+": "+e.localizedDescription)
                    }
                }
                self.backupReport=nil
                self.busy=false
            }
        }
    }
    func scan(dfu:Bool) {
        busy=true
        DispatchQueue.global(qos:.utility).async {
            let res=Result { try USBProbe.scan(includeDFU:dfu) }
            DispatchQueue.main.async {
                switch res {
                case .success(let report): self.usb=report; self.log("USB inventory: \(report.devices.count) devices, \(report.midiInputs.count) MIDI inputs, \(report.midiOutputs.count) outputs.")
                case .failure(let e): self.usb=nil; self.fail(e.localizedDescription)
                }
                self.busy=false
            }
        }
    }
    func importTrace() {
        guard let u=pick(multiple:false,suffix:"json").first else { return }
        busy=true
        DispatchQueue.global(qos:.utility).async {
            let result=Result { try DFUTraceReport.parse(url:u) }
            DispatchQueue.main.async {
                switch result {
                case .success(let r): self.trace=r; self.log("Offline DFU trace: "+String(r.transferCount)+" control transfers.")
                case .failure(let e): self.trace=nil; self.fail(e.localizedDescription)
                }
                self.busy=false
            }
        }
    }
    func importBulkTrace() {
        guard let u=pick(multiple:false,suffix:"json").first else { return }
        busy=true
        DispatchQueue.global(qos:.utility).async {
            let result=Result { try BulkTraceReport.parse(url:u) }
            DispatchQueue.main.async {
                switch result {
                case .success(let r): self.bulkTrace=r; self.log("Offline bulk trace: "+String(r.transferCount)+" records.")
                case .failure(let e): self.bulkTrace=nil; self.fail(e.localizedDescription)
                }
                self.busy=false
            }
        }
    }
    func chooseBackup(_ index:Int) {
        guard let u=pick(multiple:false).first else { return }
        if index==0 { if backups.isEmpty { backups=[u] } else { backups[0]=u } }
        if index==1 && !backups.isEmpty { if backups.count==1 { backups.append(u) } else { backups[1]=u } }
        backupReport=nil
    }
    func verifyBackups() {
        guard backups.count==2, backups[0].standardizedFileURL != backups[1].standardizedFileURL else { fail("Select two distinct files from independent reads."); return }
        guard flash > 0 else { fail("Set the actual flash capacity in Update preflight before checking backups."); return }
        let urls=backups, size=flash*1024, candidate=selected
        busy=true
        DispatchQueue.global(qos:.userInitiated).async {
            let result=Result { () throws -> BackupReport in
                for u in urls {
                    let bytes=try u.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? -1
                    guard bytes == size else { throw ToneError.invalid("Expected \(size) bytes in each full-flash file; \(u.lastPathComponent) has \(bytes).") }
                }
                return BackupReport.compare(try Data(contentsOf:urls[0]),try Data(contentsOf:urls[1]),expected:size,firmware:candidate)
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let r): self.backupReport=r; self.log(r.matchingCapture ? "Backup files match; capture provenance and recovery are not verified." : "Backup comparison failed.")
                case .failure(let e): self.backupReport=nil; self.fail(e.localizedDescription)
                }
                self.busy=false
            }
        }
    }
}

struct ContentView: View {
    @StateObject private var m=Workspace()
    @State private var page:Page = .firmware
    @Environment(\.colorScheme) var colors
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:18) {
                HStack(spacing:9) {
                    Image(systemName:"waveform.path").font(.system(size:23,weight:.semibold)).foregroundColor(.mint)
                    Text("ToneCore").font(.system(size:22,weight:.bold,design:.rounded))
                }
                Text("PD200  /  USB").font(.system(size:10,weight:.semibold,design:.monospaced)).foregroundColor(.secondary)
                VStack(spacing:5) {
                    ForEach(Page.allCases,id:\.self) { item in
                        Button { page=item } label: {
                            HStack(spacing:10) { Image(systemName:item.icon).frame(width:19); Text(item.rawValue); Spacer() }
                            .padding(10).background(page==item ? Color.accentColor.opacity(0.15) : Color.clear).cornerRadius(7)
                        }.buttonStyle(.plain)
                    }
                }
                Spacer()
                Divider()
                HStack { Circle().fill(Color.orange).frame(width:7,height:7); Text("Read-only laboratory").font(.caption) }
                Text("0.1.3  ·  Apple Silicon").font(.caption2).foregroundColor(.secondary)
            }.padding(20).frame(width:225).background(Color(NSColor.controlBackgroundColor))
            Divider()
            VStack(alignment:.leading,spacing:16) {
                HStack {
                    Text(page.rawValue).font(.system(size:27,weight:.semibold))
                    Spacer()
                    if m.busy { ProgressView().controlSize(.small); Text("Working…").foregroundColor(.secondary) }
                }
                Divider()
                Group {
                    switch page {
                    case .devices: devices
                    case .trace: traceLab
                    case .bulk: bulkLab
                    case .firmware: firmware
                    case .backups: backups
                    case .preflight: preflight
                    case .log: logs
                    }
                }.disabled(m.busy)
                Spacer(minLength:0)
            }.padding(24).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        }.frame(minWidth:900,minHeight:620)
        .alert("ToneCore",isPresented:Binding(get:{m.error != nil},set:{if !$0 {m.error=nil}})) { Button("OK"){m.error=nil} } message:{Text(m.error ?? "")}
        .onChange(of:m.selectedID) { _ in m.backupReport=nil }
        .onChange(of:m.flash) { _ in m.backupReport=nil }
        .onAppear { m.log("ToneCore 0.1.3 launched. No device write support.") }
    }
    func small(_ label:String,_ value:String,mono:Bool=false)->some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).font(.caption).foregroundColor(.secondary)
            Text(value).font(mono ? .system(.body,design:.monospaced) : .body).textSelection(.enabled)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    func header(_ title:String,_ subtitle:String)->some View {
        VStack(alignment:.leading,spacing:4){ Text(title).font(.headline); Text(subtitle).font(.callout).foregroundColor(.secondary) }
    }
    var devices:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack { Button("Scan USB"){m.scan(dfu:false)}.keyboardShortcut("r",modifiers:.command); Button("Scan USB + DFU"){m.scan(dfu:true)}; Spacer(); Button("Export snapshot"){if let u=m.usb {m.saveJSON(u,"tonecore-usb.json")}}.disabled(m.usb==nil) }
            Text("Host inventory only. Descriptors and MIDI endpoint names do not authenticate a pedal or prove recovery.").font(.callout).foregroundColor(.secondary)
            if let u=m.usb {
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        ForEach(u.devices) { d in
                            VStack(alignment:.leading,spacing:4){Text(d.name).font(.headline); Text("\(d.vendor):\(d.product)   location \(d.location)").font(.system(.caption,design:.monospaced)).foregroundColor(.secondary); if let c=d.classification { Text(c).font(.caption).foregroundColor(.secondary) }}
                            Divider()
                        }
                        header("MIDI inputs",u.midiInputs.isEmpty ? "None":u.midiInputs.joined(separator:"\n"))
                        header("MIDI outputs",u.midiOutputs.isEmpty ? "None":u.midiOutputs.joined(separator:"\n"))
                        if let dfu=u.dfuList { header("DFU enumeration",dfu) }
                    }
                }
            } else { Text("Connect one pedal over USB and run a scan.").foregroundColor(.secondary).padding(.vertical,24) }
        }
    }
    var traceLab:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack { Button("Import control trace…"){m.importTrace()}; Spacer(); Button("Export summary"){if let t=m.trace{m.saveJSON(t,"tonecore-dfu-trace.json")}}.disabled(m.trace==nil) }
            Text("Offline JSON trace inspection, including synthetic captures. No requests are transmitted. Compares distinct control-transfer profiles; bulk transfers use the separate Bulk trace lab.").font(.callout).foregroundColor(.secondary)
            if let t=m.trace {
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        small("Capture description",t.sourceDescription)
                        HStack {small("Control transfers",String(t.transferCount));small("Data blocks ≥ 2",String(t.downloadDataBlocks));small("All non-empty downloads",String(t.allDownloads.filter{$0.byteCount > 0}.count))}
                        HStack {small("Zero-length downloads",String(t.zeroLengthDownloads));small("Status errors",String(t.statusErrors));small("Missing/short status",String(t.shortStatusResponses))}
                        HStack {small("Max reported poll",String(t.maximumReportedPollMilliseconds)+" ms"); small("Last captured state",t.lastStatusState ?? "None")}
                        Divider()
                        Text("Captured model responses").font(.headline)
                        if t.identityResponses.isEmpty { Text("No complete PD200 identity response captured.").font(.caption).foregroundColor(.secondary) }
                        ForEach(Array(t.identityResponses.enumerated()),id:\.offset){ pair in
                            Text("Model ID \(pair.element.modelID): \(pair.element.model ?? "Unknown")").font(.caption)
                        }
                        if t.invalidIdentityResponses > 0 { small("Invalid identity responses",String(t.invalidIdentityResponses)) }
                        Text("Requests (type / request)").font(.headline)
                        ForEach(t.requestCounts){c in HStack {Text(c.name).font(.system(.body,design:.monospaced)); Spacer(); Text(String(c.count)).monospacedDigit()}}
                        Text("Reported DFU states").font(.headline)
                        ForEach(t.states){c in HStack {Text(c.name);Spacer();Text(String(c.count)).monospacedDigit()}}
                        small("Trace SHA-256",t.traceSHA256,mono:true)
                        Divider()
                        Text("Compare captured data blocks").font(.headline)
                        Text("PD200 static control profile: block 0 onward, 64-byte chunks. NanoCore-style hypothesis: block 2 onward. Hash matches do not prove device acceptance.").font(.callout).foregroundColor(.secondary)
                        if let f=m.selected {
                            let matches=t.compareFirmware(f)
                            Text(f.info.model+" "+f.info.version)
                            ForEach(Array(matches.enumerated()),id:\.offset){ pair in
                                let r=pair.element
                                small(r.profile+" · "+r.candidate,r.exactDataPhase ? "Exact data-phase hash match" : "\(r.matchingHashes) matching, \(r.mismatchingHashes) mismatching, \(r.missingHashes) missing hashes; \(r.capturedBytes) / \(r.byteCount) bytes")
                                if let end=r.expectedTerminator { small("Termination",end ? "Expected zero-length block" : "Missing or unexpected") }
                                if let identity=r.reportedModelMatches { small("Reported model",identity ? "Matches FMU" : "Mismatch or invalid response") }
                            }
                            Button("Export comparison"){m.saveJSON(matches,"tonecore-dfu-comparison.json")}
                        } else { Text("Select a verified FMU in Firmware library to compare.").foregroundColor(.secondary) }
                        Text("Counts are descriptive only. No inferred erase geometry, device authentication, flash acceptance or reboot success.").font(.callout).foregroundColor(.secondary)
                    }
                }
            } else { Text("Select a JSON trace with a controls array from a supported capture or simulator.").foregroundColor(.secondary).padding(.vertical,24) }
        }
    }
    var bulkLab:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Button("Import bulk trace…"){m.importBulkTrace()}
                Spacer()
                Button("Export summary"){if let t=m.bulkTrace {m.saveJSON(t,"tonecore-bulk-report.json")}}.disabled(m.bulkTrace==nil)
            }
            Text("FDU1 header-only capture analysis. No USB packets are generated or transmitted. Static host profile, not hardware qualification.").font(.callout).foregroundColor(.secondary)
            if let t=m.bulkTrace {
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        small("Capture",t.sourceDescription)
                        HStack {small("Records",String(t.transferCount)); small("Data chunks",String(t.chunks.count)); small("Acknowledged",String(t.acknowledgedDataChunks))}
                        HStack {small("Announced bytes",t.announcedBytes.map{String($0)} ?? "Absent"); small("Finalized bytes",t.finalizedBytes.map{String($0)} ?? "Absent")}
                        small("Observed OUT / IN endpoints",t.outEndpoints.map{String(format:"%02X",$0)}.joined(separator:", ")+" / "+t.inEndpoints.map{String(format:"%02X",$0)}.joined(separator:", "),mono:true)
                        small("Observed data wire lengths",t.observedDataWireLengths.map{String($0)}.joined(separator:", "))
                        small("Pinned host chunk profile",t.matchesPinnedChunkSize ? "2,048-byte chunks / 2,060-byte wire frames" : "Not matched (or incomplete capture)")
                        small("Start / finish responses",(t.validStartAcknowledgement ? "Valid" : "Unconfirmed")+" / "+(t.validFinishAcknowledgement ? "Valid" : "Unconfirmed"))
                        small("Static session consistency",t.isolatedSessionConsistent ? "Consistent captured framing and responses" : "Incomplete or inconsistent evidence")
                        small("Unverified padding",String(t.paddingWithoutEvidence))
                        small("Issues",String(t.issueCount))
                        ForEach(Array((t.framingIssues+t.sequenceIssues).enumerated()),id:\.offset){pair in Text(pair.element).font(.caption).foregroundColor(.secondary)}
                        Divider()
                        if let f=m.selected {
                            Text(f.info.model+" "+f.info.version).font(.headline)
                            let matches=[t.compare(f.signed,label:"Complete signed FMU"),t.compare(f.payload,label:"Decoded application")]
                            ForEach(matches,id:\.candidate){r in
                                small(r.candidate,r.exactDataPhase ? "Exact captured data hash match" : "\(r.matchingHashes) matching, \(r.mismatchingHashes) differing, \(r.missingHashes) missing hashes; \(r.capturedBytes) / \(r.candidateBytes) bytes")
                            }
                            Button("Export comparison"){m.saveJSON(matches,"tonecore-bulk-comparison.json")}
                        } else {Text("Select a verified FMU to compare captured payload hashes.").foregroundColor(.secondary)}
                        small("Capture SHA-256",t.traceSHA256,mono:true)
                    }
                }
            } else {Text("Import JSON containing a bulks array; see the capture schema in the README.").foregroundColor(.secondary).padding(.vertical,24)}
        }
    }
    var firmware:some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Button("Import FMUs…"){m.importFirmware()}.keyboardShortcut("o",modifiers:.command)
                Spacer()
                Button("Export report"){if let f=m.selected {m.saveJSON(f.info,"tonecore-firmware.json")}}.disabled(m.selected==nil)
                Button("Export decoded .bin"){if let f=m.selected {m.save(f.payload,suggested:"\(f.info.model)-\(f.info.version)-application.bin")}}.disabled(m.selected==nil)
            }
            if m.firmware.isEmpty { Text("Import a signed VELRIX, AETHER, CORVEN or ZENITH FMU.").foregroundColor(.secondary).padding(.vertical,24) }
            else {
                List(selection:$m.selectedID) {
                    ForEach(m.firmware){f in HStack { Text(f.info.model).fontWeight(.semibold); Text(f.info.version).foregroundColor(.secondary); Spacer(); Text("Verified").foregroundColor(.green).font(.caption) }.tag(f.id) }
                }.frame(height:150)
                if let f=m.selected {
                    ScrollView {
                        VStack(alignment:.leading,spacing:13) {
                            HStack { small("Firmware",f.info.model+" "+f.info.version); small("Signed package","\(f.info.packageBytes) bytes"); small("Decoded application","\(f.info.payloadBytes) bytes") }
                            Divider()
                            HStack {small("Application address",f.info.loadAddress,mono:true);small("Initial stack",f.info.initialSP,mono:true);small("Reset vector",f.info.resetVector,mono:true)}
                            HStack {small("Stack-derived SRAM lower bound","\(f.info.stackMinimumKiB) KiB");small("Plaintext CRC32",f.info.plaintextCRC32,mono:true)}
                            small("Signed package SHA-256",f.info.packageSHA256,mono:true)
                            small("Application SHA-256",f.info.payloadSHA256,mono:true)
                            small("Observed host size limit",f.info.withinObservedHostPayloadLimit ? "Within 476 KiB" : "Exceeds 476 KiB")
                            small("DFU-entry marker addresses",f.info.dfuEntryMarkerAddresses.isEmpty ? "Not found" : f.info.dfuEntryMarkerAddresses.joined(separator:", "),mono:true)
                            Text("A marker match is static evidence only; no command is sent.").font(.callout).foregroundColor(.secondary)
                            Text("Publisher signature and plaintext CRC verified. Decoded application is not a full-flash recovery image.").font(.callout).foregroundColor(.secondary)
                            Divider()
                            Picker("Compare with",selection:$m.comparisonID) {Text("Select another package").tag(""); ForEach(m.firmware.filter{$0.id != f.id}) {Text($0.info.model+" "+$0.info.version).tag($0.id)} }
                            if let g=m.comparison, g.id != f.id {
                                let shared=min(f.payload.count,g.payload.count)
                                let differences=zip(f.payload.prefix(shared),g.payload.prefix(shared)).reduce(0){$0+($1.0 == $1.1 ? 0 : 1)}
                                small("Decoded comparison","\(differences) differing bytes in \(shared) shared bytes; \(abs(f.payload.count-g.payload.count)) additional bytes. \(f.pedal==g.pedal ? "Same model." : "Different signed target IDs.")")
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }
                }
            }
        }
    }
    var backups:some View {
        VStack(alignment:.leading,spacing:16) {
            header("Full-flash backup check","Import two independent raw reads from an external programmer. ToneCore does not acquire or restore physical flash yet.")
            HStack { Button("Select read 1…"){m.chooseBackup(0)}; Text(m.backups.first?.lastPathComponent ?? "No file selected").foregroundColor(.secondary) }
            HStack { Button("Select read 2…"){m.chooseBackup(1)}.disabled(m.backups.isEmpty); Text(m.backups.count==2 ? m.backups[1].lastPathComponent:"No file selected").foregroundColor(.secondary) }
            HStack { Button("Compare backups"){m.verifyBackups()}.disabled(m.backups.count != 2); Button("Export report"){if let r=m.backupReport {m.saveJSON(r,"tonecore-backup.json")}}.disabled(m.backupReport==nil) }
            if let r=m.backupReport {
                Text(r.matchingCapture ? "Files match — provenance unverified" : "Backup comparison failed").font(.title3).foregroundColor(r.matchingCapture ? .green:.red)
                small("Read 1 SHA-256",r.firstHash,mono:true); small("Read 2 SHA-256",r.secondHash,mono:true)
                HStack {small("Boot reset vector",r.bootVector,mono:true);small("Application reset vector",r.applicationVector,mono:true)}
                Text(r.applicationMatchesSelectedPackage.map{$0 ? "Application region equals selected decoded package." : "Application region differs from selected decoded package."} ?? "Select stock FMU to compare application bytes.").font(.callout)
            }
            Text("A matching file pair is not proof of same-unit acquisition, option-byte preservation or recoverability. Never clear read protection to obtain a backup.").foregroundColor(.secondary).font(.callout)
        }
    }
    var preflight:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:13) {
                header("Target evidence","Choose the physical model and enter memory values read from the MCU, not assumptions. Until readback is validated, the plan is informational.")
                HStack {Picker("Model",selection:$m.target){ForEach(Pedal.allCases){Text($0.name).tag($0)}}; Picker("Flash KiB",selection:$m.flash){Text("Unknown").tag(0);ForEach([256,448,960,1024,1984,4032],id:\.self){Text(String($0)).tag($0)}}; Picker("SRAM KiB",selection:$m.sram){Text("Unknown").tag(0);ForEach([128,192,256,320,384,448,512],id:\.self){Text(String($0)).tag($0)}}}
                Divider()
                Text("Candidate: "+(m.selected.map{$0.info.model+" "+$0.info.version} ?? "none")).font(.headline)
                ForEach(m.plan.checks){c in
                    HStack(alignment:.top,spacing:12) {
                        Text(c.state).font(.system(.caption,design:.monospaced).weight(.bold)).foregroundColor(c.state=="PASS" ? .green : c.state=="BLOCK" ? .red : .orange).frame(width:72,alignment:.leading)
                        VStack(alignment:.leading,spacing:4) {Text(c.title).font(.headline);Text(c.detail).font(.callout).foregroundColor(.secondary)}
                        Spacer()
                    }.padding(.vertical,4)
                }
                Divider()
                HStack { Button("Export preflight…"){m.saveJSON(m.plan,"tonecore-preflight.json")}; Spacer(); Text("Writes unavailable").foregroundColor(.secondary) }
                Text("Live writes, force upgrades, option-byte edits and cross-flashing are disabled in this build.").font(.callout).foregroundColor(.secondary)
            }
        }
    }
    var logs:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {Button("Copy log"){NSPasteboard.general.clearContents(); NSPasteboard.general.setString(m.entries.joined(separator:"\n"),forType:.string)}; Button("Export log"){m.save(Data(m.entries.joined(separator:"\n").utf8),suggested:"tonecore-session.log")}; Spacer()}
            ScrollView {Text(m.entries.joined(separator:"\n")).font(.system(.caption,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)}
        }
    }
}

@main struct ToneCoreApp: App {
    var body: some Scene { WindowGroup { ContentView() }.windowStyle(.titleBar) }
}
