// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AppKit
import CoreText
import CryptoKit
import UniformTypeIdentifiers
import IOKit.pwr_mgt

// Keep this name distinct from SwiftUI.View.font(_:) inside View conformances.
private func pocketFont(_ size: CGFloat,_ weight: String = "Regular") -> Font { .custom("Metropolis-\(weight)",size:size) }
private func registerFonts() {
    guard let root = Bundle.main.resourceURL?.appendingPathComponent("Fonts") else { return }
    for url in (try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? [] where url.pathExtension == "otf" {
        CTFontManagerRegisterFontsForURL(url as CFURL,.process,nil)
    }
}
final class Model: ObservableObject {
    @Published var ports = [DevicePort]()
    @Published var midiInventory = ""
    @Published var selected: UInt32 = 0
    @Published var detected: Detected?
    @Published var package: FirmwarePackage?
    @Published var filename = ""
    @Published var fileSHA = ""
    @Published var expectedSHA = "" { didSet { if expectedSHA != oldValue {package=nil;consent=false;if hasFirmwareInput {status="Checksum changed. Click Verify SHA-256."}} } }
    @Published var firmwareSource = ""
    @Published var hasFirmwareInput = false
    @Published var githubURL = ""
    @Published var githubAssets = [GitHubFirmwareAsset]()
    @Published var githubAssetID = 0
    private var firmwareInput:FirmwareInput?
    private var githubCatalog:GitHubFirmwareCatalog?
    @Published var status = "Connect a device to begin."
    @Published var log = ""
    @Published var busy = false
    @Published var flashing = false
    @Published var fraction: Double? = nil
    @Published var consent = false
    @Published var confirm = false
    @Published var experimentalGalaxiaMode = false
    @Published private(set) var scanUSBDevices=[JieliUSBDevice]()
    @Published private(set) var experimentalROMIssue:String?
    private var scannedROMs:[JieliUSBDevice] {scanUSBDevices.filter{JieliROMRoute.romIDs.contains($0.id)}}
    var experimentalROMLabel:String? {
        scannedROMs.isEmpty ? nil : scannedROMs.map{$0.id.description+" at "+String(format:"0x%08X",$0.location)}.joined(separator:", ")
    }
    private func singleStereoROM(_ devices:[JieliUSBDevice])->JieliUSBDevice? {
        let known=devices.filter{JieliROMRoute.knownNormal.contains($0.id) || JieliROMRoute.romIDs.contains($0.id) || $0.id==JieliROMRoute.galaxiaStockOTAUSB}
        guard known.count==1,let rom=known.first,rom.id==JieliROMRoute.wl82,rom.location != 0,
              devices.filter({$0.location==rom.location}).count==1 else{return nil}
        return rom
    }
    private var scannedStereoROM:JieliUSBDevice? {ports.isEmpty ? singleStereoROM(scanUSBDevices) : nil}
    private func experimentalBlocker(_ p:FirmwarePackage)->String? {
        guard p.experimentalUserAuthorized else{return "Re-verify this FWSC in experimental mode with its SHA-256."}
        if !scannedROMs.isEmpty {
            guard scannedStereoROM != nil else{return "ROM detected, but no unique supported WL82 ROM target. Disconnect other MIDI/JieLi devices. WL83/BR25 and other ROM writers are not implemented for generic FWSC."}
            if let issue=experimentalROMIssue {return issue}
            guard galaxiaBackup?.nativeManifest != nil else{return "Choose the original native stereo-pedal backup. ROM install checks the live protected regions against it and saves a fresh dual-read rollback."}
            return nil
        }
        guard let d=detected else{return ports.isEmpty ? "No responsive USB MIDI or supported ROM transport. Connect or enter ROM and Scan." : "Select and identify the MIDI endpoint before experimental transfer."}
        guard ports==[d.port],selected==d.port.source else{return "Connect exactly one MIDI pair and identify it. Experimental mode overrides compatibility, not the live connection."}
        return nil
    }
    var flashActionTitle:String {
        if experimentalGalaxiaMode {return scannedStereoROM != nil ? "Flash FWSC via ROM…" : (detected?.identity.hasPrefix("ota-")==true ? "Resume Experimental FWSC…" : "Flash Experimental FWSC…")}
        return package?.pendelRollback == true ? "Restore Pendel 1.1.0" : (detected?.identity.hasPrefix("ota-")==true ? "Resume Update" : "Flash Firmware")
    }
    @Published var backup: BackupEvidence?
    @Published var galaxiaBackup:GalaxiaBackupEvidence?
    private var stereoSession:(backupSHA:String, location:UInt32)?
    private var stereoResumeTicket:StereoResumeTicket?
    private var stereoCrossflashAuthorization:String?
    var canBackUpStereo:Bool {
        guard let d=detected else{return false}
        return !busy && OTA.galaxiaStock(d.identity) && ports==[d.port]
    }
    private func stereoNormalUSB(_ identity:String)throws->JieliUSBDevice {
        let all=try JieliUSBInventory.snapshot()
        guard let policy=JieliROMRoute.profile(identity),let location=policy.preflight(all),
              let device=all.first(where:{$0.location==location && policy.normal.contains($0.id)}) else {
            throw FXError("Connect exactly one identified stereo pedal directly to USB.")
        }
        return device
    }
    private func stereoSerialHash(_ usb:JieliUSBDevice)throws->String {
        guard let serial=usb.serial?.trimmingCharacters(in:.whitespacesAndNewlines),!serial.isEmpty,serial.utf8.count<=128 else{
            throw FXError("Normal-mode USB serial unavailable. Native backup or conversion not authorized.")
        }
        return backupHash(Data(serial.uppercased().utf8))
    }
    @Published var fm1Recovery: FM1Recovery?
    @Published var fm1Backup: FM1BackupEvidence?
    var canBackUpFM1:Bool { guard let d=detected else {return false};return !busy && OTA.fm1Normal(d.identity) && ports == [d.port] && ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 14 }
    @Published var tankProBackupFolder: URL?
    @Published var tankProStockResult = ""
    @Published var tankProPhysicalFolder: URL?
    @Published var jieliROMReport = ""
    var selectedROMRoute:JieliROMRoute? {
        guard let d=detected,ports == [d.port],selected==d.port.source else{return nil}
        return JieliROMRoute.profile(d.identity)
    }
    var canEnterJieliROM:Bool {!busy && !flashing && selectedROMRoute != nil}
    var canBackUpTankPro: Bool {
        guard let d=detected else{return false}
        return !busy && TankProRead.eligible(ports,d)
    }
    @Published var cubeBackupFolder: URL?
    var canBackUpCube:Bool { guard let d=detected else{return false};return !busy && CubeBabyRead.eligible(ports,d) }
    @Published var padBackupFolder: URL?
    var canBackUpPad: Bool {
        guard !busy,let d=detected else{return false}
        return PadStockRead.eligible(ports,d)
    }
    func supportLabel(_ d: Detected) -> String {
        if TankProRead.knownIdentity(d.identity) {return "Tank Pro · experimental read-only user backup"}
        if CubeBabyRead.eligible(ports,d) {return "Cube Baby AC · experimental read-only backup"}
        if HushResearch.isHushIdentity(d.identity) {return "HUSH-I Pro · identity only, no writes"}
        if PadStockRead.knownIdentity(d.identity) {return "Pad · read-only backup (private port required)"}
        if OTA.galaxiaStock(d.identity) {return OTA.family(d.identity)+" · experimental USB MIDI OTA / WL82 ROM"}
        if (d.identity=="ota-SDK-Galaxia_900" || d.identity=="ota-Galaxia_002") {return "Galaxia SDK loader · resume only a verified interrupted session"}
        if OTA.galaxiaSDK(d.identity) {return "Galaxia SDK · shared Galaxia / Elemental Pro board · physical model from original backup"}
        if OTA.fm1(d.identity) {return "FM-1 · experimental OTA"}
        if TankGBackup.customIdentity(d.identity) {return "GHR AMBIENT · Tank v2 custom firmware · same-unit application restore only (verified original backup required)"}
        if TankGBackup.supported(d.identity) {return "Tank v2 · backup and experimental GHR app-only install"}
        if OTA.allowed(d.identity) {return OTA.family(d.identity)=="URM Tour FX" ? "Experimental Fame support":"Pocket AMP"}
        return "Not supported"
    }
    @Published var backupConfirmed = false
    private let work = DispatchQueue(label:"PocketFX.MIDI",qos:.userInitiated)
    private var transport: CoreTransport?
    var canBackUp: Bool {
        guard let d = detected else { return false }
        return !busy && TankGBackup.original(d.identity) && ports == [d.port]
    }
    var canConfirmBackup: Bool {
        guard let d = detected, let b = backup else { return false }
        return !busy && OTA.allowed(d.identity) && (BackupEvidence.originalIdentity(d.identity) == b.identity ||
            (package?.acceptsBackup(identity:b.identity,size:b.byteCount,for:d.identity) ?? false))
    }
    var updateBlocker: String? {
        if busy { return "An operation is in progress." }
        if experimentalGalaxiaMode {
            guard let p=package else{return "Choose a structurally valid FWSC and verify its exact SHA-256."}
            return experimentalBlocker(p)
        }
        guard let d = detected else { return ports.isEmpty ? "No eligible USB MIDI port. Connect the device in normal USB MIDI mode, then Scan." : "Identify the connected device (Scan or Identify)." }
        guard ports == [d.port] else { return "Disconnect other MIDI hardware and scan again." }
        if OTA.family(d.identity) == "TANK PRO" { return "Tank Pro firmware writes are not qualified. Use its read-only backup and stock file verification tools." }
        guard let p = package else { return hasFirmwareInput ? "Verify the firmware's expected SHA-256 before installing." : "Choose firmware or load a GitHub release." }
        guard p.trusted else { return "Firmware is not approved. Reopen it and verify its checksum." }
        if p.isGalaxia,!p.experimentalGalaxia,OTA.galaxiaStock(d.identity),OTA.galaxiaStock(p.product),
           OTA.family(d.identity)==OTA.family(p.product) {
            return "Use M-UPGRADE for routine stock updates. Cross-model conversion requires the original native backup."
        }
        if (d.identity=="ota-SDK-Galaxia_900" || d.identity=="ota-Galaxia_002") {
            // A fresh app launch loses the in-memory ticket. Permit explicit
            // reauthorization for the exact stock loader with a native backup.
            if d.identity=="ota-Galaxia_002" && p.experimentalGalaxia,
               let b=galaxiaBackup,b.identity=="Galaxia_002",b.nativeManifest != nil {return nil}
            guard let ticket=stereoResumeTicket,let b=galaxiaBackup,
                  ticket.permits(p,backup:b,identity:d.identity,location:ticket.location) else {
                return "SDK loader detected. Resume requires the original application session, exact selected FWSC and original native backup. Do not retry blindly."
            }
            return nil
        }
        guard p.permits(d.identity) else { return "This firmware cannot be installed from the detected identity." }
        if p.isGalaxia {
            guard let b=galaxiaBackup,(p.experimentalGalaxia ? b.identity==d.identity && b.nativeManifest != nil : b.permits(p,device:d.identity,crossflash:true)) else {
                return "Preserve the original 1 MiB flash first. Crossflash requires a verified native backup."
            }
            if b.nativeManifest != nil,OTA.galaxiaSDK(d.identity),stereoSession?.backupSHA != b.sha256 {
                return "The current SDK instance is not bound to this backup in this app session. For safety use the upstream same-unit recovery procedure."
            }
            return nil
        }
        if p.isFM1 {
            guard let r=fm1Recovery,r.permits(p,device:d.identity) else {return "Choose a separate compatible FM-1 recovery FWSC before installing."}
            return nil
        }
        guard let b = backup else { return "Choose an existing recovery backup once. No new dump is needed." }
        guard p.acceptsBackup(identity:b.identity,size:b.byteCount,for:d.identity) else { return "Choose a compatible existing recovery backup in Backups." }
        return nil
    }
    var canUpdate: Bool { updateBlocker == nil }
    private func backupHash(_ data: Data) -> String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }
    private func append(_ s: String) { log += "\(DateFormatter.localizedString(from:Date(),dateStyle:.none,timeStyle:.medium))  \(s)\n" }
    private func updater(_ transport: CoreTransport) -> Updater {
        Updater(transport,log:{ [weak self] s in DispatchQueue.main.async { self?.append(s) } },progress:{ [weak self] s,f in DispatchQueue.main.async { self?.status=s; self?.fraction=f } })
    }
    func scan() {
        guard !busy else { append("Scan ignored: another operation is busy."); return }
        append("Scan requested: enumerating CoreMIDI devices and private endpoints.")
        busy=true; detected=nil; scanUSBDevices=[]; consent=false; backupConfirmed=false; status="Scanning MIDI and USB ROM devices…"; fraction=nil
        work.async {
            do {
                // Recreate the idle client so a scan does not reuse cached endpoint state after USB re-enumeration.
                self.transport = try CoreTransport()
                let ports = self.transport!.ports()
                let usbDevices=(try? JieliUSBInventory.snapshot()) ?? []
                let usb=JieliROMRoute.describe(usbDevices)
                let inventory = self.transport!.inventory()+"\n"+usb
                let service = ports.filter { PadStockRead.privateName($0.name) }
                DispatchQueue.main.async { self.ports=ports; self.scanUSBDevices=usbDevices; self.midiInventory=inventory; self.selected=(service.count == 1 ? service.first : ports.first)?.source ?? 0; self.busy=false; self.status=ports.isEmpty ? (self.experimentalROMLabel.map{"USB ROM detected: "+$0+". Use Experimental mode for supported ROM FWSC installation."} ?? "No eligible USB MIDI or detected ROM port. Check the Device card and Diagnostics.") : "Select a device and identify it."; self.append("Found \(ports.count) paired MIDI port(s).")
                    if !inventory.isEmpty { self.append(inventory) }
                    for p in ports { self.append("Eligible pair: \(p.name) [IN \(p.source), OUT \(p.destination)]") }
                    if ports.count == 1 || service.count == 1 { self.identify() }
                }
            } catch { DispatchQueue.main.async { self.fail(error) } }
        }
    }
    func identify() {
        guard !busy else { append("Identify ignored: another operation is busy."); return }
        guard let p=ports.first(where:{$0.source == selected}) else { append("Identify blocked: no selected paired MIDI endpoint. Scan again."); status="No selected MIDI endpoint."; return }
        busy=true; detected=nil; consent=false; backupConfirmed=false; status="Reading device identity…"; fraction=nil
        append("Identifying \(p.name) [IN \(p.source), OUT \(p.destination)]")
        work.async {
            do {
                guard let t=self.transport else { throw FXError("Scan devices first.") }; let d = try self.updater(t).detect(p)
                DispatchQueue.main.async { self.detected=d; self.busy=false; self.status=TankProRead.eligible(self.ports,d) ? "Tank Pro identified. Read-only user backups available in Backups." : CubeBabyRead.eligible(self.ports,d) ? "Cube Baby AC identified. Read-only backup available in Backups." : HushResearch.isHushIdentity(d.identity) ? "HUSH-I Pro identified. HUSH Lab is read-only; firmware writes and backups are not qualified." : PadStockRead.eligible(self.ports,d) ? "Pad identified. Read-only firmware extraction is available in Backups." : (TankGBackup.original(d.identity) || TankGBackup.customIdentity(d.identity) || OTA.fm1(d.identity) || OTA.galaxiaNormal(d.identity) || (d.identity=="ota-SDK-Galaxia_900" || d.identity=="ota-Galaxia_002")) ? (d.identity.hasPrefix("ota-") ? "Device is in update mode." : "Device identified.") : "Identity received; firmware updates are not supported for this device." }
            } catch { DispatchQueue.main.async { self.fail(error) } }
        }
    }
    // Enter recovery only; distinct from all privileged backup/install helpers.
    func inspectJieliROM() {
        guard !busy else{return}
        do{jieliROMReport=JieliROMRoute.describe(try JieliUSBInventory.snapshot());append(jieliROMReport)}
        catch{jieliROMReport=error.localizedDescription}
    }
    func requestJieliROMEntry() {
        guard canEnterJieliROM,let d=detected,let route=selectedROMRoute else{return}
        let alert=NSAlert()
        alert.messageText="Enter USB ROM on "+d.identity+"?"
        if d.identity == "HUSH-I-PRO_056" {
            alert.informativeText="EXPERIMENTAL HUSH-I PRO: The FM-1/Galaxia software ROM-entry key is NOT validated on this model. This sends one reboot request only after rechecking the HUSH MIDI identity and unique physical USB location, then watches for 4C4A:8057 at that same location. It may reboot, disconnect, or do nothing. No flash write or automatic retry. Save edits and stop audio; do not format a USB disk."
        } else {
            alert.informativeText="Connect only this physical device directly by USB. Save edits and stop audio/MIDI performance; close other editors. This sends a single reviewed software reboot request and observes the expected USB location and ROM VID/PID. It does not upload a loader, read or write flash, or prove that recovery works with a broken application. Do not initialize or format the USB disk."
        }
        alert.addButton(withTitle:"Enter ROM");alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn,canEnterJieliROM,detected==d else{return}
        var proStock:URL?,proLoader:URL?
        if route.needsTankProInputs {
            // Preserve Tank Studio's existing stock v040 / reviewed loader gate,
            // even though this action never uploads the loader.
            let stock=NSOpenPanel();stock.title="Choose exact original Tank Pro v040 FWSC";stock.canChooseDirectories=false;stock.allowsMultipleSelection=false
            guard stock.runModal() == .OK,let u=stock.url else{return};proStock=u
            let loader=NSOpenPanel();loader.title="Choose reviewed wl83loader.bin";loader.canChooseDirectories=false;loader.allowsMultipleSelection=false
            guard loader.runModal() == .OK,let b=loader.url else{return};proLoader=b
        }
        guard canEnterJieliROM,detected==d else{return}
        let stockInput=proStock,loaderInput=proLoader
        busy=true;consent=false;backupConfirmed=false;fraction=nil;jieliROMReport=""
        status="Rechecking identity and USB recovery capability…";AppDelegate.updating=true
        work.async{
            var sent=false
            do {
                guard let t=self.transport,t.ports()==[d.port],
                      let location=route.preflight(try JieliUSBInventory.snapshot()) else{throw FXError("Require one reviewed normal USB device, one MIDI pair, known physical USB location and no already-connected ROM.")}
                if route.needsTankProInputs {
                    guard let s=stockInput,let b=loaderInput else{throw FXError("Tank Pro stock reference and reviewed loader are required.")}
                    let original=try TankProPhysical.stock(TankProPhysical.readFile(s,exact:TankProPhysical.stockSize,maximum:2_000_000))
                    _=try TankProPhysical.image(TankProPhysical.readFile(b,exact:TankProPhysical.loaderSize,maximum:40_000),config:original.config)
                }
                do {
                    let link=try t.open(d.port);defer{link.close()}
                    if route.needsTankProInputs,try t.tankProHasLumenReply(link){throw FXError("Lumen response detected; stock-only ROM entry blocked.")}
                    guard try self.updater(t).identity(link)==d.identity,t.ports()==[d.port],
                          route.preflight(try JieliUSBInventory.snapshot())==location else{throw FXError("USB location or device identity changed. Scan again.")}
                    // If the host reports a send error the device outcome can still
                    // be unknown. Never retry this reboot automatically.
                    sent=true
                    try link.send(JieliROMRoute.softKey)
                }
                DispatchQueue.main.async{self.detected=nil;self.status="Waiting for "+route.rom.description+" at the original USB port…";self.append("Software ROM request sent once; no loader or flash commands.")}
                let deadline=ProcessInfo.processInfo.systemUptime+20
                while ProcessInfo.processInfo.systemUptime<deadline {
                    let observed=route.inspect(try JieliUSBInventory.snapshot(),at:location,midiCount:t.ports().count)
                    if observed == .conflict{throw FXError("Unexpected USB recovery identity or location. Do not retry blindly.")}
                    if observed == .arrived {
                        DispatchQueue.main.async{
                            self.ports=[];self.selected=0;self.detected=nil;self.busy=false;AppDelegate.updating=false
                            self.jieliROMReport="Observed "+route.rom.description+" at the original port. USB descriptor evidence only; no INQUIRY, loader or flash command. Not independent power-on recovery."
                            self.status="USB ROM observed. Do not format the USB disk.";self.append(self.jieliROMReport)
                        }
                        return
                    }
                    Thread.sleep(forTimeInterval:0.25)
                }
                throw FXError("Expected ROM USB descriptor was not observed within 20 seconds. No automatic retry.")
            }catch{
                let requestMayHaveReachedDevice=sent
                DispatchQueue.main.async{
                    self.detected=nil;self.busy=false;AppDelegate.updating=false
                    self.jieliROMReport=error.localizedDescription
                    self.status=requestMayHaveReachedDevice ? "ROM transition not verified; power-cycle and scan when safe. No flash commands were sent." : "ROM request blocked before sending."
                    self.append(self.jieliROMReport)
                }
            }
        }
    }
    func pickFile() {
        guard !busy else {return}
        let panel=NSOpenPanel();panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        panel.allowedContentTypes=[UTType(filenameExtension:"fwsc") ?? .data,.zip]
        panel.message="Choose a firmware FWSC or ZIP. You can paste its published SHA-256 after opening it."
        guard panel.runModal() == .OK,let url=panel.url else {return}
        openFirmware(url)
    }
    private func clearFirmware() {
        package=nil;firmwareInput=nil;hasFirmwareInput=false;expectedSHA="";fileSHA="";firmwareSource="";filename="";consent=false
    }
    func openFirmware(_ url:URL,expectedSHA:String = "") {
        guard !busy else {return}
        clearFirmware();githubCatalog=nil;githubAssets=[];githubAssetID=0
        self.expectedSHA=expectedSHA;filename=url.lastPathComponent;busy=true;status="Reading firmware and checksum…";fraction=nil
        work.async {
            do {
                let input=try FirmwareInput.open(url)
                self.verifyFirmware(input,expectedSHA:expectedSHA,source:"Local file")
            } catch {DispatchQueue.main.async {self.fail(error)}}
        }
    }
    func verifyExpectedSHA() {
        guard !busy,let input=firmwareInput else {return}
        let expected=expectedSHA,source=firmwareSource
        package=nil;busy=true;status="Verifying SHA-256…";fraction=nil
        work.async {self.verifyFirmware(input,expectedSHA:expected,source:source)}
    }
    private func verifyFirmware(_ input:FirmwareInput,expectedSHA:String,source:String) {
        let sha=backupHash(input.bytes)
        do {
            let p=try input.verified(expectedSHA:expectedSHA,hash:{self.backupHash(Data($0))},experimentalGalaxia:self.experimentalGalaxiaMode)
            var romIssue:String?=nil
            if p.experimentalUserAuthorized {
                do{_ = try p.stereoROMApplication(hash:{self.backupHash(Data($0))})}
                catch{romIssue=error.localizedDescription}
            }
            let issue=romIssue
            DispatchQueue.main.async {
                self.firmwareInput=input;self.hasFirmwareInput=true;self.fileSHA=sha;self.filename=input.name;self.firmwareSource=source
                self.experimentalROMIssue=issue
                self.package=p;self.busy=false;self.status=p.experimentalUserAuthorized ? "Experimental FWSC parsed and SHA-256 verified. Compatibility NOT verified." : "Firmware checksum and compatibility checks passed."
                if CommandLine.arguments.contains("--smoke-test") {AppDelegate.smokeImportVerified=p.trusted}
                self.append("Verified "+input.name+" · "+p.product+" · "+source+" · SHA-256 "+p.sha)
            }
        } catch {
            DispatchQueue.main.async {
                self.firmwareInput=input;self.hasFirmwareInput=true;self.fileSHA=sha;self.filename=input.name;self.firmwareSource=source;self.package=nil
                if error is FirmwareInput.MissingChecksum {self.busy=false;self.status=error.localizedDescription;self.append("Checksum required for "+input.name)}
                else {self.fail(error)}
            }
        }
    }
    func loadGitHub() {
        guard !busy else {return}
        let text=githubURL
        clearFirmware();githubCatalog=nil;githubAssets=[];githubAssetID=0;busy=true;fraction=nil;status="Reading GitHub release assets and checksums…"
        work.async {
            do {
                let source=try GitHubFirmwareSource.parse(text),catalog=try GitHubFirmwareCatalog.load(source)
                if let name=source.assetName,let asset=catalog.assets.first(where:{$0.name==name}) {
                    self.downloadGitHub(catalog,asset)
                } else {
                    DispatchQueue.main.async {
                        self.githubCatalog=catalog;self.githubAssets=catalog.assets;self.busy=false
                        self.status="Choose the firmware asset for your device, then download it."
                    }
                }
            } catch {DispatchQueue.main.async {self.fail(error)}}
        }
    }
    func downloadSelectedGitHubAsset() {
        guard !busy,let catalog=githubCatalog,let asset=catalog.assets.first(where:{$0.id==githubAssetID}) else {return}
        clearFirmware();busy=true;fraction=nil;status="Downloading "+asset.name+"…"
        work.async {self.downloadGitHub(catalog,asset)}
    }
    private func downloadGitHub(_ catalog:GitHubFirmwareCatalog,_ asset:GitHubFirmwareAsset) {
        do {
            let input=try catalog.download(asset)
            self.verifyFirmware(input,expectedSHA:"",source:"GitHub "+catalog.source.owner+"/"+catalog.source.repository+" · "+catalog.tag)
        } catch {DispatchQueue.main.async {self.fail(error)}}
    }
    // HUSH: only operate after the WL82 ROM is already visible. Never send
    // an unverified HUSH reboot/ROM-entry command or firmware write.
    func requestHushROMDump() {
        guard !busy,!flashing else {return}
        let devices: [JieliUSBDevice]
        do { devices = try JieliUSBInventory.snapshot() }
        catch {fail(error);return}
        guard devices.count == 1,
              let romDevice = devices.first,
              romDevice.id == JieliROMRoute.wl82,
              romDevice.location != 0 else {
            status="HUSH ROM dump requires a single WL82 UBOOT device. No ROM-entry command was sent."
            return
        }
        let alert=NSAlert()
        alert.messageText="Read HUSH-I Pro flash in WL82 ROM mode?"
        alert.informativeText=String(format:"Only one USB device was found: WL80 UBOOT 4C4A:8057 at location 0x%08X. The ROM descriptor cannot prove this is a HUSH-I Pro (FM-1 uses the same ID). Confirm this is the HUSH you just placed into ROM, with other JieLi devices unplugged. This experimental RAM reader reads flash twice; it does not erase or program flash.",romDevice.location)
        alert.addButton(withTitle:"Read Flash Twice");alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else{return}
        let panel=NSSavePanel();panel.title="Choose new HUSH flash backup folder";panel.prompt="Create Backup"
        panel.nameFieldStringValue="HUSH-I-PRO_056-rom-backup"
        guard panel.runModal() == .OK,let folder=panel.url else{return}
        do {
            guard !FileManager.default.fileExists(atPath:folder.path) else{throw FXError("Choose a new backup folder.")}
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        }catch{fail(error);return}
        busy=true;fraction=nil;status="Reading HUSH WL82 flash twice…";AppDelegate.updating=true
        work.async {
            do {
                guard try JieliUSBInventory.snapshot() == devices else {
                    throw FXError("WL82 ROM device changed; backup stopped.")
                }
                let runner=try BackupRunner()
                try runner.run(["--check-output","--output",folder.path,"--identity","HUSH-I-PRO_056"],administrator:true)
                try runner.run(["--dump","--capture-rom","--output",folder.path,"--identity","HUSH-I-PRO_056"],administrator:true) { event in
                    if event["event"] as? String == "progress" {
                        DispatchQueue.main.async {
                            self.fraction=event["fraction"] as? Double
                            self.status=event["message"] as? String ?? "Reading HUSH flash…"
                        }
                    }
                }
                DispatchQueue.main.async {
                    self.busy=false;self.fraction=1;AppDelegate.updating=false
                    self.status="HUSH flash read twice; see backup folder and SHA-256 manifest."
                    NSWorkspace.shared.open(folder)
                }
            }catch{DispatchQueue.main.async{self.fail(error)}}
        }
    }
    func chooseGalaxiaBackup() {
        guard !busy else{return}
        let panel=NSOpenPanel();panel.title="Choose Original Stereo Pedal Backup"
        panel.message="Select the native backup folder (preferred) or original V04 .bin from gx_flash.py backup."
        panel.canChooseDirectories=true;panel.canChooseFiles=true;panel.allowsMultipleSelection=false
        guard panel.runModal() == .OK,let url=panel.url else{return}
        galaxiaBackup=nil;stereoSession=nil;stereoCrossflashAuthorization=nil;stereoResumeTicket=nil;busy=true;status="Verifying stereo-pedal original backup…"
        work.async{
            do {
                let b=try GalaxiaBackupEvidence.verify(url,hash:self.backupHash)
                DispatchQueue.main.async{
                    self.galaxiaBackup=b;self.busy=false;self.status="Original "+b.identity+" backup checked. Confirm physical ownership before flashing."
                    self.append("Stereo-pedal backup verified: "+b.identity+" · 1 MiB · SHA-256 "+b.sha256)
                }
            } catch {DispatchQueue.main.async{self.fail(error)}}
        }
    }
    func requestStereoBackup() {
        guard canBackUpStereo,let d=detected,let route=JieliROMRoute.profile(d.identity) else{return}
        let alert=NSAlert();alert.messageText="Preserve original "+d.identity+"?"
        alert.informativeText="Connect only this physical pedal. The reader enters WL82 ROM at the original USB location, uploads the reviewed RAM reader, checks chip key and flash ID, and captures all 1 MiB twice. It sends no flash erase/write command. The raw images and private manifest stay in your chosen folder. Ignore disk-initialization prompts. Power-cycle only after capture stops."
        alert.addButton(withTitle:"Back Up Original Flash");alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn,canBackUpStereo,detected==d else{return}
        let panel=NSSavePanel();panel.title="Save Original Stereo Pedal Backup";panel.prompt="Back Up"
        panel.directoryURL=FileManager.default.homeDirectoryForCurrentUser
        let date=DateFormatter();date.dateFormat="yyyyMMdd-HHmmss"
        panel.nameFieldStringValue=d.identity.replacingOccurrences(of:" ",with:"-")+"-original-"+date.string(from:Date())
        guard panel.runModal() == .OK,let folder=panel.url,canBackUpStereo,detected==d else{return}
        do {
            guard !FileManager.default.fileExists(atPath:folder.path) else{throw FXError("Choose a new private backup folder.")}
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        }catch{fail(error);return}
        busy=true;fraction=nil;AppDelegate.updating=true;status="Checking original stereo pedal…"
        work.async{
            var assertion:IOPMAssertionID=0
            let result=IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"Pocket Updater stereo backup" as CFString,&assertion)
            guard result==kIOReturnSuccess else{DispatchQueue.main.async{self.fail(FXError("Could not prevent sleep; backup not started."))};return}
            defer{IOPMAssertionRelease(assertion)}
            var inROM=false
            do {
                guard let t=self.transport,t.ports()==[d.port] else{throw FXError("Connect only the identified stereo pedal.")}
                let runner=try BackupRunner(),usb=try self.stereoNormalUSB(d.identity)
                let serialSHA=try self.stereoSerialHash(usb)
                let suffix=["--output",folder.path,"--identity",d.identity,"--location",String(usb.location),"--serial-sha256",serialSHA]
                try runner.run(["--preflight"],nativeUSB:true)
                try runner.run(["--gx-check-output"]+suffix,administrator:true)
                do {
                    let l=try t.open(d.port);defer{l.close()}
                    guard try self.updater(t).identity(l)==d.identity,t.ports()==[d.port],
                          try self.stereoNormalUSB(d.identity)==usb else{throw FXError("Stereo-pedal identity or USB descriptor changed.")}
                    inROM=true;try l.send(JieliROMRoute.softKey)
                }
                let deadline=ProcessInfo.processInfo.systemUptime+20
                var observed=false
                while ProcessInfo.processInfo.systemUptime<deadline {
                    let state=route.inspect(try JieliUSBInventory.snapshot(),at:usb.location,midiCount:t.ports().count)
                    if state == .conflict{throw FXError("Unexpected USB ROM transition; no capture started.")}
                    if state == .arrived{observed=true;break}
                    Thread.sleep(forTimeInterval:0.25)
                }
                guard observed else{throw FXError("Expected WL82 ROM did not appear at the original USB location.")}
                DispatchQueue.main.async{self.detected=nil;self.status="Authorize read-only stereo-pedal ROM backup…"}
                try runner.run(["--gx-dump"]+suffix,administrator:true){o in
                    if o["event"] as? String=="progress" {
                        let f=o["fraction"] as? Double,message=o["message"] as? String ?? "Reading stereo pedal…"
                        DispatchQueue.main.async{self.fraction=f;self.status=message}
                    }
                }
                let b=try GalaxiaBackupEvidence.verify(folder,hash:self.backupHash)
                guard b.identity==d.identity,b.nativeManifest?.usb_serial_sha256==serialSHA else{throw FXError("Native original-backup identity mismatch.")}
                DispatchQueue.main.async{
                    self.galaxiaBackup=b;self.stereoSession=nil;self.stereoResumeTicket=nil;self.busy=false;self.fraction=1;AppDelegate.updating=false
                    self.status="Original 1 MiB captured twice and verified. Keep a second private copy. Power-cycle and scan again."
                    self.append("Stereo-pedal native backup verified: "+b.identity+" · SHA-256 "+b.sha256)
                    NSWorkspace.shared.open(folder)
                }
            }catch{
                let entered=inROM
                DispatchQueue.main.async{
                    self.fail(error);if entered{self.detected=nil;self.append("Capture stopped; raw/partial files retained. Power-cycle only after the helper has stopped.")}
                }
            }
        }
    }
    // Native bounded restore of this physical stereo pedal's original capture.
    // Already-entered ROM is accepted only at the original backup's USB port.
    private func stereoROMRestoreLocation(_ b:GalaxiaBackupEvidence)throws->UInt32 {
        let all=try JieliUSBInventory.snapshot()
        let known=all.filter{JieliROMRoute.knownNormal.contains($0.id) || JieliROMRoute.romIDs.contains($0.id)}
        guard let m=b.nativeManifest,known.count==1,let rom=known.first,
              rom.id==JieliROMRoute.wl82,rom.location==m.usb_location,rom.location != 0,
              all.filter({$0.location==rom.location}).count==1 else {
            throw FXError("For an already-entered WL82 ROM, reconnect only the original pedal at the USB port recorded in its native backup.")
        }
        return rom.location
    }
    var stereoRestoreBlocker:String? {
        if busy{return "An operation is in progress."}
        guard let b=galaxiaBackup,b.nativeManifest != nil else{return "Choose the original native dual-read backup folder to restore stock."}
        if let d=detected,ports==[d.port],
           OTA.galaxiaSDK(d.identity) || d.identity==b.identity {return nil}
        if ports.isEmpty,(try? stereoROMRestoreLocation(b)) != nil {return nil}
        return "Identify the SDK or original stock device, or observe its WL82 ROM at the original backup USB port."
    }
    func requestStereoRestore() {
        guard stereoRestoreBlocker==nil,let b=galaxiaBackup,let manifest=b.nativeManifest else{return}
        let d=detected
        let alert=NSAlert();alert.messageText="Restore original "+b.identity+"?"
        alert.informativeText="Only restore this physical pedal's own known-working native backup. The SDK identity is shared by both models; ownership cannot be inferred. Restore preserves the boot head and factory-key sector, requires both to match the original, reads current flash twice and saves a verified rollback before any erase, then reads the entire restored flash twice. Keep USB/power connected, mute external audio and ignore any disk initialization prompt. After verified completion, power-cycle and identify stock. Experimental native path; independent cold recovery is not proven."
        let field=NSTextField(frame:NSRect(x:0,y:0,width:240,height:24));field.placeholderString="Type RESTORE"
        alert.accessoryView=field;alert.addButton(withTitle:"Restore Original Stock");alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn,field.stringValue=="RESTORE",stereoRestoreBlocker==nil,galaxiaBackup==b,detected==d else{return}
        let panel=NSSavePanel();panel.title="Save Pre-Restore Rollback";panel.prompt="Save and Restore"
        panel.directoryURL=FileManager.default.homeDirectoryForCurrentUser
        let date=DateFormatter();date.dateFormat="yyyyMMdd-HHmmss"
        panel.nameFieldStringValue="Stereo-before-restore-"+date.string(from:Date())
        guard panel.runModal() == .OK,let folder=panel.url,stereoRestoreBlocker==nil,detected==d,galaxiaBackup==b else{return}
        do{
            guard !FileManager.default.fileExists(atPath:folder.path) else{throw FXError("Choose a new private rollback folder.")}
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        }catch{fail(error);return}
        busy=true;flashing=true;AppDelegate.updating=true;fraction=nil;status="Checking original backup and restore destination…"
        work.async{
            var assertion:IOPMAssertionID=0
            let result=IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"Pocket Updater stereo raw restore" as CFString,&assertion)
            guard result==kIOReturnSuccess else{DispatchQueue.main.async{self.fail(FXError("Could not prevent sleep; no restore started."))};return}
            defer{IOPMAssertionRelease(assertion)}
            var inROM=d==nil
            do{
                guard try GalaxiaBackupEvidence.verify(b.url,hash:self.backupHash)==b else{throw FXError("Original backup changed.")}
                let runner=try BackupRunner(),location:UInt32
                if let d=d {
                    let usb=try self.stereoNormalUSB(d.identity);location=usb.location
                    if OTA.galaxiaStock(d.identity) {
                        guard d.identity==b.identity,try self.stereoSerialHash(usb)==manifest.usb_serial_sha256 else{throw FXError("Stock identity or original USB serial differs.")}
                    }
                } else {location=try self.stereoROMRestoreLocation(b)}
                let suffix=["--source",b.url.path,"--output",folder.path,"--sha256",b.sha256,"--location",String(location)]
                try runner.run(["--gx-check-restore"]+suffix,administrator:true)
                if let d=d {
                    guard let t=self.transport,t.ports()==[d.port],let route=JieliROMRoute.profile(d.identity) else{throw FXError("Identify exactly one stereo pedal.")}
                    let link=try t.open(d.port)
                    do{
                        defer{link.close()}
                        guard try self.updater(t).identity(link)==d.identity,t.ports()==[d.port],
                              try self.stereoNormalUSB(d.identity).location==location else{throw FXError("Stereo pedal identity or USB location changed.")}
                        inROM=true;try link.send(JieliROMRoute.softKey)
                    }
                    let deadline=ProcessInfo.processInfo.systemUptime+20
                    var arrived=false
                    while ProcessInfo.processInfo.systemUptime<deadline {
                        let state=route.inspect(try JieliUSBInventory.snapshot(),at:location,midiCount:t.ports().count)
                        if state == .conflict{throw FXError("Unexpected USB ROM transition; no restore started.")}
                        if state == .arrived{arrived=true;break}
                        Thread.sleep(forTimeInterval:0.25)
                    }
                    guard arrived else{throw FXError("Expected WL82 ROM did not appear at the verified port. No automatic retry.")}
                } else {
                    guard try self.stereoROMRestoreLocation(b)==location else{throw FXError("ROM USB location changed.")}
                }
                DispatchQueue.main.async{self.detected=nil;self.status="Authorize stereo restore and rollback capture…"}
                try runner.run(["--gx-restore"]+suffix,administrator:true){o in
                    if o["event"] as? String=="progress" {
                        let f=o["fraction"] as? Double,message=o["message"] as? String ?? "Restoring stereo pedal…"
                        DispatchQueue.main.async{self.fraction=f;self.status=message}
                    }
                    if o["event"] as? String=="rollback_saved"{DispatchQueue.main.async{self.append("Matching protected flash regions; two current reads preserved before writing.")}}
                }
                DispatchQueue.main.async{
                    self.busy=false;self.flashing=false;AppDelegate.updating=false;self.fraction=1
                    self.detected=nil;self.ports=[];self.stereoSession=nil;self.stereoResumeTicket=nil
                    self.status="Original flash verified twice. Power-cycle, then Scan and verify "+b.identity+"."
                    self.append("Stereo original stock raw readback matched: "+b.sha256+"; rollback: "+folder.path)
                    NSWorkspace.shared.open(folder)
                }
            }catch{
                let entered=inROM
                DispatchQueue.main.async{
                    self.fail(error)
                    if entered{self.detected=nil;self.append("Restore stopped; keep power connected. Do not format, power-cycle or retry blindly. Inspect diagnostics and rollback.")}
                }
            }
        }
    }
    func requestFirmwareUpdate() {
        if experimentalGalaxiaMode {
            guard canUpdate,let p=package else{return}
            if let rom=scannedStereoROM {requestExperimentalROM(p,rom:rom)}
            else if let d=detected {requestExperimentalMIDI(p,device:d)}
            return
        }
        guard canUpdate,let d=detected,let p=package else{return}
        stereoCrossflashAuthorization=nil
        if p.isGalaxia,let b=galaxiaBackup,(p.experimentalGalaxia || b.needsCrossflashConsent(p,device:d.identity)) {
            let alert=NSAlert();alert.messageText="Experimental stereo-pedal conversion?"
            alert.informativeText="Original backup: "+b.identity+". Running firmware: "+d.identity+". Target: "+p.product+". You are converting this physical pedal, not performing an ordinary stock update. Stock firmware may interpret settings differently. Keep the original raw backup private, lower audio output and leave USB/power connected. The SDK bridge and exact stock image do not prove this conversion on your unit. Raw restoration uses the native bounded restore action or the documented upstream ROM tool."
            alert.addButton(withTitle:"Review and Continue");alert.addButton(withTitle:"Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else{return}
            let final=NSAlert()
            final.messageText=p.experimentalGalaxia ? "Authorize UNREVIEWED experimental flash" : "Confirm stereo-pedal crossflash"
            final.informativeText="Running: "+d.identity+". Target: "+p.product+". Firmware SHA-256: "+p.sha+". Loader SHA-256: "+p.loaderHash+". Original native backup: "+b.identity+". "+(p.experimentalGalaxia ? "YOU, not the updater, assert compatibility. This package is unreviewed and may be reconstructed or archive-only. Loader execution may brick the device; recovery is not guaranteed. No flash readback is promised. " : "")
            final.addButton(withTitle:"Authorize Crossflash")
            final.addButton(withTitle:"Cancel")
            guard final.runModal() == .alertFirstButtonReturn,canUpdate,detected==d,package?.sha==p.sha,galaxiaBackup==b else{return}
            stereoCrossflashAuthorization=p.sha
        }
        confirm=true
    }
    private func confirmExperimental(_ p:FirmwarePackage,target:String,details:String)->Bool {
        let alert=NSAlert();alert.alertStyle = .critical
        alert.messageText="Authorize experimental firmware transfer?"
        alert.informativeText="Target: "+target+"\nPackage: "+p.product+"\nFWSC SHA-256: "+p.sha+"\nLoader SHA-256: "+p.loaderHash+"\n\n"+details+"\n\nCompatibility is your decision. Firmware may not boot or may overwrite data. Recovery is not guaranteed. Connect only the intended physical device, mute audio, and keep power and USB connected."
        let field=NSTextField(frame:NSRect(x:0,y:0,width:240,height:24));field.placeholderString="Type FLASH"
        alert.accessoryView=field;alert.addButton(withTitle:"Flash Experimental");alert.addButton(withTitle:"Cancel")
        return alert.runModal() == .alertFirstButtonReturn && field.stringValue=="FLASH"
    }
    private func requestExperimentalMIDI(_ p:FirmwarePackage,device d:Detected) {
        guard confirmExperimental(p,target:d.identity+" · "+d.port.name,details:"USB MIDI OTA uses the device's existing updater protocol. No firmware model allowlist or same-model backup requirement is applied in this mode. Keep an independent recovery backup. This operation does not create one. Only resume a loader you intentionally selected."),
              canUpdate,experimentalGalaxiaMode,detected==d,package?.sha==p.sha else{return}
        busy=true;flashing=true;AppDelegate.updating=true;fraction=nil;status="Rechecking experimental MIDI target…"
        work.async{
            var assertion:IOPMAssertionID=0
            let result=IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"Pocket Updater experimental MIDI" as CFString,&assertion)
            guard result==kIOReturnSuccess else{DispatchQueue.main.async{self.fail(FXError("Could not prevent sleep; no update started."))};return}
            defer{IOPMAssertionRelease(assertion)}
            do {
                guard let t=self.transport else{throw FXError("MIDI transport unavailable. Scan again.")}
                let id=try self.updater(t).experimentalUpdate(p,d)
                DispatchQueue.main.async {
                    self.busy=false;self.flashing=false;AppDelegate.updating=false;self.detected=nil;self.stereoSession=nil;self.stereoResumeTicket=nil
                    self.status="Restart observed: "+id+(id==p.product ? "." : " (does not match package identity "+p.product+").")+" Scan to reconnect. No flash readback."
                    self.fraction=1
                }
            }catch{DispatchQueue.main.async{self.detected=nil;self.fail(error);self.append("Keep power connected. Scan to determine whether OTA or ROM is present. No automatic retry.")}}
        }
    }
    private func requestExperimentalROM(_ p:FirmwarePackage,rom:JieliUSBDevice) {
        guard let b=galaxiaBackup,let input=firmwareInput,
              confirmExperimental(p,target:"WL82 ROM "+rom.id.description+" · "+String(format:"0x%08X",rom.location),details:"Use the native WL82 writer, not the FWSC's MIDI loader. The supported stereo application interval 0x4000–0x7BFFF is installed; boot head and factory data are preserved. Live flash geometry and protected regions must match your original backup. Two full pre-write reads are saved, then two full readbacks verify the target. Leave the pedal in ROM until the result is reported."),
              canUpdate,experimentalGalaxiaMode,package?.sha==p.sha,galaxiaBackup==b,scannedStereoROM==rom else{return}
        let panel=NSSavePanel();panel.title="Save Pre-Install ROM Rollback";panel.prompt="Save and Flash"
        panel.directoryURL=FileManager.default.homeDirectoryForCurrentUser
        let date=DateFormatter();date.dateFormat="yyyyMMdd-HHmmss";panel.nameFieldStringValue="Stereo-before-fwsc-"+date.string(from:Date())
        guard panel.runModal() == .OK,let folder=panel.url,canUpdate,package?.sha==p.sha,galaxiaBackup==b,scannedStereoROM==rom else{return}
        do {
            guard !FileManager.default.fileExists(atPath:folder.path) else{throw FXError("Choose a new private rollback folder.")}
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        }catch{fail(error);return}
        busy=true;flashing=true;AppDelegate.updating=true;fraction=nil;status="Rechecking ROM device and FWSC…"
        work.async {
            var assertion:IOPMAssertionID=0
            let result=IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"Pocket Updater experimental ROM" as CFString,&assertion)
            guard result==kIOReturnSuccess else{DispatchQueue.main.async{self.fail(FXError("Could not prevent sleep; no ROM install started."))};return}
            defer{IOPMAssertionRelease(assertion)}
            let stage=FileManager.default.temporaryDirectory.appendingPathComponent("pocket-fwsc-"+UUID().uuidString,isDirectory:true)
            do {
                guard let t=self.transport,t.ports().isEmpty,
                      self.singleStereoROM(try JieliUSBInventory.snapshot())==rom,
                      try GalaxiaBackupEvidence.verify(b.url,hash:self.backupHash)==b,
                      self.backupHash(input.bytes)==p.sha else{throw FXError("ROM target, original backup or package changed. Scan again.")}
                _=try p.stereoROMApplication(hash:{self.backupHash(Data($0))})
                try FileManager.default.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                defer{try? FileManager.default.removeItem(at:stage)}
                let fwsc=stage.appendingPathComponent("selected.fwsc");try input.bytes.write(to:fwsc,options:.atomic)
                let runner=try BackupRunner()
                let args=["--gx-install-fwsc","--source",b.url.path,"--output",folder.path,"--fwsc",fwsc.path,"--sha256",p.sha,"--location",String(rom.location)]
                DispatchQueue.main.async{self.status="Authorize native ROM install and rollback capture…"}
                try runner.run(args,administrator:true){o in
                    if o["event"] as? String=="progress" {
                        let f=o["fraction"] as? Double,message=o["message"] as? String ?? "ROM FWSC install…"
                        DispatchQueue.main.async{self.fraction=f;self.status=message}
                    }
                    if o["event"] as? String=="rollback_saved"{DispatchQueue.main.async{self.append("Two matching rollback reads saved; protected regions match original.")}}
                }
                DispatchQueue.main.async {
                    self.busy=false;self.flashing=false;AppDelegate.updating=false;self.detected=nil;self.ports=[];self.scanUSBDevices=[];self.stereoSession=nil;self.stereoResumeTicket=nil
                    self.fraction=1;self.status="ROM application installed; two full flash readbacks matched. Power-cycle, then Scan to check actual boot."
                    self.append("Experimental ROM install verified: "+p.sha+"; rollback: "+folder.path)
                    NSWorkspace.shared.open(folder)
                }
            }catch{DispatchQueue.main.async{self.detected=nil;self.fail(error);self.append("ROM install stopped. Keep power connected. Preserve rollback folder: "+folder.path)}}
        }
    }
    func chooseFM1Recovery() {
        guard !busy else {return}
        let panel=NSOpenPanel();panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        panel.allowedContentTypes=[UTType(filenameExtension:"fwsc") ?? .data]
        guard panel.runModal() == .OK,let url=panel.url else {return}
        fm1Recovery=nil;busy=true;status="Verifying FM-1 recovery FWSC…"
        work.async {
            do {
                let r=try FM1Recovery.verify(url,hash:self.backupHash)
                DispatchQueue.main.async {self.fm1Recovery=r;self.busy=false;self.status="FM-1 recovery file verified.";self.append("FM-1 recovery: "+r.identity+" · SHA-256 "+r.sha)}
            } catch {DispatchQueue.main.async {self.fail(error)}}
        }
    }
    func restoreRememberedBackup() {
        guard !busy,let path=UserDefaults.standard.string(forKey:"RecoveryBackupPath"),
              let sha=UserDefaults.standard.string(forKey:"RecoveryBackupSHA") else {return}
        do {
            let b=try BackupEvidence.verify(folder:URL(fileURLWithPath:path),hash:backupHash)
            guard b.sha256==sha else {throw FXError("Remembered recovery backup changed.")}
            backup=b;append("Reused recovery backup: "+b.identity)
        } catch {backup=nil;append("Remembered recovery backup unavailable: "+error.localizedDescription)}
    }
    func forgetRecoveryBackup() {
        guard !busy else {return}
        UserDefaults.standard.removeObject(forKey:"RecoveryBackupPath")
        UserDefaults.standard.removeObject(forKey:"RecoveryBackupSHA")
        backup=nil
    }
    var stockRestoreBlocker:String? {
        if busy{return "An operation is in progress."}
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion>=14 else{return "Requires macOS 14+."}
        guard let d=detected,OTA.fm1Custom(d.identity),ports==[d.port] else{return "Identify one FM-1 running custom firmware."}
        guard let b=fm1Backup,b.identity==d.identity,b.flashID=="0x856014",
              b.unitID.range(of:"^[0-9a-f]{16}$",options:.regularExpression) != nil else{return "Back up this FM-1 or verify its existing full backup in Backups. First-chip P25Q80 only in this version."}
        return nil
    }
    func requestStockRestore() {
        guard stockRestoreBlocker==nil,let d=detected,let b=fm1Backup else{return}
        let panel=NSOpenPanel();panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        panel.allowedContentTypes=[UTType(filenameExtension:"fwsc") ?? .data]
        panel.title="Choose Official FM-1 V15 or V16 FWSC"
        guard panel.runModal() == .OK,let url=panel.url else{return}
        let stock:FM1Recovery
        do {
            stock=try FM1Recovery.verify(url,hash:backupHash)
            guard FM1StockRestore.permits(device:d.identity,backup:b,stock:stock) else{throw FXError("Choose exact official V15 or V16, not a custom package.")}
        } catch {fail(error);return}
        let alert=NSAlert()
        alert.messageText="Restore M-VAVE "+(stock.identity=="FM-1_015" ? "V15" : "V16")+"?"
        alert.informativeText="This switches firmware and may overwrite the stock boot area, projects, settings and samples. V15 also replaces all four voice banks with factory voices. Confirm the verified backup is from this physical FM-1; the MIDI identity does not prove its unique unit ID. The device may refuse a stock package if its bootloader differs. No compatibility bypass is used. Keep power and USB connected; do not unplug or quit."
        alert.addButton(withTitle:"Restore Official Firmware");alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else{return}
        busy=true;flashing=true;AppDelegate.updating=true;fraction=0;status="Rechecking stock firmware and FM-1 backup…"
        work.async {
            var assertion:IOPMAssertionID=0
            let result=IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"Pocket Updater FM-1 stock restore" as CFString,&assertion)
            guard result==kIOReturnSuccess else{DispatchQueue.main.async{self.fail(FXError("Could not prevent sleep; no restore started."))};return}
            defer{IOPMAssertionRelease(assertion)}
            do {
                guard try FM1BackupEvidence.verify(folder:b.directory,hash:self.backupHash)==b,
                      try FM1Recovery.verify(stock.url,hash:self.backupHash)==stock else{throw FXError("Backup or firmware changed.")}
                guard let t=self.transport,t.ports()==[d.port] else{throw FXError("MIDI device set changed.")}
                let l=try t.open(d.port)
                do{defer{l.close()};guard try self.updater(t).identity(l)==d.identity else{throw FXError("FM-1 identity changed.")}}
                DispatchQueue.main.async{self.append("Official FM-1 restore selected: "+stock.identity+"; verified backup rechecked.")}
                try FM1StockRestore.run(stock:stock,device:d.identity,backup:b){o in
                    if o["event"] as? String=="progress" {
                        let f=o["fraction"] as? Double;let msg=o["message"] as? String ?? "Restoring stock firmware…"
                        DispatchQueue.main.async{self.fraction=f;self.status=msg}
                    }
                    if o["event"] as? String=="firmware_installed"{DispatchQueue.main.async{self.append("Official restart identity confirmed; checking remaining restore steps.")}}
                }
                DispatchQueue.main.async{
                    self.busy=false;self.flashing=false;AppDelegate.updating=false;self.detected=nil;self.fraction=1
                    self.status="Official firmware restored: "+stock.identity+". Scan again."
                    self.append("Stock restore completed: "+stock.identity)
                }
            } catch {DispatchQueue.main.async{
                self.detected=nil;self.fail(error)
                self.append("Restore stopped. Keep the FM-1 powered; reidentify before further action. Do not retry with a different package in loader mode.")
            }}
        }
    }
    var rawRestoreBlocker:String? {
        guard canBackUpFM1 else{return "Identify one normal-mode FM-1 on macOS 14+."}
        guard let b=fm1Backup,b.unitID.range(of:"^[0-9a-f]{16}$",options:.regularExpression) != nil,
              b.unitID != "0000000000000000",b.unitID != "ffffffffffffffff" else {
            return "Verify a full FM-1 backup with its physical unit ID first."
        }
        return nil
    }
    func requestRawRestore() {
        guard rawRestoreBlocker==nil,let d=detected,let b=fm1Backup else{return}
        let alert=NSAlert();alert.messageText="Restore complete FM-1 flash?"
        alert.informativeText="This overwrites the connected FM-1 with the selected 1 MiB snapshot, including bootloader, firmware, sounds, settings and factory data if changed. The actual flash unit ID, key and chip must match the backup before any flash write. A fresh rollback backup is saved and checked first. Only restore a snapshot known to have booted correctly; raw read verification does not guarantee its internal application CRCs or bootability. Keep the device charged and connected; do not power off if a write fails. The entire result is read twice and checked against the selected backup."
        alert.addButton(withTitle:"Restore Known-Working Snapshot");alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else{return}
        let panel=NSSavePanel();panel.title="Save Pre-Restore Rollback Backup";panel.prompt="Save and Restore"
        panel.canCreateDirectories=true;panel.directoryURL=FileManager.default.homeDirectoryForCurrentUser
        let date=DateFormatter();date.dateFormat="yyyyMMdd-HHmmss"
        panel.nameFieldStringValue="FM1-before-restore-"+date.string(from:Date())
        guard panel.runModal() == .OK,let folder=panel.url,rawRestoreBlocker==nil else{return}
        do{
            guard !FileManager.default.fileExists(atPath:folder.path) else{throw FXError("Select a new rollback folder.")}
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            guard (try folder.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0)>=40*1024*1024 else{throw FXError("At least 40 MB free is required.")}
        }catch{fail(error);return}
        busy=true;flashing=true;AppDelegate.updating=true;fraction=nil;status="Checking selected backup and rollback destination…"
        work.async{
            var assertion:IOPMAssertionID=0
            let result=IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"Pocket Updater FM-1 raw restore" as CFString,&assertion)
            guard result==kIOReturnSuccess else{DispatchQueue.main.async{self.fail(FXError("Could not prevent sleep; no restore started."))};return}
            defer{IOPMAssertionRelease(assertion)}
            var entered=false
            do{
                guard try FM1BackupEvidence.verify(folder:b.directory,hash:self.backupHash)==b else{throw FXError("Selected backup changed.")}
                let runner=try BackupRunner()
                try runner.run(["--fm1-preflight"],nativeUSB:true)
                let suffix=["--output",folder.path,"--identity",d.identity]
                try runner.run(["--fm1-check-output"]+suffix,administrator:true)
                guard let t=self.transport,t.ports()==[d.port] else{throw FXError("Connect only the identified FM-1.")}
                do{
                    let link=try t.open(d.port);defer{link.close()}
                    guard try self.updater(t).identity(link)==d.identity else{throw FXError("Device identity changed.")}
                    try runner.run(["--fm1-preflight"],nativeUSB:true)
                    try link.send([0xf0,0x22,0x24,0x35,0x7d,0xf7]);entered=true
                }
                DispatchQueue.main.async{self.detected=nil;self.status="Authorize USB restore; checking physical unit ID…"}
                try runner.run(["--fm1-restore"]+suffix+["--source",b.directory.path,"--sha256",b.sha256],administrator:true){o in
                    let kind=o["event"] as? String
                    if kind=="progress" {
                        let f=o["fraction"] as? Double;let msg=o["message"] as? String ?? "Restoring…"
                        DispatchQueue.main.async{self.fraction=f;self.status=msg}
                    }
                    if kind=="rollback_saved"{
                        let count=o["sectors"] as? Int ?? 0
                        DispatchQueue.main.async{self.append("Same physical unit verified; rollback saved; "+String(count)+" sectors planned.")}
                    }
                    if let details=o["details"],let data=try? JSONSerialization.data(withJSONObject:details,options:[.sortedKeys]),let s=String(data:data,encoding:.utf8){
                        DispatchQueue.main.async{self.append("FM1Kit restore: "+s)}
                    }
                }
                let rollback=try FM1BackupEvidence.verify(folder:folder,hash:self.backupHash)
                guard rollback.unitID==b.unitID,rollback.flashID==b.flashID else{throw FXError("Rollback metadata mismatch.")}
                DispatchQueue.main.async{
                    self.busy=false;self.flashing=false;AppDelegate.updating=false;self.fraction=1
                    self.status="Full flash restore verified. Switch FM-1 off and on, then identify."
                    self.append("Full restore verified: "+b.sha256+"; rollback: "+folder.path)
                    NSWorkspace.shared.open(folder)
                }
            }catch{
                let wasInROM=entered
                DispatchQueue.main.async{
                    self.fail(error)
                    if wasInROM{
                        self.detected=nil
                        self.append("Restore stopped. Keep FM-1 powered; do not power-cycle after a failed write. Inspect diagnostics and rollback folder "+folder.path)
                    }
                }
            }
        }
    }
    var tankBackup:BackupEvidence? {
        guard let b=backup,TankGBackup.supported(b.identity) else{return nil}
        return b
    }
    var canInstallGHR:Bool {
        guard !busy,let d=detected,let b=tankBackup else{return false}
        return ports==[d.port] && TankGBackup.sameProfile(d.identity,b.identity)
    }
    var canRestoreTank:Bool {
        guard !busy,let b=tankBackup else{return false}
        if let d=detected{return ports==[d.port] && (TankGBackup.sameProfile(d.identity,b.identity) || TankGBackup.customIdentity(d.identity))}
        return ports.isEmpty // privileged helper must independently find one matching ROM device
    }
    func requestTankJob(restore:Bool,testStock:Bool=false) {
        guard (testStock ? (restore && canInstallGHR) : (restore ? canRestoreTank : canInstallGHR)),let b=tankBackup else{return}
        let d=detected
        let alert=NSAlert()
        alert.messageText=testStock ? "Perform a real stock firmware write test?" : (restore ? "Restore this Tank's original application?" : "Install GHR AMBIENT 0.11 on this Tank v2?")
        let explanation:String
        if testStock {
            explanation="This is a REAL experimental erase/program test, not a dry run. The same-unit stock firmware must already be installed exactly. It rewrites only the directory sector and one complete nonblank app.bin sector with their original bytes; final flash must match the pre-write image byte for byte. It does NOT install GHR, rewrite the complete firmware, or prove that independent ROM recovery will work. An interrupted or failed write could prevent boot."
        }else if restore {
            explanation="Restores ONLY the original application area from this same physical unit's verified backup, not VM/settings or the full raw flash. If already in ROM mode, connect only that Tank. If the original application already matches, no flash sectors are rewritten."
        }else{
            explanation="Experimental GHR application installation. GHR upstream was tested on Tank-G v2 097; Tank-B v2 099 has only a verified backup and offline compatibility simulation. Same revision generation is not proof of codec/GPIO compatibility. A failed app may not boot or enter ROM. Recovery from a broken app has not been tested."
        }
        alert.informativeText=explanation+"\n\nThe operation independently checks the original backup, live flash ID, key and protected regions, saves dual pre-write reads, limits writes to the original app area and verifies all sectors and two full readbacks. Keep power and USB connected. If a write fails, do not power-cycle; keep the ROM connection and use the same-unit restore. Confirm that you accept the experimental risk."
        let token=testStock ? "TEST STOCK" : (restore ? "RESTORE" : "INSTALL")
        let field=NSTextField(frame:NSRect(x:0,y:0,width:260,height:24))
        field.placeholderString="Type "+token
        alert.accessoryView=field
        alert.addButton(withTitle:testStock ? "Erase and Reprogram Two Stock Sectors" : (restore ? "Restore Original Application" : "Install GHR Application"))
        alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn,field.stringValue==token else{append("Tank operation cancelled.");return}
        let panel=NSSavePanel();panel.title="Save Tank Pre-Write Rollback";panel.prompt="Save and Continue"
        panel.directoryURL=FileManager.default.homeDirectoryForCurrentUser
        let date=DateFormatter();date.dateFormat="yyyyMMdd-HHmmss"
        panel.nameFieldStringValue="Tank-"+(testStock ? "stock-test-" : (restore ? "restore-" : "GHR-install-"))+date.string(from:Date())
        panel.message="Choose a new private rollback folder. The original backup is not modified."
        guard panel.runModal() == .OK,let folder=panel.url,(testStock ? canInstallGHR : (restore ? canRestoreTank : canInstallGHR)) else{return}
        do {
            guard !FileManager.default.fileExists(atPath:folder.path) else{throw FXError("Choose a new rollback folder.")}
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            guard (try folder.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0)>=40*1024*1024 else{throw FXError("At least 40 MB of free space required.")}
        }catch{fail(error);return}
        busy=true;flashing=true;AppDelegate.updating=true;fraction=nil;status="Rechecking Tank backup and rollback destination…"
        work.async{
            var assertion:IOPMAssertionID=0
            let result=IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"Pocket Updater Tank application operation" as CFString,&assertion)
            guard result==kIOReturnSuccess else{DispatchQueue.main.async{self.fail(FXError("Could not prevent sleep; no write started."))};return}
            defer{IOPMAssertionRelease(assertion)}
            var inROM=d==nil
            do {
                guard try BackupEvidence.verify(folder:b.directory,hash:self.backupHash)==b else{throw FXError("Original backup changed; verify again.")}
                let runner=try BackupRunner()
                let suffix=["--output",folder.path,"--identity",b.identity]
                if let d=d {
                    try runner.run(["--preflight"],nativeUSB:true)
                    try runner.run(["--check-output"]+suffix,administrator:true)
                    guard let t=self.transport,t.ports()==[d.port] else{throw FXError("Disconnect other MIDI hardware.")}
                    let link=try t.open(d.port);defer{link.close()}
                    guard try self.updater(t).identity(link)==d.identity else{throw FXError("Tank identity changed.")}
                    try runner.run(["--preflight"],nativeUSB:true)
                    try link.send([0xf0,0x22,0x24,0x35,0x7d,0xf7]);inROM=true
                }else{
                    guard restore,!testStock,let t=self.transport,t.ports().isEmpty else{throw FXError("Scan with only the Tank in ROM mode before restore.")}
                    try runner.run(["--check-output"]+suffix,administrator:true)
                }
                DispatchQueue.main.async{self.detected=nil;self.status="Authorize native Tank ROM operation; rechecking physical flash…"}
                let command=testStock ? "--tank-test-stock" : (restore ? "--tank-restore" : "--tank-install")
                try runner.run([command]+suffix+["--source",b.directory.path,"--sha256",b.sha256],administrator:true){o in
                    let kind=o["event"] as? String
                    if kind=="progress" {
                        let f=o["fraction"] as? Double,msg=o["message"] as? String ?? "Tank ROM operation…"
                        DispatchQueue.main.async{self.status=msg;self.fraction=f}
                    } else if kind=="rollback_saved" {
                        let n=o["sectors"] as? Int ?? 0
                        DispatchQueue.main.async{self.append("Pre-write dual reads and rollback saved; "+String(n)+" application sectors planned."+(n==0 ? " No physical write necessary." : ""))}
                    } else if kind=="write_started" {
                        DispatchQueue.main.async{self.append("Experimental Tank application write started. Keep device powered.")}
                    }
                }
                DispatchQueue.main.async{
                    self.busy=false;self.flashing=false;AppDelegate.updating=false;self.fraction=1
                    self.status=testStock ? "Two stock sectors erased and reprogrammed; two full readbacks match the pre-write image. Power-cycle, scan, and check original audio." : (restore ? "Original application verified by two full readbacks. Power-cycle, then scan." : "GHR application verified by two full readbacks. Power-cycle, then scan; hardware compatibility is not yet demonstrated.")
                    self.append("Tank application readback verified. Rollback: "+folder.path)
                    NSWorkspace.shared.open(folder)
                }
            }catch{
                let entered=inROM
                DispatchQueue.main.async{self.fail(error)
                    if entered{self.detected=nil;self.append("Tank operation stopped in ROM mode. Keep power and USB connected; do not power-cycle after a failed write. Select the same original backup and use Restore Original Application. Rollback/report: "+folder.path)}
                }
            }
        }
    }

    func requestTankProPhysical() {
        guard !busy else{return}
        let alert=NSAlert();alert.messageText="Back up Tank Pro physical NOR (8 MiB)?"
        alert.informativeText="This is a new, experimental macOS ROM reader, not the Tank B/G helper. Connect only your Tank Pro and enter the WL83 USB ROM bootloader (4C4A:2942) separately. For identified stock v040, Firmware / USB → Enter ROM can request the experimental software entry separately. It does not establish independent power-on recovery or prove untouched stock. If you have not entered ROM, stop here; do not flash a probe just to obtain an untouched stock backup.\n\nYou will select the exact reviewed wl83loader.bin and original v040 stock FWSC. The stock file supplies only the compiled configuration; nothing is flashed. A patched, verified reader is uploaded to volatile RAM and reads the 8 MiB NOR twice (EF4017 Winbond or C84017 GigaDevice). Administrator access is required for raw USB. Ignore any macOS disk-initialization prompt. Keep power connected. No erase, program or restore. If a probe was already installed, its bytes will be in the dump."
        alert.addButton(withTitle:"Continue — Already in ROM")
        alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else{return}
        let loaderPanel=NSOpenPanel();loaderPanel.title="Choose reviewed wl83loader.bin";loaderPanel.canChooseDirectories=false;loaderPanel.allowsMultipleSelection=false
        loaderPanel.message="36,032 bytes · vendor SDK file. It is not bundled."
        guard loaderPanel.runModal() == .OK,let loader=loaderPanel.url else{return}
        let stockPanel=NSOpenPanel();stockPanel.title="Choose original Tank Pro v040 FWSC";stockPanel.canChooseDirectories=false;stockPanel.allowsMultipleSelection=false
        stockPanel.message="Choose your archived exact stock v040 firmware, used only to validate the RAM reader configuration."
        guard stockPanel.runModal() == .OK,let stock=stockPanel.url else{return}
        // Hash and parse the exact assets as the ordinary user before requesting admin access.
        do {
            let config=try TankProPhysical.stock(TankProPhysical.readFile(stock,exact:TankProPhysical.stockSize,maximum:TankProPhysical.stockSize))
            _=try TankProPhysical.image(TankProPhysical.readFile(loader,exact:TankProPhysical.loaderSize,maximum:TankProPhysical.loaderSize),config:config.config)
        }catch{fail(error);return}
        let panel=NSSavePanel();panel.title="Save Tank Pro physical flash backup";panel.prompt="Authorize and Read"
        panel.directoryURL=FileManager.default.homeDirectoryForCurrentUser
        let date=DateFormatter();date.dateFormat="yyyyMMdd-HHmmss"
        panel.nameFieldStringValue="Tank-Pro-Physical-"+date.string(from:Date())
        panel.message="Choose a new private folder, preferably in your home directory (not Desktop, Documents or Downloads)."
        guard panel.runModal() == .OK,let folder=panel.url,!busy else{return}
        do {
            guard !FileManager.default.fileExists(atPath:folder.path) else{throw FXError("Choose a new folder; existing backups are never overwritten.")}
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        }catch{fail(error);return}
        busy=true;fraction=0;detected=nil;tankProPhysicalFolder=nil;AppDelegate.updating=true
        status="Authorize the Tank Pro read-only ROM helper…"
        work.async {
            var assertion:IOPMAssertionID=0
            let result=IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"Pocket Updater Tank Pro NOR backup" as CFString,&assertion)
            guard result==kIOReturnSuccess else{DispatchQueue.main.async{self.fail(FXError("Could not prevent sleep; backup not started."))};return}
            defer{IOPMAssertionRelease(assertion)}
            do {
                if let t=self.transport,!t.ports().isEmpty {throw FXError("Disconnect other USB MIDI hardware and ensure the Tank Pro is already in ROM mode, not normal MIDI.")}
                let runner=try BackupRunner()
                try runner.run(["--tank-pro-dump","--output",folder.path,"--loader",loader.path,"--stock",stock.path],administrator:true){object in
                    if object["event"] as? String=="progress" {
                        let message=object["message"] as? String ?? "Reading Tank Pro NOR…", progress=object["fraction"] as? Double
                        DispatchQueue.main.async{self.status=message;self.fraction=progress}
                    }
                    if let details=object["details"],let data=try? JSONSerialization.data(withJSONObject:details,options:[.sortedKeys]),let s=String(data:data,encoding:.utf8){
                        DispatchQueue.main.async{self.append("WL83: "+s)}
                    }
                }
                let digest=try TankProPhysical.verifyFolder(folder)
                DispatchQueue.main.async {
                    self.busy=false;self.fraction=1;AppDelegate.updating=false;self.tankProPhysicalFolder=folder
                    self.status="Two matching 8 MiB physical NOR reads verified. Scan to check the pedal restarted."
                    self.append("Tank Pro physical flash SHA-256 "+digest+" · "+folder.path)
                    NSWorkspace.shared.open(folder)
                }
            }catch{
                DispatchQueue.main.async{
                    self.fail(error);self.tankProPhysicalFolder=folder
                    self.append("No verified Tank Pro physical backup accepted. Completed and partial files retained at "+folder.path)
                    self.status += " After the helper has stopped, power-cycle the pedal if still in ROM."
                    NSWorkspace.shared.open(folder)
                }
            }
        }
    }

    func verifyTankProPhysical() {
        guard !busy else{return}
        let panel=NSOpenPanel();panel.title="Verify Tank Pro physical backup";panel.canChooseDirectories=true;panel.canChooseFiles=false
        panel.allowsMultipleSelection=false
        guard panel.runModal() == .OK,let folder=panel.url else{return}
        busy=true;fraction=nil;status="Checking both Tank Pro physical flash copies…"
        work.async {
            do {
                let digest=try TankProPhysical.verifyFolder(folder)
                DispatchQueue.main.async{self.busy=false;self.fraction=1;self.tankProPhysicalFolder=folder
                    self.status="Both 8 MiB Tank Pro NOR copies match the recorded SHA-256. Restore is not enabled."
                    self.append("Tank Pro physical backup SHA-256 "+digest)}
            }catch{DispatchQueue.main.async{self.fail(error)}}
        }
    }

    func requestTankProBackup(full: Bool) {
        guard canBackUpTankPro,let d=detected else{return}
        let alert=NSAlert();alert.messageText=full ? "Read Tank Pro user storage?" : "Back Up Tank Pro Presets?"
        alert.informativeText="Connect only your Tank Pro v038/v040 by USB. Close M-EFCS, M-UPGRADE, DAWs and other MIDI tools. Save any edits on the pedal first and leave its controls untouched. This uses identity and read commands only. "+(full ? "Reads the 120 presets, active NAM, 2,796 KiB USR and all three EXT_RESERVED drum/style files twice. Allow roughly 10–15 minutes or more. This is not a physical NOR image and does not include looper NAND." : "Reads the 120 presets, active NAM model and styleuser drum patterns twice. This is not a full user-storage or firmware image.")
        alert.addButton(withTitle:"Read Only");alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else{return}
        let panel=NSSavePanel();panel.title="Save Tank Pro Backup";panel.prompt="Read and Save"
        let date=DateFormatter();date.dateFormat="yyyyMMdd-HHmmss"
        panel.nameFieldStringValue="Tank-Pro-"+(full ? "User-Storage-" : "Quick-")+date.string(from:Date())
        panel.message="Choose a new private backup folder."
        guard panel.runModal() == .OK,let folder=panel.url,canBackUpTankPro else{return}
        guard !FileManager.default.fileExists(atPath:folder.path) else{status="Choose a new folder; existing backups are never overwritten.";return}
        busy=true;tankProBackupFolder=nil;AppDelegate.updating=true;fraction=0;status="Starting Tank Pro read-only backup…"
        work.async {
            var assertion:IOPMAssertionID=0
            let result=IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"Pocket Updater Tank Pro read" as CFString,&assertion)
            guard result == kIOReturnSuccess else{DispatchQueue.main.async{self.fail(FXError("Could not prevent sleep; backup not started."))};return}
            defer{IOPMAssertionRelease(assertion)}
            var created=false
            do {
                guard let t=self.transport else{throw FXError("Scan devices first.")}
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                created=true
                var hashes=[String:String]()
                let capture=try TankProRead.capture(t,d,full:full,preserve:{name,data in
                    let url=folder.appendingPathComponent(name)
                    try data.write(to:url,options:.withoutOverwriting)
                    guard try Data(contentsOf:url)==data else{throw FXError("Saved Tank Pro file failed readback.")}
                    hashes[name]=self.backupHash(data)
                }){message,fraction in
                    DispatchQueue.main.async{self.status=message;self.fraction=fraction}
                }
                guard hashes.count==capture.hashesNeeded else{throw FXError("Incomplete saved capture.")}
                var meta:[String:Any]=["format":"tank-pro-user-read-v1","identity":d.identity,
                    "capture":full ? "usr-ext-and-active-data" : "quick-user-data",
                    "regions":Dictionary(uniqueKeysWithValues:TankProRead.regions(full:full).map{($0.name,$0.size)}),
                    "raw_recovery_image":false,"restore_supported":false,"looper_nand_included":false,
                    "unique_unit_id_verified":false,"read_count":2,"reads_match":true,"sha256":hashes,"captured_at":ISO8601DateFormatter().string(from:Date())]
                if let match=capture.savedPresetsMatchRAM {meta["saved_presets_match_ram"]=match}
                let sums=hashes.sorted{$0.key<$1.key}.map{$0.value+" *"+$0.key}.joined(separator:"\n")+"\n"
                try Data(sums.utf8).write(to:folder.appendingPathComponent("SHA256SUMS.txt"),options:.withoutOverwriting)
                try JSONSerialization.data(withJSONObject:meta,options:[.prettyPrinted,.sortedKeys]).write(to:folder.appendingPathComponent("tank-pro-backup.json"),options:.withoutOverwriting)
                DispatchQueue.main.async {
                    self.tankProBackupFolder=folder;self.busy=false;self.fraction=1;AppDelegate.updating=false
                    self.status="Tank Pro matching user data saved. Not a raw recovery image."
                    self.append("Tank Pro · verified matching reads · "+folder.path)
                    if capture.savedPresetsMatchRAM == false {self.append("Saved USR presets differ from live RAM presets; both retained. Save edits and repeat if needed.")}
                    NSWorkspace.shared.open(folder)
                }
            } catch {
                if created {
                    let explanation="UNVERIFIED diagnostic capture. Not a recovery image.\n"+error.localizedDescription+"\n"
                    try? Data(explanation.utf8).write(to:folder.appendingPathComponent("UNVERIFIED.txt"),options:.withoutOverwriting)
                }
                let retained=created
                DispatchQueue.main.async{self.fail(error)
                    if retained {
                        self.tankProBackupFolder=folder
                        self.append("No verified Tank Pro backup accepted. Completed reads and diagnostic retained at "+folder.path)
                        NSWorkspace.shared.open(folder)
                    }
                }
            }
        }
    }

    func inspectTankProStock() {
        guard !busy else{return}
        let panel=NSOpenPanel();panel.title="Verify Tank Pro stock FWSC";panel.allowsMultipleSelection=false
        panel.canChooseDirectories=false;panel.canChooseFiles=true
        guard panel.runModal() == .OK,let url=panel.url else{return}
        busy=true;fraction=nil;tankProStockResult="";status="Checking Tank Pro stock firmware SHA-256…"
        work.async {
            do {
                let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? -1
                guard size == 1314452 || size == 1326740 else{throw FXError("Not a recognized Tank Pro stock FWSC size. No write permission granted.")}
                let data=try Data(contentsOf:url)
                let digest=self.backupHash(data)
                guard let id=TankProStock.identity(size:data.count,sha256:digest) else{throw FXError("Tank Pro stock checksum not recognized. SHA-256: "+digest)}
                DispatchQueue.main.async {
                    self.busy=false;self.tankProStockResult=id+" · exact stock SHA-256 match\n"+digest
                    self.status="Recognized Tank Pro stock file. Verification only; installation not enabled."
                    self.append(self.tankProStockResult)
                }
            } catch {DispatchQueue.main.async{self.fail(error)}}
        }
    }

    func requestCubeBackup(full:Bool) {
        guard canBackUpCube,let d=detected else{return}
        let alert=NSAlert();alert.messageText=full ? "Read Cube Baby AC firmware memory?" : "Back Up Cube Baby AC Presets and IRs?"
        alert.informativeText="Connect only your Cube Baby AC V0.0.1 by USB and close CubeSuite, DAWs and other MIDI tools. This experimental native MIDI reader sends only identity and read commands. It checks model 0x4FCE, the exact observed memory layout and two matching reads. "+(full ? "The firmware operation reads the reported 512 KiB bank 0 twice and also reads presets and IRs. This is a CPU-visible memory view, NOT a proven physical raw recovery image. It can take several minutes. No firmware or restoration command is enabled." : "This saves the three presets and eight full IR sectors. It is not a firmware or recovery image.")
        alert.addButton(withTitle:"Read Only");alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else{return}
        let panel=NSSavePanel();panel.title="Save Cube Baby AC Backup";panel.prompt="Read and Save"
        let date=DateFormatter();date.dateFormat="yyyyMMdd-HHmmss"
        panel.nameFieldStringValue="Cube-Baby-AC-"+(full ? "Bank0-" : "Presets-IRs-")+date.string(from:Date())
        panel.message="Choose a new private backup folder."
        guard panel.runModal() == .OK,let folder=panel.url,canBackUpCube else{return}
        guard !FileManager.default.fileExists(atPath:folder.path) else{status="Choose a new folder; existing backups are never overwritten.";return}
        busy=true;cubeBackupFolder=nil;AppDelegate.updating=true;fraction=0;status="Starting Cube Baby read-only backup…"
        work.async {
            var assertion:IOPMAssertionID=0
            let result=IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"Pocket Updater Cube Baby read" as CFString,&assertion)
            guard result == kIOReturnSuccess else{DispatchQueue.main.async{self.fail(FXError("Could not prevent sleep; backup not started."))};return}
            defer{IOPMAssertionRelease(assertion)}
            do {
                guard let t=self.transport else{throw FXError("Scan devices first.")}
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                var hashes=[String:String]()
                let files=try CubeBabyRead.capture(t,d,full:full,preserve:{name,data in
                    let url=folder.appendingPathComponent(name)
                    try data.write(to:url,options:.withoutOverwriting)
                    guard try Data(contentsOf:url)==data else{throw FXError("Saved Cube Baby file failed readback.")}
                    hashes[name]=self.backupHash(data)
                }){message,fraction in
                    DispatchQueue.main.async{self.status=message;self.fraction=fraction}
                }
                guard files.count==hashes.count else{throw FXError("Incomplete saved capture.")}
                let meta:[String:Any]=["format":"cube-baby-ac-read-v1","model":"Cube Baby AC","model_id":"0x4FCE","reported_board_version":1,
                    "capture":full ? "bank0-view-and-user-data" : "user-data","expected_bank0_size":CubeBabyRead.size,"raw_recovery_image":false,
                    "unique_unit_id_verified":false,"read_count":2,"reads_match":true,"sha256":hashes,"captured_at":ISO8601DateFormatter().string(from:Date())]
                let sums=hashes.sorted{$0.key<$1.key}.map{$0.value+" *"+$0.key}.joined(separator:"\n")+"\n"
                try Data(sums.utf8).write(to:folder.appendingPathComponent("SHA256SUMS.txt"),options:.withoutOverwriting)
                try JSONSerialization.data(withJSONObject:meta,options:[.prettyPrinted,.sortedKeys]).write(to:folder.appendingPathComponent("cube-backup.json"),options:.withoutOverwriting)
                DispatchQueue.main.async {
                    self.cubeBackupFolder=folder;self.busy=false;self.fraction=1;AppDelegate.updating=false
                    self.status=full ? "Cube Baby matching bank reads saved. Not a raw recovery image." : "Cube Baby matching preset and IR reads saved."
                    self.append("Cube Baby AC · verified matching reads · "+folder.path)
                    NSWorkspace.shared.open(folder)
                }
            } catch {
                if FileManager.default.fileExists(atPath:folder.path) {
                    let explanation="UNVERIFIED diagnostic capture. Do not treat as a recovery image.\n"+error.localizedDescription+"\n"
                    try? Data(explanation.utf8).write(to:folder.appendingPathComponent("UNVERIFIED.txt"),options:.withoutOverwriting)
                }
                DispatchQueue.main.async{self.fail(error);self.cubeBackupFolder=folder
                    self.append("No verified Cube Baby bank backup accepted. Completed reads and diagnostic retained at "+folder.path)
                    if FileManager.default.fileExists(atPath:folder.path){NSWorkspace.shared.open(folder)}
                }
            }
        }
    }

    func requestPadBackup(_ label: String) {
        guard canBackUpPad,let d=detected,["SMC-PAD Pocket","STARRYPAD MINI"].contains(label) else{return}
        let alert=NSAlert();alert.messageText="Read \(label) stock firmware?"
        alert.informativeText="Connect only this physical controller over USB; close MidiSuite, DAWs and other MIDI tools. Confirm the label on the controller. Two reads of the expected 512 KiB SINCO CPU-visible flash range will be compared. This does not enter ROM mode or write anything. It is not a raw flash recovery image, and the USB MIDI identity is not a unique hardware serial."
        alert.addButton(withTitle:"Read Only");alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else{return}
        let panel=NSSavePanel();panel.title="Save Pad Firmware View";panel.prompt="Read and Save"
        let date=DateFormatter();date.dateFormat="yyyyMMdd-HHmmss"
        panel.nameFieldStringValue=label.replacingOccurrences(of:" ",with:"-")+"-SINCO-"+date.string(from:Date())
        panel.message="Choose a new backup folder. Keep the two controllers' backups separate."
        guard panel.runModal() == .OK,let folder=panel.url else{return}
        guard !FileManager.default.fileExists(atPath:folder.path) else{status="Choose a new folder; existing backups are never overwritten.";return}
        busy=true;padBackupFolder=nil;AppDelegate.updating=true;fraction=0;status="Starting read-only pad extraction…"
        work.async {
            var assertion: IOPMAssertionID=0
            let result=IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"Pocket Updater pad read" as CFString,&assertion)
            guard result == kIOReturnSuccess else{DispatchQueue.main.async{self.fail(FXError("Could not prevent sleep; backup not started."))};return}
            defer{IOPMAssertionRelease(assertion)}
            do {
                guard let t=self.transport else{throw FXError("Scan devices first.")}
                let (a,b)=try PadStockRead.capture(t,d){message,fraction in
                    DispatchQueue.main.async{self.status=message;self.fraction=fraction}
                }
                let sha=self.backupHash(a)
                let meta:[String:Any]=["format":"sinco-cpu-view-v1","user_confirmed_device_label":label,"original_identity":d.identity,
                    "midi_port":d.port.name,"flash_type":0,"start":0,"byte_count":a.count,"read_count":2,"reads_match":true,
                    "sha256":sha,"raw_recovery_image":false,"unique_unit_id_verified":false,"captured_at":ISO8601DateFormatter().string(from:Date())]
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
                let f1=folder.appendingPathComponent("sinco-1.bin"),f2=folder.appendingPathComponent("sinco-2.bin")
                try a.write(to:f1,options:.withoutOverwriting);try b.write(to:f2,options:.withoutOverwriting)
                guard try Data(contentsOf:f1)==a,try Data(contentsOf:f2)==b else{throw FXError("Saved pad files failed readback.")}
                try JSONSerialization.data(withJSONObject:meta,options:[.prettyPrinted,.sortedKeys]).write(to:folder.appendingPathComponent("pad-backup.json"),options:.withoutOverwriting)
                DispatchQueue.main.async{self.padBackupFolder=folder;self.busy=false;self.fraction=1;AppDelegate.updating=false
                    self.status="Two matching pad reads saved (512 KiB each). Read-only CPU view, not raw recovery."
                    self.append("\(label) · \(d.identity) · SHA-256 \(sha) · \(folder.path)")}
            } catch {DispatchQueue.main.async{self.fail(error);self.append("No verified pad backup accepted. Partial local files may remain at "+folder.path)}}
        }
    }

    func requestFM1Backup() {
        guard canBackUpFM1,let device=detected else {return}
        let alert=NSAlert();alert.messageText="Back Up FM-1 Full Flash?"
        alert.informativeText="The dedicated FM1Kit reader will enter USB download mode, load verified code into RAM, read all 1 MiB twice and check the chip CRC-32. No flash write or erase is sent. Keep the FM-1 powered; allow removable-volume access if asked. Choose Ignore if macOS reports an unreadable disk. Power-cycle only after the operation stops. Full restore is a separate explicitly authorized action."
        alert.addButton(withTitle:"Authorize and Back Up");alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else {return}
        let panel=NSSavePanel();panel.title="Back Up FM-1";panel.prompt="Back Up";panel.canCreateDirectories=true
        panel.directoryURL=FileManager.default.homeDirectoryForCurrentUser
        let date=DateFormatter();date.dateFormat="yyyyMMdd-HHmmss"
        panel.nameFieldStringValue="FM1-backup-"+date.string(from:Date())
        guard panel.runModal() == .OK,let folder=panel.url,canBackUpFM1 else {return}
        do {
            guard !FileManager.default.fileExists(atPath:folder.path) else {throw FXError("Choose a new backup folder.")}
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            guard (try folder.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0)>=40*1024*1024 else {throw FXError("At least 40 MB free is required.")}
        } catch {fail(error);return}
        busy=true;fm1Backup=nil;AppDelegate.updating=true;fraction=nil;status="Checking FM1Kit backup helper…"
        work.async {
            var assertion:IOPMAssertionID=0
            let result=IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"Pocket Updater FM-1 backup" as CFString,&assertion)
            guard result==kIOReturnSuccess else {DispatchQueue.main.async{self.fail(FXError("Could not prevent sleep; backup not started."))};return}
            defer{IOPMAssertionRelease(assertion)}
            var entered=false
            do {
                let runner=try BackupRunner()
                try runner.run(["--fm1-preflight"],nativeUSB:true)
                let suffix=["--output",folder.path,"--identity",device.identity]
                try runner.run(["--fm1-check-output"]+suffix,administrator:true)
                guard let t=self.transport,t.ports()==[device.port] else {throw FXError("Connect only the identified FM-1 and scan again.")}
                // Recheck identity immediately before the single ROM-mode request.
                do {
                    let link=try t.open(device.port);defer{link.close()}
                    guard try self.updater(t).identity(link)==device.identity else {throw FXError("FM-1 identity changed.")}
                    try runner.run(["--fm1-preflight"],nativeUSB:true)
                    try link.send([0xf0,0x22,0x24,0x35,0x7d,0xf7]);entered=true
                }
                DispatchQueue.main.async{self.detected=nil;self.status="Authorize FM-1 USB capture…";self.append("FM-1 identity rechecked; requested download mode.")}
                try runner.run(["--fm1-dump"]+suffix,administrator:true){o in
                    if o["event"] as? String=="progress" {
                        let f=o["fraction"] as? Double;let msg=o["message"] as? String ?? "Reading FM-1…"
                        DispatchQueue.main.async{self.status=msg;self.fraction=f}
                    }
                    if let details=o["details"],let data=try? JSONSerialization.data(withJSONObject:details,options:[.sortedKeys]),let s=String(data:data,encoding:.utf8) {
                        DispatchQueue.main.async{self.append("FM1Kit: "+s)}
                    }
                }
                let b=try FM1BackupEvidence.verify(folder:folder,hash:self.backupHash)
                guard b.identity==device.identity else {throw FXError("FM-1 backup identity mismatch.")}
                DispatchQueue.main.async {
                    self.fm1Backup=b;self.busy=false;self.fraction=1;AppDelegate.updating=false
                    self.status="FM-1 backup verified (1 MiB). Switch it off and on, then scan."
                    self.append("FM-1 backup SHA-256 "+b.sha256+"; chip "+b.flashID+"; folder "+folder.path)
                    NSWorkspace.shared.open(folder)
                }
            } catch {
                let wasInROM=entered
                DispatchQueue.main.async {
                    if wasInROM {self.detected=nil}
                    self.fail(error);self.append("No verified FM-1 backup accepted. Partial files may remain at "+folder.path)
                    if wasInROM {self.status += " The backup has stopped. Power-cycle the FM-1 and scan again."}
                }
            }
        }
    }
    func requestBackup(_ mode: BackupMode) {
        guard canBackUp else { return }
        if let d = detected, TankGBackup.supported(d.identity), !mode.administrator { return }
        append("Backup requested: " + mode.rawValue)
        let alert = NSAlert()
        alert.messageText = mode.administrator ? "Authorize USB ROM Access?" : "Back Up Original Firmware?"
        alert.informativeText = mode.administrator
            ? "The native helper asks for administrator authorization to check the destination and read the original flash twice. The app remains unprivileged. Save outside Downloads, Desktop and Documents. Keep the device connected, allow removable-volume access if asked, and choose Ignore for any disk warning. Power-cycle only after the helper stops. Restoration is not implemented."
            : "This experimental procedure enters USB ROM mode, loads a reader into RAM and reads flash twice without flash write or erase commands. Keep the device connected and power-cycle after the helper stops. Restoration is not implemented."
        if let d = detected, TankGBackup.bassV2(d.identity) {
            alert.informativeText += "\n\nTank-B v2 099 is an untested experimental backup profile. It uses a pinned RAM-only reader; the live chip key, 1 MiB SPI capacity and flash structure must pass verification. No firmware write, erase or restoration is enabled. The device may need a power-cycle after a failed capture. Never use a Tank-G installer or restorer on Tank-B."
        }
        alert.addButton(withTitle:mode.administrator ? "Authorize and Back Up" : "Back Up")
        alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { append("Backup cancelled: " + mode.rawValue); return }
        append("Backup confirmed: " + mode.rawValue)
        backUpOriginal(mode:mode)
    }
    private func backUpOriginal(mode: BackupMode) {
        let administrator = mode.administrator
        guard canBackUp, let device = detected else { return }
        let panel = NSSavePanel()
        panel.title = "Back Up Original Firmware"
        panel.message = "Choose where to create a new backup folder."
        panel.prompt = "Back Up"
        panel.canCreateDirectories = true
        if administrator { panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser }
        let date = DateFormatter(); date.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = TankGBackup.supported(device.identity) ? "backup_"+date.string(from:Date()) : "PocketFX-\(device.identity.replacingOccurrences(of:" ",with:"-"))-\(date.string(from:Date()))"
        guard panel.runModal() == .OK, let folder = panel.url, canBackUp else { return }
        do {
            guard !FileManager.default.fileExists(atPath:folder.path) else { throw FXError("Choose a new folder; existing backups are never overwritten.") }
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            let available = try folder.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
            guard available >= 40 * 1024 * 1024 else { throw FXError("At least 40 MB of free space is required for a full backup.") }
        } catch { fail(error); return }
        busy=true; backup=nil; backupConfirmed=false; consent=false; fraction=nil
        AppDelegate.updating=true; status="Checking backup support…"
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "unknown"
        append("Backup dispatched: " + mode.rawValue)
        append("Pocket Updater \(version): starting \(mode.action).")
        work.async {
            var assertion: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"Pocket Updater original firmware backup" as CFString,&assertion)
            guard result == kIOReturnSuccess else { DispatchQueue.main.async { self.fail(FXError("Could not prevent system sleep; backup was not started.")) }; return }
            defer { IOPMAssertionRelease(assertion) }
            var enteredROM = false
            do {
                let runner = try BackupRunner()
                try runner.run(["--preflight"],nativeUSB:administrator)
                if let check = mode.destinationArguments(folder:folder,identity:device.identity) {
                    DispatchQueue.main.async { self.status="Authorize destination access before entering ROM mode…" }
                    try runner.run(check,administrator:true) { object in
                        if object["event"] as? String == "diagnostic",
                           let details = object["details"],
                           let data = try? JSONSerialization.data(withJSONObject:details,options:[.sortedKeys]),
                           let text = String(data:data,encoding:.utf8) {
                            DispatchQueue.main.async { self.append("Destination diagnostic: " + text) }
                        }
                    }
                    DispatchQueue.main.async { self.append("Administrator destination preflight passed.") }
                }
                guard let transport = self.transport, transport.ports() == [device.port] else { throw FXError("Connect only the identified device and scan again.") }
                do {
                    let link = try transport.open(device.port)
                    defer { link.close() }
                    guard try self.updater(transport).identity(link) == device.identity else { throw FXError("Device identity changed; backup was not started.") }
                    Thread.sleep(forTimeInterval:0.3)
                    try runner.run(["--preflight"],nativeUSB:administrator)
                    try link.send([0xf0,0x22,0x24,0x35,0x7d,0xf7])
                    enteredROM = true
                    if !TankGBackup.supported(device.identity) { for _ in 0..<2 { Thread.sleep(forTimeInterval:0.02); try? link.send([0xf0,0x22,0x24,0x35,0x7d,0xf7]) } }
                }
                DispatchQueue.main.async { self.detected=nil; self.append("Original identity rechecked: \(device.identity). Requested USB ROM mode for backup.") }
                let arguments = mode.dumpArguments(folder:folder,identity:device.identity)
                if administrator {
                    DispatchQueue.main.async { self.status="Authorize USB ROM access. Allow removable-volume access if macOS asks. Backup progress is reported by the helper." }
                }
                try runner.run(arguments,administrator:administrator) { object in
                    if object["event"] as? String == "diagnostic",
                       let details = object["details"],
                       let data = try? JSONSerialization.data(withJSONObject:details,options:[.sortedKeys]),
                       let text = String(data:data,encoding:.utf8) {
                        DispatchQueue.main.async { self.append("USB diagnostic: " + text) }
                    }
                    if object["event"] as? String == "progress" {
                        let message = object["message"] as? String ?? "Reading original flash…"
                        let fraction = object["fraction"] as? Double
                        DispatchQueue.main.async { self.status=message; self.fraction=fraction }
                    }
                }
                let evidence = try BackupEvidence.verify(folder:folder,hash:self.backupHash)
                guard evidence.identity == device.identity else { throw FXError("Backup identity mismatch.") }
                DispatchQueue.main.async {
                    self.backup=evidence; self.busy=false; self.fraction=1; AppDelegate.updating=false
                    self.status="Two matching flash reads saved. Power-cycle the device, scan again and confirm that the backup came from this unit."
                    self.append("Backup verified: \(evidence.byteCount) bytes, SHA-256 \(evidence.sha256). Saved to \(folder.path).")
                    NSWorkspace.shared.open(folder)
                }
            } catch {
                let wasInROM = enteredROM
                DispatchQueue.main.async {
                    if wasInROM { self.detected=nil }
                    self.fail(error)
                    self.append("No verified backup was accepted. Partial files, if present, remain in \(folder.path).")
                    if wasInROM { self.status += " The backup has stopped. Power-cycle the device and scan again." }
                }
            }
        }
    }
    func verifyBackup() {
        guard !busy else { return }
        let panel = NSOpenPanel(); panel.canChooseFiles=true; panel.canChooseDirectories=true
        panel.allowedContentTypes=[.json]; panel.resolvesAliases=false
        panel.allowsMultipleSelection=false; panel.prompt="Verify Backup"; panel.title="Choose an Existing Backup"
        panel.message="Choose an extracted backup folder, fm1.json or manifest.json. The format is detected automatically. Recovery FWSC is separate."
        guard panel.runModal() == .OK, let selection=panel.url else { return }
        busy=true; backup=nil; fm1Backup=nil; backupConfirmed=false; consent=false; fraction=nil; status="Detecting and verifying backup format…"
        work.async {
            do {
                let evidence = try VerifiedBackupSelection.verify(selection,hash:self.backupHash)
                DispatchQueue.main.async {
                    self.busy=false
                    switch evidence {
                    case .fm1(let b):
                        self.fm1Backup=b; self.status="FM-1 backup hash and metadata verified. Recovery FWSC is selected separately."
                        self.append("Imported verified FM-1 full backup for \(b.identity): \(b.sha256).")
                    case .amp(let b):
                        self.backup=b; self.status=TankGBackup.supported(b.identity) ? "Tank v2 physical backup verified. Experimental GHR install or same-unit app-area restore available in Backups." : "Pocket AMP/Fame backup verified: \(b.identity). It will be remembered after your next confirmed flash."
                        self.append("Imported verified physical backup for \(b.identity): \(b.sha256).")
                    }
                }
            } catch { DispatchQueue.main.async { self.fail(error) } }
        }
    }
    func showBackup() { if let folder = backup?.directory { NSWorkspace.shared.open(folder) } }
    func checkUSBAccess() {
        guard !busy else { return }
        busy=true; fraction=nil; status="Checking USB descriptors without changing device mode…"
        work.async {
            do {
                try BackupRunner().run(["--diagnose"]) { object in
                    if object["event"] as? String == "diagnostic", let details = object["details"],
                       let data = try? JSONSerialization.data(withJSONObject:details,options:[.sortedKeys]),
                       let text = String(data:data,encoding:.utf8) {
                        DispatchQueue.main.async { self.append("USB diagnostic (no device-mode change): " + text) }
                    }
                }
                DispatchQueue.main.async { self.busy=false; self.status="USB diagnostic recorded. Open Diagnostics → Copy Log. This check did not start a backup or change device mode." }
            } catch { DispatchQueue.main.async { self.fail(error) } }
        }
    }
    func update() {
        guard canUpdate,let d=detected,let p=package else { return }
        let evidence=backup, fmRecovery=fm1Recovery, gxBackup=galaxiaBackup, gxSession=stereoSession
        let resumeTicket=stereoResumeTicket,resuming=(d.identity=="ota-SDK-Galaxia_900" || d.identity=="ota-Galaxia_002")
        let crossConsent=stereoCrossflashAuthorization==p.sha
        stereoCrossflashAuthorization=nil
        if p.isGalaxia,let b=gxBackup,(p.experimentalGalaxia || b.needsCrossflashConsent(p,device:d.identity)),!crossConsent {return}
        if !p.isFM1,!p.isGalaxia,let evidence=evidence {
            UserDefaults.standard.set(evidence.directory.path,forKey:"RecoveryBackupPath")
            UserDefaults.standard.set(evidence.sha256,forKey:"RecoveryBackupSHA")
        }
        busy=true; flashing=true; AppDelegate.updating=true; consent=false; backupConfirmed=false; status="Rechecking backup and device…"; fraction=nil
        work.async {
            var assertion: IOPMAssertionID=0
            let result=IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,IOPMAssertionLevel(kIOPMAssertionLevelOn),"Pocket Updater firmware update" as CFString,&assertion)
            guard result == kIOReturnSuccess else { DispatchQueue.main.async { self.fail(FXError("Could not prevent system sleep; update not started.")) }; return }
            defer { IOPMAssertionRelease(assertion) }
            var pendingTicket:StereoResumeTicket?=resuming ? resumeTicket : nil
            var candidateTicket:StereoResumeTicket?=nil
            do {
                var gxLocation:UInt32?=nil
                if resuming && p.experimentalGalaxia && d.identity=="ota-Galaxia_002" {
                    guard crossConsent else {throw FXError("Experimental OTA resume: per-flash authorization missing.")}
                    guard let b=gxBackup,b.identity=="Galaxia_002",let manifest=b.nativeManifest else {
                        throw FXError("Experimental OTA resume: verified original Galaxia native backup or manifest missing.")
                    }
                    guard try GalaxiaBackupEvidence.verify(b.url,hash:self.backupHash)==b else {
                        throw FXError("Experimental OTA resume: original native backup verification changed.")
                    }
                    guard let t=self.transport else {throw FXError("Experimental OTA resume: MIDI transport unavailable.")}
                    guard t.ports()==[d.port] else {throw FXError("Experimental OTA resume: expected sole MIDI port changed.")}
                    guard let location=try t.galaxiaUSBLocation(),location != 0 else {
                        throw FXError("Experimental OTA resume: OTA USB location unavailable; expected original "+String(format:"0x%08X",manifest.usb_location)+".")
                    }
                    if location != manifest.usb_location {
                        DispatchQueue.main.async {self.append("Experimental OTA resume: current USB location "+String(format:"0x%08X",location)+" differs from historical backup location "+String(format:"0x%08X",manifest.usb_location)+"; USB topology is not a permanent device identifier. Continuing with live OTA identity and sole-port verification.")}
                    }
                    gxLocation=location
                    DispatchQueue.main.async{self.append("Freshly authorized experimental OTA resume: exact ota-Galaxia_002, verified FWSC and original native backup at bound USB location.")}
                } else if resuming {
                    guard let b=gxBackup,let ticket=resumeTicket,
                          try GalaxiaBackupEvidence.verify(b.url,hash:self.backupHash)==b,
                          let t=self.transport,t.ports()==[d.port],
                          let location=try t.galaxiaUSBLocation(),
                          ticket.permits(p,backup:b,identity:d.identity,location:location),
                          try self.stereoNormalUSB("SDK-Galaxia_900").location==location else {
                        throw FXError("Interrupted SDK package, original backup or physical USB location differs.")
                    }
                    gxLocation=location
                    DispatchQueue.main.async{self.append("Explicit resume: same-session SDK loader, package and backup digests, and USB location rechecked.")}
                } else if p.isGalaxia {
                    guard let b=gxBackup,(p.experimentalGalaxia ? (crossConsent && b.identity==d.identity && b.nativeManifest != nil) : b.permits(p,device:d.identity,crossflash:crossConsent)),
                          try GalaxiaBackupEvidence.verify(b.url,hash:self.backupHash)==b else {
                        throw FXError("Stereo pedal backup changed or is incompatible.")
                    }
                    let usb=try self.stereoNormalUSB(d.identity)
                    gxLocation=usb.location
                    if let m=b.nativeManifest {
                        if OTA.galaxiaStock(d.identity) {
                            guard try self.stereoSerialHash(usb)==m.usb_serial_sha256 else{throw FXError("Stock USB serial differs from the original native backup. Select the corresponding physical pedal's backup.")}
                        }else{
                            guard let session=gxSession,session.backupSHA==b.sha256,session.location==usb.location else{
                                throw FXError("SDK bridge is not bound to this original backup at this USB location.")
                            }
                        }
                    }
                    if b.nativeManifest != nil,(p.galaxiaCandidate || p.experimentalGalaxia) {
                        candidateTicket=StereoResumeTicket(sourceIdentity:d.identity,product:p.product,packageSHA:p.sha,backupSHA:b.sha256,location:usb.location)
                    }
                    DispatchQueue.main.async {self.append("Original "+b.identity+" backup rechecked; same-unit ownership explicitly confirmed.")}
                } else if p.isFM1 {
                    guard let r=fmRecovery, r.permits(p,device:d.identity),
                          try FM1Recovery.verify(r.url,hash:self.backupHash)==r else {throw FXError("FM-1 recovery file changed or is incompatible.")}
                    DispatchQueue.main.async {self.append("FM-1 recovery FWSC rechecked. This is not a full flash backup.")}
                } else {
                guard let evidence=evidence else {throw FXError("Recovery backup missing.")}
                guard try BackupEvidence.verify(folder:evidence.directory,hash:self.backupHash) == evidence else { throw FXError("Backup changed; verify it again before updating.") }
                guard p.acceptsBackup(identity:evidence.identity,size:evidence.byteCount,for:d.identity) else {
                    throw FXError("The selected backup does not match this update/recovery operation.")
                }
                if p.usesPendelLoader {
                    let bytes = Array(try Data(contentsOf:evidence.directory.appendingPathComponent("flash-1.bin")))
                    try p.validateRecoveryLayout(bytes)
                    DispatchQueue.main.async { self.append("Offline recovery layout check passed (chip key and application/VM boundaries).") }
                }
                }
                guard let t=self.transport else { throw FXError("No MIDI transport.") }
                let id:String
                if resuming,let location=gxLocation {id=try self.updater(t).resumeGalaxia(p,d,location:location)}
                else{id=try self.updater(t).update(p,d,requiredGalaxiaLocation:gxLocation,onGalaxiaHandoff:{pendingTicket=candidateTicket})}
                DispatchQueue.main.async {
                    if p.isGalaxia {
                        self.stereoResumeTicket=nil
                        if OTA.galaxiaSDK(id),let b=gxBackup,b.nativeManifest != nil,let loc=gxLocation {self.stereoSession=(b.sha256,loc)}
                        else {self.stereoSession=nil}
                    }
                    self.busy=false;self.flashing=false;AppDelegate.updating=false;self.detected=nil;self.status="Restart identity verified: \(id). Scan to reconnect.";self.fraction=1 }
            } catch {
                let ticket=pendingTicket
                DispatchQueue.main.async {
                    self.detected=nil
                    if p.isGalaxia{self.stereoSession=nil;self.stereoResumeTicket=ticket}
                    self.fail(error);self.append("Keep the device powered. Re-scan; only the exact identified SDK loader and original same-session package may resume.")
                }
            }
        }
    }
    private func fail(_ error: Error) { busy=false;flashing=false;backupConfirmed=false;AppDelegate.updating=false;fraction=nil;status=error.localizedDescription;append("Error: \(status)") }
    func copyLog() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(log,forType:.string) }
}
struct Card<Content: View>: View {
    let title: String; let symbol: String; let content: Content
    init(title: String, symbol: String, @ViewBuilder content: () -> Content) { self.title=title;self.symbol=symbol;self.content=content() }
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack(spacing:10) { Image(systemName:symbol).font(.system(size:19,weight:.light)); Text(title).font(pocketFont(16,"SemiBold")) }
            content
        }.padding(20).frame(maxWidth:.infinity,alignment:.leading)
            .background(RoundedRectangle(cornerRadius:12).fill(Color(nsColor:.controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(Color.primary.opacity(0.10),lineWidth:1))
    }
}
struct ValueRow: View { let key: String;let value: String
    var body: some View { HStack(alignment:.firstTextBaseline) { Text(key).foregroundColor(.secondary);Spacer();Text(value).multilineTextAlignment(.trailing).textSelection(.enabled) }.font(pocketFont(12)) }
}
struct ContentView: View {
    @ObservedObject var model: Model
    @StateObject private var bluetooth = BluetoothOTAProbe()
    @StateObject private var scriptLab = ScriptLabWorkspace()
    @StateObject private var hardwareProbe = HardwareProbe()
    @StateObject private var performance = PerformanceLab()
    private var probeAvailable:Bool {!model.busy && bluetooth.canStartLab}
    @State private var page=0
    var body: some View {
        HStack(spacing:0) {
            sidebar
            Divider()
            mainPane
        }
        .frame(minWidth:760,minHeight:680)
        .font(pocketFont(13)).tint(Color.primary)
        .onAppear {
            if !CommandLine.arguments.contains("--smoke-test") {model.restoreRememberedBackup();model.scan()}
            else if let path=ProcessInfo.processInfo.environment["POCKETFX_UI_FIRMWARE_FIXTURE"] {
                model.openFirmware(URL(fileURLWithPath:path),expectedSHA:ProcessInfo.processInfo.environment["POCKETFX_UI_FIRMWARE_SHA"] ?? "")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)){_ in hardwareProbe.stop();performance.stop()}
        .alert("Update Firmware?",isPresented:$model.confirm) {
            Button("Cancel",role:.cancel) {}
            Button("Update",role:.destructive) {model.update()}
        } message: {Text(confirmationMessage)}
    }
    private var sidebar:some View {
        VStack(alignment:.leading,spacing:12) {
            Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:49,height:49).padding(.bottom,5)
            Text("Pocket Updater").font(pocketFont(18,"Medium")).fixedSize(horizontal:false,vertical:true)
            Text("Firmware & backup").font(pocketFont(11)).foregroundColor(.secondary).padding(.bottom,16)
            Group {
                nav("Firmware / USB","arrow.up.circle",0);nav("Pad USB Write","cable.connector",4)
                nav("Bluetooth OTA","antenna.radiowaves.left.and.right",3);nav("Bluetooth Lab","waveform.path.ecg",6)
                nav("Pad Settings","slider.horizontal.3",5);nav("Script Lab","doc.text",7)
                nav("HUSH Lab","guitars",10);nav("Hardware Probe","waveform.path.ecg",8)
                nav("Performance Lab","music.note.list",9);nav("Backups","externaldrive",2)
            }
            nav("Diagnostics","waveform.path",1)
            Spacer()
            Text("Native macOS · \(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0.3.12")").font(pocketFont(10)).foregroundColor(.secondary)
        }.padding(20).frame(width:185).background(Color(nsColor:.windowBackgroundColor))
    }
    private var mainPane:some View {
        VStack(alignment:.leading,spacing:0) {
            header
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:18) {pageContent}.padding(24).frame(maxWidth:850)
            }
            Divider()
            statusArea
        }
    }
    private var header:some View {
        HStack {
            VStack(alignment:.leading,spacing:5) {
                Text(pageTitle).font(pocketFont(24,"Medium"))
                Text(pageSubtitle).font(pocketFont(12)).foregroundColor(.secondary)
            }
            Spacer()
            Button(action:scanCurrentPage) {Label("Scan",systemImage:"arrow.clockwise")}.disabled(scanDisabled)
        }.padding(24)
    }
    private func scanCurrentPage() {
        switch page {
        case 9:performance.refresh()
        case 8:hardwareProbe.refresh()
        case 6:bluetooth.scanLab()
        case 3:bluetooth.scan()
        default:model.scan()
        }
    }
    private var scanDisabled:Bool {
        model.busy || ((page==8 || page==9) && !probeAvailable) ||
            (page==6 && !bluetooth.canStartLab) || (page==3 && (bluetooth.active || bluetooth.scanning || bluetooth.writing))
    }
    @ViewBuilder private var pageContent:some View {
        switch page {
        case 0:firmware
        case 2:originalBackup
        case 3:BluetoothOTAView(model:model,probe:bluetooth)
        case 4:PadUSBWriteView(model:model)
        case 5:PadSettingsView(model:model)
        case 6:BLELabView(model:model,probe:bluetooth)
        case 7:ScriptLabView(workspace:scriptLab)
        case 8:HardwareProbeView(probe:hardwareProbe,available:probeAvailable)
        case 9:PerformanceLabView(lab:performance,available:probeAvailable)
        case 10:HushLabView(identity:model.detected?.identity,onDump:{model.requestHushROMDump()})
        default:diagnostics
        }
    }
    private var statusArea:some View {
        VStack(alignment:.leading,spacing:7) {
            Text(page==9 ? performance.status : (page==8 ? hardwareProbe.status : ((page==3 || page==6) ? bluetooth.status : model.status)))
                .font(pocketFont(12)).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
            if model.busy {
                if let f=model.fraction {ProgressView(value:f)}
                else {ProgressView().progressViewStyle(.linear)}
            }
        }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
    }
    private var confirmationMessage:String {
        if let p=model.package,p.isGalaxia {
            let device=model.galaxiaBackup.map{OTA.family($0.identity)} ?? "pedal"
            let trust=p.galaxiaApproved ? "Local checksum is not a publisher signature." : "Reviewed release checksum verified."
            let action=model.detected?.identity=="ota-SDK-Galaxia_900" ? "Resume the exact interrupted SDK package" : "Flash"
            return "\(action) \(p.product)? Confirm this is the physical \(device) from your original backup. The two stock models share USB IDs and SDK identity; a backup hash does not prove unique-unit ownership. This may overwrite settings. Keep power and USB connected and turn down audio. Restart identity is not flash readback. "+trust
        }
        if model.package?.isFM1==true {
            let trust=model.package?.fm1Approved==true ? "Local checksum is not a publisher signature." : "Reviewed package checksum matches."
            return "Flash \(model.filename) to \(model.detected?.identity ?? "FM-1")? Confirm this is your physical FM-1, the selected recovery file is appropriate and you accept experimental installation risk. Only resume your own interrupted update. Keep power and USB connected. Recovery FWSC is not a raw backup; a non-booting FM-1 may need ROM rescue. Same-version restart does not prove which build is installed. "+trust
        }
        let trust=model.package?.customApproved==true ? "This local build has a matching checksum, not a publisher signature. Only continue if you trust its source." : "Release checksum verified."
        return "Flash \(model.package?.product ?? "firmware") to \(model.detected?.identity ?? "device")? By continuing, you confirm that the recovery backup is from this physical device and accept the experimental firmware risk. No new backup will be taken. Only resume your own interrupted update. Keep power and USB connected. "+trust
    }
    private var pageTitle:String {
        switch page {
        case 10:return "HUSH Lab"
        case 9:return "Performance Lab"
        case 8:return "Hardware Probe"
        case 7:return "Script Lab"
        case 6:return "Bluetooth Lab"
        case 3:return bluetooth.identity.isEmpty ? "Bluetooth OTA":bluetooth.identity
        default:return model.detected.map{OTA.family($0.identity)} ?? "Firmware management"
        }
    }
    private var pageSubtitle:String {
        switch page {
        case 10:return "Offline firmware and model-bank research · no writes"
        case 9:return "Multi-pad MIDI and LED playback"
        case 8:return "MIDI monitoring and LED feedback measurement"
        case 7:return "Offline script and management capture inspection"
        case 6:return "Read-only management protocol research"
        case 3:return "Bluetooth device · independent of USB"
        default:return model.detected.map{"Firmware \(OTA.version($0.identity))"} ?? "USB MIDI firmware updater"
        }
    }
    private func nav(_ label:String,_ icon:String,_ index:Int)->some View {
        Button {if page == 8 && index != 8 {hardwareProbe.stop()};if page == 9 && index != 9 {performance.stop()};page=index} label: {
            HStack(spacing:9) {
                Image(systemName:icon).font(.system(size:18,weight:.light))
                Text(label).font(pocketFont(13,page==index ? "SemiBold":"Regular"))
                Spacer(minLength:0)
            }
            .padding(.horizontal,10).frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
            .background(RoundedRectangle(cornerRadius:7).fill(Color.primary.opacity(page==index ? 0.09 : 0)))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label).disabled(model.flashing || bluetooth.firmwareWriting)
    }
    private var firmware: some View {
        VStack(alignment:.leading,spacing:18) {
            Card(title:"Device",symbol:"cable.connector") {
                if let rom=model.experimentalROMLabel {
                    ValueRow(key:"USB ROM",value:rom)
                    Text("No MIDI identity is expected in mask ROM. Experimental mode selects the supported native ROM adapter; other ROM IDs are shown, not sent MIDI commands.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                if model.ports.isEmpty {
                    Text("Connect your device directly with a USB data cable.").foregroundColor(.secondary)
                    if model.package?.isFM1 == true || model.package == nil {
                        Text("FM-1 with PlayLoop: GLO twice → Setup → USB OUT → BOTH. Disconnect the pad controller and reconnect the FM-1 to the Mac. GRID and DRUM use the FM-1 as a USB host, so the updater cannot reach it in those modes.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    Text("If the device is already in normal USB MIDI mode, check Audio MIDI Setup → Window → Show MIDI Studio, then Scan. If it is absent there, check the USB cable and connection. If it is visible there but not here, copy the scan inventory from Diagnostics.").font(pocketFont(11)).foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                    HStack { Button("Scan Again") {model.scan()}.disabled(model.busy); Button("Diagnostics") {page=1} }
                }
                else { HStack { Picker("MIDI port",selection:$model.selected) { ForEach(model.ports,id:\.source) { p in Text(p.name).tag(p.source) } }.onChange(of:model.selected) { _ in model.detected=nil;model.consent=false;model.backupConfirmed=false };Button("Identify") { model.identify() } }.disabled(model.busy) }
                if let d=model.detected { ValueRow(key:"Identity",value:d.identity);ValueRow(key:"Update support",value:model.supportLabel(d)) }
            }
            Card(title:"JieLi ROM recovery",symbol:"cpu") {
                if let route=model.selectedROMRoute {
                    Text("Reviewed software-entry route: "+route.name+" → "+route.rom.description+". No firmware transfer.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                } else {
                    Text("Identify a single supported device to enable software ROM entry. Other JieLi devices can be observed if already in ROM; USB_KEY hardware recovery is separate.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                HStack {
                    Button("Enter ROM…"){model.requestJieliROMEntry()}.buttonStyle(.borderedProminent).disabled(!model.canEnterJieliROM || !probeAvailable)
                    Button("Check USB ROM Devices"){model.inspectJieliROM()}.disabled(model.busy)
                }
                if !model.jieliROMReport.isEmpty {Text(model.jieliROMReport).font(pocketFont(11)).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)}
            }
            Card(title:"Firmware",symbol:"doc") {
                Text("Open an FWSC or ZIP, or paste a public GitHub release link to download firmware and its SHA-256.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                Button("Choose Firmware…") {model.pickFile()}.disabled(model.busy)
                HStack {
                    TextField("GitHub release or .fwsc asset URL",text:$model.githubURL).textFieldStyle(.roundedBorder)
                    Button("Load from GitHub") {model.loadGitHub()}.disabled(model.busy || model.githubURL.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }.disabled(model.busy)
                if !model.githubAssets.isEmpty {
                    HStack {
                        Picker("Release asset",selection:$model.githubAssetID) {
                            Text("Choose firmware for your device…").tag(0)
                            ForEach(model.githubAssets) {asset in Text(asset.name).tag(asset.id)}
                        }
                        Button("Download & Verify") {model.downloadSelectedGitHubAsset()}.disabled(model.githubAssetID==0)
                    }.disabled(model.busy)
                }
                if !model.filename.isEmpty {ValueRow(key:"File",value:model.filename)}
                if !model.firmwareSource.isEmpty {ValueRow(key:"Source",value:model.firmwareSource)}
                if let p=model.package {ValueRow(key:"Product",value:p.product);ValueRow(key:"Verification",value:"SHA-256 and package checks passed")}
                if !model.fileSHA.isEmpty {ValueRow(key:"File SHA-256",value:model.fileSHA)}
                if model.hasFirmwareInput {
                    HStack {
                        TextField("Expected SHA-256 from the release (sha256:… also accepted)",text:$model.expectedSHA).textFieldStyle(.roundedBorder)
                        Button("Verify SHA-256") {model.verifyExpectedSHA()}.disabled(model.expectedSHA.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    }.disabled(model.busy)
                    Text("For a local file, paste the full SHA-256 of the .fwsc. GitHub links use the release asset's digest automatically when available.").font(pocketFont(11)).foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                }
            }
            if model.detected.map({OTA.fm1($0.identity)}) == true {
                Card(title:"Restore official FM-1 firmware",symbol:"arrow.uturn.backward") {
                    Text("Restore exact M-VAVE V15 or V16 using FM1Kit over USB MIDI. V15 also restores factory voices. This is not a raw flash restore.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                    if let b=model.fm1Backup {ValueRow(key:"Verified full backup",value:b.identity+" · 1 MiB")}
                    if let reason=model.stockRestoreBlocker {Text(reason).foregroundColor(.secondary)}
                    Button("Restore Official FM-1 Firmware…"){model.requestStockRestore()}.buttonStyle(.borderedProminent).disabled(model.stockRestoreBlocker != nil)
                    Link("Official M-VAVE downloads",destination:URL(string:"https://www.m-vave.com/download")!)
                }
            }
            Card(title:"Before updating",symbol:"exclamationmark.triangle") {
                Toggle("Experimental — I decide firmware compatibility",isOn:$model.experimentalGalaxiaMode).disabled(model.busy).onChange(of:model.experimentalGalaxiaMode) { _ in
                    model.package=nil;model.consent=false;model.status="Mode changed. Re-verify the selected FWSC and its SHA-256."
                }
                Text("Experimental accepts any structurally valid supported-format FWSC with exact SHA-256 and per-flash consent, independently of product/model matching. USB MIDI normal and OTA loader are separate from native ROM. WL82 stereo app install uses original backup plus dual-read rollback; other ROM writers are not implemented.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                let recoveryKind = UpdateRecoveryKind.choose(identity:model.detected?.identity,packageIsFM1:model.package?.isFM1)
                if model.detected.map({OTA.galaxiaNormal($0.identity) || ($0.identity=="ota-SDK-Galaxia_900" || $0.identity=="ota-Galaxia_002")}) == true || model.package?.isGalaxia == true || model.galaxiaBackup != nil || model.experimentalROMLabel != nil {
                    stereoControls
                } else if recoveryKind == .fm1 {
                    if let r=model.fm1Recovery {ValueRow(key:"FM-1 recovery file",value:r.url.lastPathComponent)}
                    Button("Choose FM-1 Recovery FWSC…") {model.chooseFM1Recovery()}.disabled(model.busy)
                    Text("Required for FM-1 installation: compatible original V15/V16 or reviewed PlayLoop recovery FWSC. This is not a full-flash backup.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                    if let b=model.fm1Backup {ValueRow(key:"Verified full-flash backup",value:b.identity+" · 1 MiB")}
                    Button("Verify Existing Full-Flash Backup…") {model.verifyBackup()}.disabled(model.busy)
                    Text("Recommended separately: verify your existing fm1.json / fm1.bin snapshot. File verification does not establish a physical unit match.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                    Link("FM-1 recovery instructions",destination:URL(string:"https://github.com/PerplexOn/playloop-fm/blob/main/BUILDING.md")!)
                } else if recoveryKind == .amp, let b=model.backup {
                    ValueRow(key:"Recovery backup",value:b.identity+" · reusable")
                    Text("Existing backup is rechecked automatically before flashing.").foregroundColor(.secondary)
                } else if recoveryKind == .amp {
                    Button("Choose Existing Recovery Backup…") {model.verifyBackup()}.disabled(model.busy)
                    Text("Use your existing compatible Pocket AMP/Fame backup; no new dump is needed if you have a valid backup.").foregroundColor(.secondary)
                } else {
                    Text("Scan and identify the device, then select and verify compatible firmware. Recovery requirements depend on the device family.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                    Button("Verify Existing Backup…") {model.verifyBackup()}.disabled(model.busy)
                    Text("FM-1 and Pocket AMP/Fame backup formats are detected automatically.").foregroundColor(.secondary)
                }
                Text("Experimental firmware. Keep the device powered and connected; turn down external audio output.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                if let reason = model.updateBlocker {
                    Text(reason).foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                if model.package?.pendelRollback == true {
                    Text("Rollback uses your existing compatible same-unit recovery backup. Only resume your own interrupted update. This restores the Pendel app, not the original Fame raw flash.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                HStack { Button(model.flashActionTitle) { model.requestFirmwareUpdate() }.buttonStyle(.borderedProminent).tint(Color(nsColor:.labelColor)).disabled(!model.canUpdate);Spacer() }
            }
        }
    }
    private var stereoControls:some View {
        VStack(alignment:.leading,spacing:10) {
            Text(model.experimentalGalaxiaMode ? "ROM installation requires the same-unit native backup and matching protected regions. For experimental MIDI, a verified backup is strongly recommended." : "Preserve both physical pedals before converting either. Stock → reviewed SDK bridge → opposite official V04 FWSC. Routine stock updates belong in M-UPGRADE.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
            if let b=model.galaxiaBackup {
                ValueRow(key:"Original backup",value:b.identity+" · 1 MiB")
                ValueRow(key:"Capture",value:b.nativeManifest != nil ? "Native dual-read · serial associated" : "External V04 raw image")
                Button("Show Original Backup in Finder"){NSWorkspace.shared.activateFileViewerSelecting([b.url])}
            }
            Button("Back Up Original Stereo Pedal…"){model.requestStereoBackup()}.buttonStyle(.borderedProminent).disabled(!model.canBackUpStereo)
            Button("Choose Original Stereo Pedal Backup…"){model.chooseGalaxiaBackup()}.disabled(model.busy)
            Link("SDK bridge packages",destination:URL(string:"https://dhilowitz.github.io/GalaxiaSDK/")!)
            if let reason=model.stereoRestoreBlocker {Text(reason).foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)}
            Button("Restore Original Stereo Stock…"){model.requestStereoRestore()}.buttonStyle(.borderedProminent).disabled(model.stereoRestoreBlocker != nil)
            Link("Upstream raw backup restoration",destination:URL(string:"https://github.com/dhilowitz/GalaxiaSDK/blob/60820d5780ee0cca42fa96f3a22906d60decc53b/docs/INSTALL.md")!)
        }
    }
    private var stereoCard:some View {
        Card(title:"Stereo pedal platform",symbol:"externaldrive"){stereoControls}
    }
    private var originalBackup: some View {
        VStack(alignment:.leading,spacing:18) {
        Card(title:"Verify existing backup",symbol:"checkmark.shield") {
            Text("Select an extracted backup folder or metadata. FM-1: fm1.json + fm1.bin. Pocket AMP/Fame: manifest.json + two flash reads. Recovery FWSC is a separate file.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
            Button("Verify Existing Backup…") {model.verifyBackup()}.disabled(model.busy)
        }

        if model.detected.map({OTA.galaxiaStock($0.identity) || OTA.galaxiaSDK($0.identity) || ($0.identity=="ota-SDK-Galaxia_900" || $0.identity=="ota-Galaxia_002")}) == true || model.galaxiaBackup != nil {stereoCard}
        if model.detected == nil || model.detected.map({OTA.family($0.identity) == "TANK PRO"}) == true || model.tankProBackupFolder != nil || model.tankProPhysicalFolder != nil {
            tankProCard
        }
        if model.detected == nil || model.detected?.identity == CubeBabyRead.identity || model.cubeBackupFolder != nil {
            Card(title:"Cube Baby AC backup (read-only)",symbol:"externaldrive") {
                Text("USB MIDI · Cube Baby AC V0.0.1 / model 0x4FCE. Back up presets and IRs first. Firmware memory extraction reads the expected 512 KiB bank twice; this is not a verified raw recovery image. No administrator access, ROM mode, erase, write or restore.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Button("Back Up Presets & IRs…"){model.requestCubeBackup(full:false)}.buttonStyle(.borderedProminent).disabled(!model.canBackUpCube)
                    Button("Read Firmware Memory…"){model.requestCubeBackup(full:true)}.disabled(!model.canBackUpCube)
                }
                if let folder=model.cubeBackupFolder {Button("Show Cube Baby Backup in Finder"){NSWorkspace.shared.open(folder)}}
            }
        }
        Card(title:"Pad firmware extraction (read-only)",symbol:"externaldrive") {
            Text("SMC-PAD Pocket / STARRYPAD MINI. Reads the expected 512 KiB SINCO CPU-visible range twice over the private USB MIDI port. No firmware writes, ROM access or administrator permission. This is not a raw recovery image.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
            Text("Connect only one pad, Scan, select its Private MIDI port and Identify. Select the physical label below.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
            Button("Back Up SMC-PAD Pocket…"){model.requestPadBackup("SMC-PAD Pocket")}.buttonStyle(.borderedProminent).disabled(!model.canBackUpPad)
            Button("Back Up STARRYPAD MINI…"){model.requestPadBackup("STARRYPAD MINI")}.disabled(!model.canBackUpPad)
            if let folder=model.padBackupFolder {Button("Show Pad Backup in Finder"){NSWorkspace.shared.open(folder)}}
            Text("Stock installation and cross-brand conversion are not enabled. The exact firmware identity, board layout and recovery method still need validation.").font(pocketFont(11)).foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
        }
        if model.detected == nil || model.detected.map({OTA.fm1($0.identity)}) == true || model.fm1Backup != nil {
            Card(title:"FM-1 full flash backup",symbol:"externaldrive") {
                Text("Dedicated FM1Kit reader: 1 MiB, two matching reads, on-chip CRC-32 and independent SHA-256. No flash write or erase. Requires macOS 14+.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                if let b=model.fm1Backup {
                    ValueRow(key:"Firmware",value:b.identity)
                    ValueRow(key:"Flash chip",value:b.flashID)
                    ValueRow(key:"Unit ID",value:b.unitID)
                    ValueRow(key:"SHA-256",value:b.sha256)
                    Button("Show FM-1 Backup in Finder") {NSWorkspace.shared.open(b.directory)}
                }
                HStack {
                    Button("Back Up FM-1…") {model.requestFM1Backup()}.buttonStyle(.borderedProminent).disabled(!model.canBackUpFM1)
                    Button("Verify FM-1 Backup…") {model.verifyBackup()}.disabled(model.busy)
                }
                Text("The FM-1 must be identified in normal mode. Connect only this device; allow removable-volume access.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                Divider()
                Text("Restore full flash").font(pocketFont(14,"SemiBold"))
                Text("A matching live unit ID, chip key and flash chip are mandatory. Saves a new rollback backup before writing; verifies the entire restored flash.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                if let reason=model.rawRestoreBlocker{Text(reason).foregroundColor(.secondary)}
                Button("Restore Full FM-1 Backup…"){model.requestRawRestore()}.buttonStyle(.borderedProminent).disabled(model.rawRestoreBlocker != nil)
                Divider()
                Text("Recovery firmware (FWSC) is a separate file, not a backup.").foregroundColor(.secondary)
                if let r=model.fm1Recovery {ValueRow(key:"Recovery FWSC",value:r.url.lastPathComponent)}
                Button("Choose FM-1 Recovery FWSC…") {model.chooseFM1Recovery()}.disabled(model.busy)
            }
        }
        if model.detected.map({TankGBackup.supported($0.identity) || TankGBackup.customIdentity($0.identity)}) == true || model.tankBackup != nil || model.detected == nil {
            tankGHRCard
        }
        if model.detected.map({TankGBackup.original($0.identity)}) == true || model.backup != nil {
        Card(title:"Physical flash backup (Pocket AMP / Fame / Tank v2)",symbol:"externaldrive") {
            Text("Reads the full flash twice and checks both copies. Verify an extracted backup folder or its manifest.json. Raw flash restoration is not implemented.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
            if let backup = model.backup {
                ValueRow(key:"Original identity",value:backup.identity)
                ValueRow(key:"Flash size",value:ByteCountFormatter.string(fromByteCount:Int64(backup.byteCount),countStyle:.file))
                ValueRow(key:"SHA-256",value:backup.sha256)
                Button("Show Backup in Finder") { model.showBackup() }
            }
            HStack {
                Button("Back Up Current Firmware (Native USB)…") { model.requestBackup(.administrator) }.buttonStyle(.borderedProminent).disabled(!model.canBackUp)
                Button("Verify Existing Backup…") { model.verifyBackup() }.disabled(model.busy)
            }
            Text("Tank v2: native USB backup and separate experimental GHR app-only installer, limited to Tank-G v2 097 and Tank-B v2 099. Do not use the original Windows GHR installer on Tank-B. Uses administrator authorization; allow removable-volume access and ignore any disk-format prompt.").font(pocketFont(11)).foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
            if !model.canBackUp && model.backup == nil && !model.busy {
                Text("Identify the device in its normal firmware mode before backing up.").font(pocketFont(11)).foregroundColor(.secondary)
            }
            Button("Forget Remembered Backup") {model.forgetRecoveryBackup()}.disabled(model.busy || model.backup == nil)
        }
        }
        }
    }
    private var tankProCard: some View {
            Card(title:"Tank Pro backup (read-only)",symbol:"externaldrive") {
                Text("AC792N / WL83 · normal USB MIDI identity TANK PRO_038 or TANK PRO_040. Quick backup reads presets, active NAM and styleuser; full user storage also reads USR and the remaining EXT_RESERVED drum files. Two matching reads and SHA-256. Separate physical NOR ROM backup below. No looper NAND or firmware writes/restoration.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Button("Quick Backup…"){model.requestTankProBackup(full:false)}.buttonStyle(.borderedProminent).disabled(!model.canBackUpTankPro)
                    Button("Back Up User Storage…"){model.requestTankProBackup(full:true)}.disabled(!model.canBackUpTankPro)
                }
                if let folder=model.tankProBackupFolder {Button("Show Tank Pro Backup in Finder"){NSWorkspace.shared.open(folder)}}
                Button("Verify Stock v036/v040 FWSC…"){model.inspectTankProStock()}.disabled(model.busy)
                if !model.tankProStockResult.isEmpty {Text(model.tankProStockResult).font(pocketFont(11)).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)}
                tankProPhysicalControls
            }
    }
    private var tankProPhysicalControls: some View {
        VStack(alignment:.leading,spacing:9) {
                Divider()
                Text("Physical NOR · WL83 ROM (8 MiB)").font(pocketFont(13,"SemiBold"))
                Text("Requires the pedal already in ROM 4C4A:2942, the reviewed vendor wl83loader.bin, and your archived stock v040 FWSC. Supports EF4017 Winbond and C84017 GigaDevice NOR. Administrator USB capture; two independent full raw reads. Separate experimental software entry (Firmware / USB). No NAND backup, flash write or restore.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Button("Back Up Physical NOR…"){model.requestTankProPhysical()}.buttonStyle(.borderedProminent).disabled(model.busy)
                    Button("Verify Physical Backup…"){model.verifyTankProPhysical()}.disabled(model.busy)
                }
                if let folder=model.tankProPhysicalFolder {Button("Show Physical Backup in Finder"){NSWorkspace.shared.open(folder)}}
        }
    }
    private var tankGHRCard: some View {
            Card(title:"Experimental Tank v2 GHR application",symbol:"exclamationmark.triangle") {
                Text("Pinned GHR AMBIENT 0.11 for verified Tank-G v2 097 and Tank-B v2 099 only. Same-unit original backup required. No v1 or general stock G/B conversion. Board compatibility and physical restore untested.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                if let b=model.tankBackup {ValueRow(key:"Original backup",value:b.identity)}
                Button("Choose Verified Original Backup…"){model.verifyBackup()}.disabled(model.busy)
                Button("Test Stock Restore (2 sectors)…"){model.requestTankJob(restore:true,testStock:true)}.disabled(!model.canInstallGHR)
                Text("Recommended before GHR: a real two-sector stock rewrite and full readback; not a full firmware reflash.").font(pocketFont(11)).foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Button("Install GHR AMBIENT…"){model.requestTankJob(restore:false)}.disabled(!model.canInstallGHR)
                    Button("Restore Original Application…"){model.requestTankJob(restore:true)}.disabled(!model.canRestoreTank)
                }
                Text("To restore from ROM after an interrupted write, keep the same device connected, Scan (no normal MIDI expected), select its original backup and use Restore. No complete raw flash restore is offered.").font(pocketFont(11)).foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
            }
    }
    private var diagnostics: some View {
        Card(title:"MIDI diagnostics",symbol:"waveform.path") {
            HStack { Button("Scan Devices") {model.scan()}.disabled(model.busy);Button("Check USB Access") {model.checkUSBAccess()}.disabled(model.busy);Button("Copy Log") {model.copyLog()};Spacer() }
            ScrollView { Text(model.log.isEmpty ? "No messages yet.":model.log).font(.system(size:11,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }.frame(minHeight:200)
        }
    }
}
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var updating = false
    static var smokeImportVerified = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard CommandLine.arguments.contains("--smoke-test") else { return }
        DispatchQueue.main.asyncAfter(deadline:.now()+3) {
            if ProcessInfo.processInfo.environment["POCKETFX_UI_FIRMWARE_FIXTURE"] != nil && !Self.smokeImportVerified {
                fputs("UI smoke test: firmware import did not verify.\n",stderr);exit(1)
            }
            guard let view = NSApp.windows.first(where: { $0.contentView != nil })?.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) else {
                fputs("UI smoke test: no app window was rendered.\n",stderr); exit(1)
            }
            view.cacheDisplay(in:view.bounds,to:bitmap)
            if let path = ProcessInfo.processInfo.environment["POCKETFX_UI_SNAPSHOT"],
               let png = bitmap.representation(using:.png,properties:[:]) {
                do { try png.write(to:URL(fileURLWithPath:path)) }
                catch { fputs("UI snapshot could not be saved.\n",stderr); exit(1) }
            }
            NSApp.terminate(nil)
        }
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        if Self.updating { NSSound.beep(); return .terminateCancel }; return .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool { false }
}
@main struct PocketFXApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = Model()
    init() { registerFonts() }
    var body: some Scene { WindowGroup("Pocket Updater") { ContentView(model:model) }.commands { CommandGroup(replacing:.newItem) {} } }
}




// No DeviceTransport, updater, backup or install callbacks in this view.
struct HushLabView: View {
    let identity: String?
    let onDump: () -> Void
    @State private var report: HushResearch.Report?
    @State private var resource: [HushResearch.ResourceSlot] = []
    @State private var message = "Choose a locally obtained firmware or resource bank."
    @State private var hushUSBReport = "USB hardware not inspected."
    private func inspectHushUSB() {
        do {
            let candidates = try JieliUSBInventory.snapshot().filter { $0.id == JieliROMRoute.fm1USB }
            hushUSBReport = candidates.isEmpty ? "No 4C4A:C755 JieLi USB device detected." : candidates.map { device in
                let suffix = device.serial.map { String($0.suffix(4)) } ?? "unavailable"
                return String(format:"Candidate 4C4A:C755 at USB location 0x%08X · serial suffix %@. Shared USB ID; HUSH-I Pro not yet authenticated.",device.location,suffix)
            }.joined(separator:"\n")
        } catch { hushUSBReport = "USB inspection failed: " + error.localizedDescription }
    }
    @State private var resourceSHA = ""
    @State private var presets: [HushResearch.PresetRecord] = []
    @State private var presetSHA = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Card(title: "Research only", symbol: "lock.shield") {
                Text("HUSH-I Pro and BLACKBOX packages are not authorized for installation. Scan uses the existing identity-only request; hardware compatibility, flash reads and recovery are unverified.")
                    .fixedSize(horizontal: false, vertical: true)
                ValueRow(key: "Last USB identity", value: identity ?? "Not identified")
                Button("Inspect HUSH USB Device") { inspectHushUSB() }
                Button("Read HUSH Flash Twice (WL82 ROM Mode)…") { onDump() }
                Text("Requires one WL82 UBOOT device, explicitly confirmed as your HUSH. ROM mode has no MIDI identity; no automatic ROM entry or firmware writes.").foregroundColor(.secondary)
                Text(hushUSBReport).foregroundColor(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal:false,vertical:true)
                HStack {
                    Button("Inspect FWSC…") { choose(resourceBank: false) }
                    Button("Inspect PDH / PD40 BIN…") { choose(resourceBank: true) }
                    Button("Inspect BP BIN…") { choosePreset() }
                }
                Text(message).foregroundColor(.secondary).textSelection(.enabled)
            }
            if let r = report {
                Card(title: "Firmware structure", symbol: "doc.text") {
                    ValueRow(key: "Package identity", value: r.identity)
                    ValueRow(key: "SHA-256", value: r.sha)
                    ValueRow(key: "Package bytes", value: String(r.packageBytes))
                    ValueRow(key: "Packaged flash bytes", value: String(r.flashBytes))
                    ValueRow(key: "Application base", value: String(format: "0x%X", r.appBase))
                    ValueRow(key: "Application bytes", value: String(r.appBytes))
                    ValueRow(key: "Entry point", value: String(format: "0x%X", r.entryPoint))
                    ValueRow(key: "Flagged members not verified", value: String(r.uncheckedMembers))
                    Text("Package, unflagged member, application directory and application member CRC checks passed. Not a publisher signature or an installation compatibility result.")
                        .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(r.regions.enumerated()), id: \.offset) { pair in
                        ValueRow(key: pair.element.name, value: String(format: "0x%X · %d bytes", pair.element.address, pair.element.length))
                    }
                }
                Card(title: "Exact model-format marker counts", symbol: "waveform") {
                    ForEach(r.modelTags.keys.sorted(), id: \.self) { tag in
                        ValueRow(key: tag, value: String(r.modelTags[tag] ?? 0))
                    }
                    Text("Null-terminated string matches only; not evidence that an inference engine can load or execute the model.")
                        .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !resource.isEmpty {
                Card(title: "Editor resource bank", symbol: "square.stack") {
                    ValueRow(key: "SHA-256", value: resourceSHA)
                    ForEach(resource, id: \.index) { slot in
                        ValueRow(key: String(format: "Slot %02d", slot.index + 1), value: slot.kind + (slot.name.isEmpty ? "" : " · " + slot.name))
                    }
                    Text("Header inventory only. No model import, replacement, device commands or persistent changes.")
                        .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if !presets.isEmpty {
                Card(title: "Preset resource records", symbol: "list.bullet") {
                    ValueRow(key: "SHA-256", value: presetSHA)
                    ForEach(presets, id: \.index) { preset in
                        ValueRow(key: String(format: "Record %02d", preset.index + 1), value: preset.words.map { String(format: "%04X", Int($0)) }.joined(separator: " "))
                    }
                    Text("Observed little-endian 16-bit words only. Field meanings and trailer semantics are unverified.")
                        .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
    private func choosePreset() {
        let p = NSOpenPanel()
        p.canChooseDirectories = false
        p.allowsMultipleSelection = false
        p.allowedContentTypes = [UTType(filenameExtension: "bin") ?? .data]
        guard p.runModal() == .OK, let url = p.url else { return }
        presets = []; presetSHA = ""
        do {
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            let data = try input.read(upToCount: 507) ?? Data()
            presets = try HushResearch.inspectPresetBank(Array(data))
            presetSHA = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            message = "Local preset resource inspection complete. Field meanings remain unknown."
        } catch { message = error.localizedDescription }
    }
    private func choose(resourceBank: Bool) {
        let p = NSOpenPanel()
        p.canChooseDirectories = false
        p.allowsMultipleSelection = false
        p.allowedContentTypes = [UTType(filenameExtension: resourceBank ? "bin" : "fwsc") ?? .data]
        guard p.runModal() == .OK, let url = p.url else { return }
        if resourceBank { resource = []; resourceSHA = "" } else { report = nil }
        do {
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            let maximum = resourceBank ? 172032 : 2097152
            let data = try input.read(upToCount: maximum + 1) ?? Data()
            guard data.count <= maximum else { throw FXError("File exceeds the research size limit.") }
            let hash: ([UInt8]) -> String = { bytes in
                SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
            }
            if resourceBank {
                resource = try HushResearch.inspectResource(Array(data))
                resourceSHA = hash(Array(data))
            } else {
                report = try HushResearch.inspect(Array(data), hash: hash)
            }
            message = "Local inspection complete. No device commands sent."
        } catch { message = error.localizedDescription }
    }
}

