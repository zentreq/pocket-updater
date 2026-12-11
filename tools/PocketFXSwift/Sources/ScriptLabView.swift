// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AppKit
import CryptoKit
import UniformTypeIdentifiers

final class ScriptLabWorkspace:ObservableObject {
    struct Candidate {
        let name:String
        let image:ScriptImageInspection
        var sha:String {SHA256.hash(data:image.bytes).map{String(format:"%02x",$0)}.joined()}
    }
    @Published var slots:[Int:Candidate]=[:]
    @Published var slot=1
    @Published var capture:ManagementCapture?
    @Published var frame=0
    @Published var baseline:ManagementCapture.Observation?
    @Published var message="Local research workspace. Nothing uploaded to hardware."
}

struct ScriptLabView:View {
    @ObservedObject var workspace:ScriptLabWorkspace
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            scriptsCard
            capturesCard
            Text(workspace.message).textSelection(.enabled)
        }
    }
    private var scriptsCard:some View {
        Card(title:"Scripts · local staging",symbol:"doc.text") {
            Text("PY1–PY4 below are local staging slots, not the contents of the connected device. The vendor format is still under research; a matching magic and size do not prove a valid script.").foregroundColor(.secondary)
            Picker("Local slot",selection:$workspace.slot) {
                ForEach(1...4,id:\.self){i in Text("PY\(i)"+(workspace.slots[i] == nil ? " · empty":" · staged")).tag(i)}
            }
            HStack {
                Button("Inspect compiled .spy…"){openScript()}
                Button("Remove staged file"){workspace.slots.removeValue(forKey:workspace.slot)}.disabled(workspace.slots[workspace.slot]==nil)
            }
            if let candidate=workspace.slots[workspace.slot] {
                candidateDetails(candidate)
            }
            Text("Device upload, COMMIT, SELECT, run and return-to-original remain unavailable until their exact transactions and script compatibility checks are verified. No imported script is executed on the Mac.").font(.caption).foregroundColor(.secondary)
        }
    }
    private func candidateDetails(_ c:ScriptLabWorkspace.Candidate)->some View {
        VStack(alignment:.leading,spacing:7) {
            ValueRow(key:"File",value:c.name)
            ValueRow(key:"Bytes",value:String(c.image.bytes.count))
            ValueRow(key:"SHA-256",value:c.sha)
            ValueRow(key:"Full-file CRC32 (fingerprint)",value:String(format:"%08x",c.image.crc32))
            Text("SPY1 candidate · first 48 bytes").font(.headline)
            Text(c.image.headerHex).font(.system(size:11,design:.monospaced)).textSelection(.enabled)
            Text("Embedded CRC, product model, instruction/function tables, capability flags and device slot capacity are NOT validated.").font(.caption).foregroundColor(.secondary)
        }
    }
    private var capturesCard:some View {
        Card(title:"Management capture inspector",symbol:"waveform.path") {
            Text("Open local JSON produced by Research/decode_management.py. No commands are replayed. Connection handles are capture-local, not physical-device identifiers. The JSON is decoder output; original wire checksum and completeness cannot be reverified here.").foregroundColor(.secondary)
            Button("Open decoded capture JSON…"){openCapture()}
            if let c=workspace.capture {
                Text("\(c.frames.count) decoded observations").font(.headline)
                ScrollView {Text(c.histogram.isEmpty ? "No frames":c.histogram).font(.system(size:11,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)}.frame(maxHeight:150)
                if c.frames.indices.contains(workspace.frame) {
                    HStack {
                        Button("Previous"){workspace.frame-=1}.disabled(workspace.frame==0)
                        Text("Frame \(workspace.frame+1) / \(c.frames.count)").monospacedDigit()
                        Button("Next"){workspace.frame+=1}.disabled(workspace.frame+1>=c.frames.count)
                        Spacer()
                        Button("Pin comparison baseline"){workspace.baseline=c.frames[workspace.frame]}
                    }
                    frameDetails(c.frames[workspace.frame])
                }
            }
        }
    }
    private func frameDetails(_ o:ManagementCapture.Observation)->some View {
        VStack(alignment:.leading,spacing:6) {
            Text(o.label).font(.headline).textSelection(.enabled)
            ValueRow(key:"Observed magic strings",value:o.markers.isEmpty ? "None":o.markers.joined(separator:", "))
            ScrollView {
                Text(ResearchHex.format(Data(o.bytes.prefix(1024)))).font(.system(size:11,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
            }.frame(maxHeight:120)
            if o.bytes.count>1024 {Text("First 1024 payload bytes shown.").font(.caption)}
            if let a=workspace.baseline {
                Text("Pinned: "+a.label).font(.caption)
                ScrollView {Text(ManagementCapture.compare(a,o)).font(.system(size:11,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)}.frame(maxHeight:160)
                Button("Clear comparison"){workspace.baseline=nil}
            }
        }
    }
    private func choose(max:Int,extension ext:String)throws->(URL,Data)? {
        let p=NSOpenPanel();p.canChooseDirectories=false;p.allowsMultipleSelection=false
        p.allowedContentTypes=[UTType(filenameExtension:ext) ?? .data]
        guard p.runModal() == .OK,let url=p.url else{return nil}
        let a=try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard a.isRegularFile==true,a.isSymbolicLink != true,let n=a.fileSize,(1...max).contains(n) else{throw ManagementResearchError("Choose a bounded regular file")}
        let d=try Data(contentsOf:url)
        guard d.count==n else{throw ManagementResearchError("File changed during read")}
        return (url,d)
    }
    private func openScript() {
        do {
            guard let (url,d)=try choose(max:ScriptImageInspection.maxBytes,extension:"spy") else{return}
            let image=try ScriptImageInspection(d)
            workspace.slots[workspace.slot] = .init(name:url.lastPathComponent,image:image)
            workspace.message="Staged locally. This is not a validated or deployed device script."
        } catch {workspace.message=error.localizedDescription}
    }
    private func openCapture() {
        do {
            guard let (_,d)=try choose(max:ManagementCapture.maxBytes,extension:"json") else{return}
            let c=try ManagementCapture(d)
            workspace.capture=c;workspace.frame=0;workspace.baseline=nil
            workspace.message="Capture loaded locally. No Bluetooth or USB commands sent."
        } catch {workspace.message=error.localizedDescription}
    }
}
