import Foundation
import AppKit
import SwiftUI

@MainActor final class StudioModel: ObservableObject {
    @Published var ports=[Endpoint]()
    @Published var selected:UInt32=0
    @Published var status="Connect a single Tank Pro by USB."
    @Published var mode="Not identified"
    @Published var log=[String]()
    @Published var busy=false
    @Published var normal=0
    @Published var rom=0
    @Published var spec:RigInfo?
    @Published var snapshot:RigSnapshot?
    @Published var params=[Parameter]()
    @Published var presets=[Preset]()
    @Published var selectedSlot:Int?
    @Published var selectedPreset=0
    @Published var selectedScene=0
    @Published var saveName=""
    @Published var parameterValues=[Int:Double]()
    @Published var stockFile:URL?
    @Published var loaderFile:URL?
    @Published var imageFile:URL?
    @Published var report:ImageReport?
    @Published var reportText=""
    @Published var backupFolder:URL?
    @Published var stockOK=false
    @Published var loaderOK=false
    @Published var backupVerified=false
    @Published var prctPlanBefore:String?
    @Published var prctPlanText=""
    private var bound:Endpoint?
    func note(_ s:String){log.append(s);if log.count>200{log.removeFirst()};status=s}
    func refreshUSB() {
        ports=endpoints();normal=usbCount(0x3654,0x7756);rom=usbCount(0x4c4a,0x2942)
        if !ports.contains(where:{$0.id==selected}){selected=ports.count==1 ? ports[0].id:0}
        if rom==1 && normal==0 {
            let wasROM=mode=="WL83 ROM"
            invalidate()
            mode="WL83 ROM"
            if !wasROM {note("Detected 4C4A:2942. No normal-mode identity available.")}
        }else if bound?.id != selected || normal != 1 || rom != 0 {invalidate()}
    }
    var prctDryRunBlockers:[String] {
        var missing=[String]()
        if busy {missing.append("Wait for the current operation to finish.")}
        if rom != 1 || normal != 0 {missing.append("Connect exactly one WL83 ROM device (4C4A:2942), then refresh USB.")}
        if !stockOK || stockFile==nil {missing.append("Choose and verify original stock v040 FWSC in Recovery.")}
        if !loaderOK || loaderFile==nil {missing.append("Choose and verify wl83loader.bin in Recovery.")}
        if report?.stockCompatible != true || imageFile==nil {missing.append("Inspect the raw Lumen PRCT after verifying the stock reference.")}
        return missing
    }
    func invalidate(){bound=nil;mode="Not identified";spec=nil;snapshot=nil;params=[];presets=[];selectedSlot=nil}
    func scan(){
        refreshUSB()
        if rom==1 && normal==0 {mode="WL83 ROM";note("Detected 4C4A:2942. No normal-mode identity available.");return}
        guard normal==1,rom==0,ports.count==1,let ep=ports.first,ep.id==selected else{note("Require one normal USB Tank Pro and one eligible MIDI pair. Disconnect other pedals.");return}
        invalidate()
        run("Identifying device",work:{ () throws -> (String,RigInfo?,RigSnapshot?) in
            let l=try MIDILink(ep);defer{l.close()}
            if let info=try? Rig.hello(l) {return ("Lumen",info,try Rig.read(l,info))}
            let identity=try l.stockIdentity()
            try require(["TANK PRO_040","TANK PRO_038"].contains(identity),"Unrecognized stock identity.")
            return (identity,nil as RigInfo?,nil as RigSnapshot?)
        },success:{ value in
            self.bound=ep;self.mode=value.0;self.spec=value.1;self.snapshot=value.2;self.note("Identified \(value.0).")
        })
    }
    func run<T>(_ title:String,work:@escaping ()throws->T,success:@escaping(T)->Void){
        guard !busy else{return};busy=true;note(title+"…")
        DispatchQueue.global(qos:.userInitiated).async {
            let result=Result{try work()}
            DispatchQueue.main.async {
                self.busy=false
                switch result {case .success(let value):success(value);case .failure(let e): self.invalidate();self.refreshUSB();self.note("Stopped: "+e.localizedDescription)}
            }
        }
    }
    private func live()throws->Endpoint {
        guard let ep=bound,normal==1,rom==0,selected==ep.id,usbCount(0x3654,0x7756)==1,usbCount(0x4c4a,0x2942)==0,endpoints()==[ep] else{throw StudioError.message("Identify one connected Tank Pro again.")}
        return ep
    }
    private func lumenAction(_ title:String, op:UInt8?=nil,args:[UInt8]=[]){
        do {
            let ep=try live();guard mode=="Lumen",let old=spec else{throw StudioError.message("Lumen HELLO required.")}
            run(title,work:{
                let l=try MIDILink(ep);defer{l.close()}
                let info=try Rig.hello(l);try require(info.firmware==old.firmware && info.slots==old.slots,"Firmware changed; reconnect.")
                var ack:[UInt8]?=nil
                if let operation=op{ack=try l.lumen(operation,args)}
                let result = try Rig.read(l,info)
                if op==21 {try require(result.header[2]==args[0],"Preset readback differs.")}
                if op==23 {try require(result.header[4]==args[0],"Scene readback differs.");if let ack=ack,ack.count>=2 {try require(ack[1]==0,"Scene was only partially recalled; reconnect and inspect.")}}
                if op==22 {let response=try l.lumen(6,[args[0]]);try require(response.count>=2 && response[0]==args[0] && response[1]==1,"Preset save readback differs.");if args.count>1 {try require(Array(response.dropFirst(2))==Array(args.dropFirst()),"Saved preset name differs.")}}
                return result
            },success:{ s in self.snapshot=s;self.selectedSlot=nil;self.params=[];self.note(title+" complete. Rig read back.") })
        }catch{note(error.localizedDescription)}
    }
    func readRig(){lumenAction("Refresh live rig")}
    func readParams(_ slot:RigSlot){
        do {
            let ep=try live();guard mode=="Lumen",let expected=spec else{return}
            selectedSlot=slot.id;params=[];parameterValues=[:]
            run("Reading slot \(slot.id+1) metadata",work:{
                let l=try MIDILink(ep);defer{l.close()};let actual=try Rig.hello(l)
                try require(actual.firmware==expected.firmware,"Device changed.")
                return try Rig.parameters(l,slot)
            },success:{ p in self.params=p;self.parameterValues=Dictionary(uniqueKeysWithValues:p.map{($0.id,Double($0.value))});self.note("Parameter ranges read from pedal.") })
        }catch{note(error.localizedDescription)}
    }
    func apply(_ p:Parameter){
        guard let id=selectedSlot,let value=parameterValues[p.id],let slot=snapshot?.slots.first(where:{$0.id==id}),let expected=spec else{return}
        let n=Int(value.rounded())
        guard (p.min...p.max).contains(n) else{return}
        do{let ep=try live()
            run("Set \(p.label)",work:{
                let l=try MIDILink(ep);defer{l.close()};let info=try Rig.hello(l)
                try require(info.firmware==expected.firmware,"Device changed.")
                let fresh=try Rig.parameters(l,slot)
                guard let f=fresh.first(where:{$0.id==p.id}),f.label==p.label,f.min==p.min,f.max==p.max else{throw StudioError.message("Parameter metadata changed.")}
                _ = try l.lumen(18,[UInt8(id),UInt8(p.id),UInt8(n)])
                let after=try Rig.read(l,info)
                try require(after.slots[id].kind==slot.kind && after.slots[id].subtype==slot.subtype && after.slots[id].values[p.id]==n,"Parameter readback differs.")
                return after
            },success:{s in self.snapshot=s;self.params=[];self.selectedSlot=nil;self.note("Parameter applied and read back.")})
        }catch{note(error.localizedDescription)}
    }
    func bypass(_ slot:RigSlot){
        do{let ep=try live();guard let expected=spec else{return}
            run("Toggle slot \(slot.id+1)",work:{
                let l=try MIDILink(ep);defer{l.close()};let info=try Rig.hello(l)
                try require(info.firmware==expected.firmware,"Device changed.")
                let current=try l.lumen(2,[UInt8(slot.id)])
                try require(current.count>=11 && current[0]==slot.id && current[1]==slot.kind && current[2]==slot.subtype && (current[3]==1)==slot.enabled,"Slot changed; refresh.")
                _ = try l.lumen(19,[UInt8(slot.id),slot.enabled ? 0:1])
                let after=try Rig.read(l,info)
                try require(after.slots[slot.id].enabled != slot.enabled,"Bypass readback differs.")
                return after
            },success:{s in self.snapshot=s;self.params=[];self.selectedSlot=nil;self.note("Bypass changed and read back.")})
        }catch{note(error.localizedDescription)}
    }
    func loadPreset(){guard let spec=spec,(0..<spec.presets).contains(selectedPreset) else{return};lumenAction("Load preset",op:21,args:[UInt8(selectedPreset)])}
    func recallScene(){guard let spec=spec,(0..<spec.scenes).contains(selectedScene) else{return};lumenAction("Recall scene",op:23,args:[UInt8(selectedScene)])}
    func savePreset(){
        guard let spec=spec,(0..<spec.presets).contains(selectedPreset), saveName.utf8.count<=15,saveName.utf8.allSatisfy({(32...126).contains($0)}) else{note("Use at most 15 printable ASCII characters.");return}
        lumenAction("Save preset",op:22,args:[UInt8(selectedPreset)]+Array(saveName.utf8))
    }
    func readPresets(){
        do {let ep=try live();guard let info=spec else{return}
            run("Read preset names",work:{
                let l=try MIDILink(ep);defer{l.close()};let i=try Rig.hello(l)
                try require(i.firmware==info.firmware && i.presets==info.presets,"Device changed.")
                return try (0..<info.presets).map {index in
                    let r=try l.lumen(6,[UInt8(index)])
                    try require(r.count>=2 && r[0]==index && r[1]<=1,"Wrong preset reply.")
                    return Preset(id:index,used:r[1]==1,name:Wire.text(Array(r.dropFirst(2))))
                }
            },success:{self.presets=$0;self.note("Preset catalog loaded.")})
        }catch{note(error.localizedDescription)}
    }
    func selectFile(_ title:String)->URL? {
        let p=NSOpenPanel();p.title=title;p.canChooseDirectories=false;p.allowsMultipleSelection=false
        return p.runModal() == .OK ? p.url:nil
    }
    func chooseFolder(_ title:String)->URL?{
        let p=NSOpenPanel();p.title=title;p.canChooseDirectories=true;p.canChooseFiles=false;p.canCreateDirectories=true;p.allowsMultipleSelection=false
        return p.runModal() == .OK ? p.url:nil
    }
    func selectStock(){
        guard let u=selectFile("Choose original Tank Pro v040 FWSC") else{return}
        stockFile=u;stockOK=false;report=nil;reportText="";prctPlanBefore=nil;prctPlanText=""
        run("Verify archived stock FWSC",work:{try TankProPhysical.stock(readLocal(u,max:2_000_000))},success:{_ in self.stockOK=true;self.note("Exact stock v040 firmware validated.")})
    }
    func selectLoader(){
        guard let u=selectFile("Choose reviewed wl83loader.bin") else{return}
        loaderFile=u;loaderOK=false;prctPlanBefore=nil;prctPlanText=""
        run("Verify RAM loader",work:{
            let d=try readLocal(u,max:40_000);try require(d.count==TankProPhysical.loaderSize && digest(d)==TankProPhysical.loaderSHA,"Wrong loader SHA-256.")
            return true
        },success:{_ in self.loaderOK=true;self.note("Reviewed RAM loader SHA-256 matches.")})
    }
    func inspectImage(){
        guard let u=selectFile("Choose Lumen raw PRCT .bin or .prct") else{return}
        imageFile=u;report=nil;reportText="";prctPlanBefore=nil;prctPlanText=""
        let stock=stockOK ? stockFile:nil
        run("Inspect PRCT",work:{
            let d=try readLocal(u,max:2_000_000)
            let ref:Data?
            if let f=stock{ref=try TankProPhysical.stock(readLocal(f,max:2_000_000)).primary}else{ref=nil}
            return try PRCT.inspect(d,reference:ref)
        },success:{self.report=$0;self.reportText=$0.description;self.note("PRCT validation passed; run the live dry run before installation.")})
    }
    func enterROM(){
        do{
            let ep=try live();try require(mode=="TANK PRO_040" && stockOK && loaderOK,"Only identified stock v040 with verified stock and loader can enter ROM.")
            guard let s=stockFile,let b=loaderFile else{return}
            run("Request ROM entry; no flash write",work:{
                let stock=try TankProPhysical.stock(readLocal(s,max:2_000_000))
                _=try TankProPhysical.image(readLocal(b,max:40_000),config:stock.config)
                let l=try MIDILink(ep);defer{l.close()}
                if let _ = try? Rig.hello(l) {throw StudioError.message("Lumen detected; stock-only ROM entry blocked.")}
                try require(try l.stockIdentity()=="TANK PRO_040","Stock identity changed.")
                try require(usbCount(0x4c4a,0x2942)==0 && usbCount(0x3654,0x7756)==1,"Unexpected USB device count.")
                try l.send(Wire.recovery)
                for _ in 0..<80 {
                    if usbCount(0x4c4a,0x2942)==1 && usbCount(0x3654,0x7756)==0{return true}
                    Thread.sleep(forTimeInterval:0.25)
                }
                throw StudioError.message("ROM was not observed within 20 seconds. Do not retry blindly; power cycle and identify.")
            },success:{_ in self.invalidate();self.refreshUSB();self.mode="WL83 ROM";self.note("ROM observed at 4C4A:2942. Do not format the USB disk.")})
        }catch{note(error.localizedDescription)}
    }
    func logicalBackup(){
        do{let ep=try live(),id=mode
            try require(["TANK PRO_040","TANK PRO_038"].contains(id),"Stock identity required.")
            guard let parent=chooseFolder("Select parent for private logical backup") else{return}
            run("Read stock presets and settings twice",work:{
                let l=try MIDILink(ep);defer{l.close()}
                if let _ = try? Rig.hello(l) {throw StudioError.message("Lumen detected; stock backup is blocked.")}
                try require(try l.stockIdentity()==id,"Device changed.")
                let regions:[(String,Int,Int)]=[("presets",0,46560),("settings",0x20000000,238),("preset-names",0x70200000,2040)]
                var first=[String:Data](),second=[String:Data]()
                for r in regions {first[r.0]=try l.region(4,r.1,r.2)}
                for r in regions {second[r.0]=try l.region(4,r.1,r.2)}
                try require(first==second,"Logical reads differ; no verified backup.")
                guard let bank=first["presets"],let initial=bank.first,bank.contains(where:{$0 != initial}) else{throw StudioError.message("Preset bank is blank; no verified backup.")}
                try require(try l.stockIdentity()==id,"Identity changed after capture.")
                let dir=parent.appendingPathComponent("Tank-Pro-logical-"+UUID().uuidString)
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                var manifest=[String:String]()
                for (n,d) in first {let f=dir.appendingPathComponent(n+".bin");try d.write(to:f,options:.withoutOverwriting);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:f.path);try require(try Data(contentsOf:f)==d,"Backup disk verification failed.");manifest[n+".bin"]=digest(d)}
                let info:[String:Any]=["identity":id,"kind":"logical-stock-preset-backup","matches":true,"physicalNOR":false,"sha256":manifest]
                try JSONSerialization.data(withJSONObject:info,options:[.prettyPrinted,.sortedKeys]).write(to:dir.appendingPathComponent("manifest.json"),options:.withoutOverwriting)
                return dir
            },success:{self.note("Logical dual-read backup saved: "+$0.lastPathComponent);NSWorkspace.shared.activateFileViewerSelecting([$0])})
        }catch{note(error.localizedDescription)}
    }
    func physicalBackup(){
        refreshUSB()
        guard rom==1,normal==0,stockOK,loaderOK,let s=stockFile,let b=loaderFile else{note("Require exactly one ROM, verified stock FWSC and reviewed loader.");return}
        guard let parent=chooseFolder("Choose parent for private physical NOR backup") else{return}
        let dir=parent.appendingPathComponent("Tank-Pro-NOR-"+UUID().uuidString)
        do{try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])}catch{note(error.localizedDescription);return}
        let helper=Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/PocketTankProBackup")
        backupFolder=dir;backupVerified=false
        run("Administrator NOR read · two 8 MiB passes",work:{
            try require(FileManager.default.isExecutableFile(atPath:helper.path),"Native ROM helper not installed.")
            func quote(_ s:String)->String {"'"+s.replacingOccurrences(of:"'",with:"'\\''")+"'"}
            let command=([helper.path,"--tank-pro-dump","--output",dir.path,"--loader",b.path,"--stock",s.path].map(quote)).joined(separator:" ")
            let escaped=command.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"")
            let proc=Process(),out=Pipe(),err=Pipe()
            proc.executableURL=URL(fileURLWithPath:"/usr/bin/osascript");proc.arguments=["-e","do shell script \""+escaped+"\" with administrator privileges"]
            proc.standardOutput=out;proc.standardError=err
            try proc.run()
            let data=out.fileHandleForReading.readDataToEndOfFile()
            let errors=err.fileHandleForReading.readDataToEndOfFile();proc.waitUntilExit()
            guard proc.terminationStatus==0 else{throw StudioError.message("Administrator helper did not complete: "+String(decoding:errors.suffix(1600),as:UTF8.self))}
            let lines=String(decoding:data,as:UTF8.self).split(whereSeparator:{ $0.isNewline })
            guard let last=lines.last,let obj=try? JSONSerialization.jsonObject(with:Data(last.utf8)) as? [String:Any],obj["event"] as? String=="helper_exit",obj["status"] as? Int==0 else{throw StudioError.message("Helper did not confirm success. Inspect backup folder; no verified backup.")}
            let hash=try TankProPhysical.verifyFolder(dir)
            let manifest=try JSONSerialization.jsonObject(with:Data(contentsOf:dir.appendingPathComponent("tank-pro-physical.json"))) as? [String:Any]
            return (hash,manifest?["stock_primary_matches"] as? Bool == true)
        },success:{ result in self.backupVerified=true;self.refreshUSB();self.note("Verified two identical 8 MiB NOR captures. \(result.1 ? "Stock primary matches." : "Stock primary does NOT match; do not treat as untouched stock.") SHA-256 "+result.0);NSWorkspace.shared.activateFileViewerSelecting([dir])})
    }
    func prctRecovery(install:Bool=false){
        refreshUSB()
        guard rom==1,normal==0,stockOK,loaderOK,let s=stockFile,let b=loaderFile,
              let img=imageFile,let r=report,r.stockCompatible else{note("Require one WL83 ROM, verified stock, loader and compatible PRCT.");return}
        let approvedBefore=prctPlanBefore
        if install {
            guard PRCTInstaller.hardwareWritesEnabled,let _=approvedBefore else{note(PRCTInstaller.lockReason);return}
            let alert=NSAlert();alert.messageText="Experimental PRCT installation"
            alert.informativeText="This erases and programs application sectors. A failure can brick your pedal. Confirm you have independently entered WL83 ROM from power-on (without MIDI or BOOT2PROBE), on this exact unit, and can do so again. Keep power connected. The NAND is not backed up."
            alert.alertStyle = .critical
            alert.addButton(withTitle:"Cancel");alert.addButton(withTitle:"I confirm independent ROM recovery")
            guard alert.runModal() == .alertSecondButtonReturn else{return}
        }
        guard let parent=chooseFolder(install ? "Save fresh pre-write physical backup":"Save PRCT dry-run backup and plan") else{return}
        let dir=parent.appendingPathComponent("Tank-Pro-PRCT-"+UUID().uuidString)
        do{try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])}catch{note(error.localizedDescription);return}
        let helper=Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/PocketTankProBackup")
        backupFolder=dir;backupVerified=false;prctPlanBefore=nil;prctPlanText=""
        run(install ? "PRCT installation · do not disconnect":"PRCT dry run · two full NOR reads",work:{
            try require(FileManager.default.isExecutableFile(atPath:helper.path),"Native ROM helper not installed.")
            func quote(_ s:String)->String {"'"+s.replacingOccurrences(of:"'",with:"'\\''")+"'"}
            var args=[helper.path,install ? "--tank-pro-install-prct":"--tank-pro-prct-plan","--output",dir.path,"--loader",b.path,"--stock",s.path,"--image",img.path,"--sha256",r.sha]
            if install {args += ["--expected-before",approvedBefore!,"--confirm-independent-rom"]}
            let command=args.map(quote).joined(separator:" ")
            let escaped=command.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\"",with:"\\\"")
            let proc=Process(),out=Pipe(),err=Pipe()
            proc.executableURL=URL(fileURLWithPath:"/usr/bin/osascript");proc.arguments=["-e","do shell script \""+escaped+"\" with administrator privileges"]
            proc.standardOutput=out;proc.standardError=err;try proc.run()
            let data=out.fileHandleForReading.readDataToEndOfFile()
            let errors=err.fileHandleForReading.readDataToEndOfFile();proc.waitUntilExit()
            guard proc.terminationStatus==0 else{throw StudioError.message("PRCT helper stopped. Review the saved folder. If an install was started, do not reset or disconnect until the diagnostic is reviewed. "+String(decoding:errors.suffix(1600),as:UTF8.self))}
            let lines=String(decoding:data,as:UTF8.self).split(whereSeparator:{ $0.isNewline })
            guard let last=lines.last,let obj=try? JSONSerialization.jsonObject(with:Data(last.utf8)) as? [String:Any],obj["event"] as? String=="helper_exit",obj["status"] as? Int==0 else{throw StudioError.message("Helper did not confirm success. Inspect saved folder.")}
            let hash=try TankProPhysical.verifyFolder(dir)
            guard let plan=try JSONSerialization.jsonObject(with:Data(contentsOf:dir.appendingPathComponent("prct-plan.json"))) as? [String:Any],
                  plan["image_sha256"] as? String==r.sha,plan["before_sha256"] as? String==hash,
                  let count=plan["changed_count"] as? Int,let target=plan["expected_sha256"] as? String else{throw StudioError.message("Invalid saved PRCT plan.")}
            if install {
                guard let result=try JSONSerialization.jsonObject(with:Data(contentsOf:dir.appendingPathComponent("prct-result.json"))) as? [String:Any],
                      result["verified"] as? Bool==true,result["full_nor_sha256"] as? String==target else{throw StudioError.message("No verified final NOR result.")}
            }
            return (hash,count,target)
        },success:{ result in
            self.backupVerified=true;self.refreshUSB()
            self.prctPlanBefore=install ? nil:result.0
            self.prctPlanText=(install ? "Installation readback verified (boot not tested).":"Dry run complete — no write sent.")+"\nChanged 4 KiB sectors: \(result.1)\nBefore SHA-256: \(result.0)\nExpected full NOR SHA-256: \(result.2)"
            self.note(install ? "Full NOR verified twice. Verify the pedal boots before reporting success.":"Dry run complete; fresh dual backup and sector plan saved.")
            NSWorkspace.shared.activateFileViewerSelecting([dir])
        })
    }
    func verifyBackup(){
        guard let dir=chooseFolder("Select existing Tank Pro physical backup folder") else{return}
        backupFolder=dir;backupVerified=false
        run("Verify physical backup",work:{try TankProPhysical.verifyFolder(dir)},success:{hash in self.backupVerified=true;self.note("Verified backup SHA-256 "+hash)})
    }
}
