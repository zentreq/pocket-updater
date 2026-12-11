// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AppKit
import CoreBluetooth
import IOBluetooth
import CryptoKit
import UniformTypeIdentifiers

// Native standard RCSP dual-bank update plus explicit identity and service discovery.
final class BluetoothOTAProbe: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    struct Peer: Identifiable {
        let id: UUID
        let name: String
        let rssi: Int
        let advertised: String
    }
    @Published private(set) var peers: [Peer] = []
    @Published private(set) var managementBusy=false
    @Published private(set) var managementSnapshot:V100ManagementSnapshot?
    private var managementSession:V100ManagementSession?
    private var managementBytes=Data()
    var canManageV100:Bool {
        labMode && labReady && active && !writing && !managementBusy && !waitingForIdentity && !waitingForControlRelease &&
        chosen?.state == .connected && chosen?.identifier == selection &&
        controlWrite?.properties.contains(.writeWithoutResponse)==true && controlNotify != nil
    }
    func refreshManagement(){startManagement(.refresh)}
    func setManagementRole(_ role:V100MusicRole) {
        guard role.writeObserved,managementSnapshot?.blankTargetProfile==true,managementSnapshot?.originalIndicators==true else{return}
        startManagement(.role(role))
    }
    func returnManagementOriginal() {
        guard managementSnapshot != nil else{return}
        startManagement(.original)
    }
    private func startManagement(_ operation:V100ManagementSession.Operation) {
        guard canManageV100,let p=chosen,let n=controlNotify else{return}
        managementSnapshot=nil;managementBusy=true;managementSession=V100ManagementSession(operation);managementBytes=Data()
        status="V100 management transaction in progress…"
        deadline(6){[weak self] in self?.failed("Management subscription timed out. Reconnect and inspect.")}
        if n.isNotifying {sendManagement(p)} else {p.setNotifyValue(true,for:n)}
    }
    private func sendManagement(_ p:CBPeripheral) {
        guard chosen === p,labMode,managementBusy,let session=managementSession,
              let request=session.request,let c=controlWrite,p.state == .connected,
              p.maximumWriteValueLength(for:.withoutResponse)>=request.count,
              p.canSendWriteWithoutResponse else{failed("Management request cannot be queued safely; reconnect and inspect.");return}
        managementBytes=Data()
        deadline(6){[weak self] in self?.failed("Management response timed out; do not retry an uncertain write without reading again.")}
        labEvent("management-tx",Self.labHex(request))
        p.writeValue(request,for:c,type:.withoutResponse)
    }
    private func receiveManagement(_ p:CBPeripheral,_ d:Data) {
        guard var session=managementSession,managementBusy,labMode else{return}
        do {
            guard d.count<=128-managementBytes.count else{throw V100ManagementError("Oversized management response")}
            managementBytes.append(d)
            guard let length=try V100ManagementSession.completeLength(managementBytes),managementBytes.count==length else{return}
            labEvent("management-rx",Self.labHex(managementBytes))
            try session.accept(managementBytes)
            timeout?.cancel();timeout=nil;managementSession=session
            if session.complete {
                managementSnapshot=session.snapshot;managementSession=nil;managementBusy=false;managementBytes=Data()
                status="Management exchange completed with matching readback. Inspect the reported fields."
                note(status)
            } else {sendManagement(p)}
        } catch {failed(error.localizedDescription)}
    }
    @Published private(set) var labMode=false
    @Published private(set) var labReady=false
    @Published private(set) var labSnapshots:[UUID:BLELabSnapshot]=[:]
    private var labPending:[ObjectIdentifier:Int]=[:]
    private var labStart:Double=0
    var canStartLab:Bool {!active && !writing && !scanning && !pendingScan && !restartAutoScanPending}
    var labSelected:BLELabSnapshot? {selection.flatMap{labSnapshots[$0]}}
    var labPeers:[Peer] {peers.filter{labSnapshots[$0.id] != nil}.sorted{$0.rssi==$1.rssi ? $0.id.uuidString<$1.id.uuidString : ($0.rssi==127 ? false : ($1.rssi==127 ? true : $0.rssi>$1.rssi))}}
    func scanLab(){guard canStartLab else{return};scan(research:true)}
    private func labEvent(_ kind:String,_ detail:String) {
        guard labMode,let id=chosen?.identifier ?? selection,var snap=labSnapshots[id] else{return}
        snap.event(kind,detail,elapsed:ProcessInfo.processInfo.systemUptime-labStart);labSnapshots[id]=snap
    }
    private static func labHex(_ d:Data)->String {d.prefix(512).map{String(format:"%02x",$0)}.joined()}
    private func captureLabAdvertisement(_ p:CBPeripheral,name:String,data:[String:Any],rssi:Int) {
        let id=p.identifier
        guard labSnapshots[id] != nil || labSnapshots.count<128 else{return}
        var snap=labSnapshots[id] ?? BLELabSnapshot(uuid:id.uuidString,name:String(name.prefix(256)),capturedAt:Date())
        if name != "Unnamed device"{snap.name=String(name.prefix(256))}
        snap.recordRSSI(rssi)
        func ids(_ key:String)->[String] {Array(Set((data[key] as? [CBUUID] ?? []).prefix(128).map(short))).sorted()}
        if data[CBAdvertisementDataServiceUUIDsKey] != nil {snap.advertisedServices=ids(CBAdvertisementDataServiceUUIDsKey)}
        if data[CBAdvertisementDataOverflowServiceUUIDsKey] != nil {snap.overflowServices=ids(CBAdvertisementDataOverflowServiceUUIDsKey)}
        if data[CBAdvertisementDataSolicitedServiceUUIDsKey] != nil {snap.solicitedServices=ids(CBAdvertisementDataSolicitedServiceUUIDsKey)}
        if let m=data[CBAdvertisementDataManufacturerDataKey] as? Data {snap.manufacturerHex=Self.labHex(m)}
        if let m=data[CBAdvertisementDataServiceDataKey] as? [CBUUID:Data] {
            var fields=[String:String]();for (k,v) in m.prefix(128){fields[short(k)]=Self.labHex(v)};snap.serviceData=fields
        }
        if let n=data[CBAdvertisementDataIsConnectable] as? NSNumber {snap.connectable=n.boolValue}
        if let n=data[CBAdvertisementDataTxPowerLevelKey] as? NSNumber {snap.txPower=n.intValue}
        labSnapshots[id]=snap
    }
    func connectLab() {
        guard labMode,!active,!writing,!pendingScan,!restartAutoScanPending,let id=selection,
              var snap=labSnapshots[id],snap.advertisementCount>0 || snap.systemConnected,
              let p=peripherals[id],let c=central,c.state == .poweredOn,
              p.state == .disconnected || p.state == .connected else{return}
        labReady=false;labPending=[:];offerForgetRecovery=false;forgetNeedsSettings=false;identityOnly=true
        snap.services=[];snap.discoveryComplete=false;snap.identity=nil;snap.events=[];snap.droppedEvents=0;labSnapshots[id]=snap
        connectFresh(p,c,requiredForget:false,pairedRecordRetained:false)
        labEvent("connect","Selected UUID; no forget, no automatic identity query, no RCSP")
    }
    var canReadLabIdentity:Bool {
        labMode && labReady && active && !writing && !managementBusy && canReadIdentity && !waitingForIdentity && !waitingForControlRelease && chosen?.state == .connected && identity.isEmpty
    }
    func readLabIdentity(){guard canReadLabIdentity else{return};readIdentity()}
    @Published var selection: UUID? { didSet { if selection != oldValue { authorized=false } } }
    @Published var showAll = false
    @Published var authorized = false
    @Published private(set) var topology: RCSPInstallSession.ApplicationTopology?
    @Published private(set) var topologyText = "Not validated"
    private let discoveryServices = [CBUUID(string:"AE00"), CBUUID(string:"AE40"), CBUUID(string:"03B80E5A-EDE8-4B33-A751-6CE34EC4C700")]
    private let rememberedKey = "PocketUpdater.verifiedBLEPeers"
    private let rememberedAddressesKey = "PocketUpdater.verifiedBLEAddresses"
    private var forgetRequiredForSelection = false
    @Published private(set) var retainedPairingWarning = false
    private func isKnown(_ p:CBPeripheral,_ address:String,_ c:CBCentralManager) -> Bool {
        let ids=UserDefaults.standard.stringArray(forKey:rememberedKey) ?? []
        let addresses=UserDefaults.standard.stringArray(forKey:rememberedAddressesKey) ?? []
        return ids.contains(p.identifier.uuidString) || addresses.contains(address) || pairedAddress(address) || systemConnected(address,p.identifier,c) || p.state != .disconnected || ids.contains { value in
            guard let id=UUID(uuidString:value),let old=peripherals[id] else{return false}
            return resolvedAddress(old,c) == address
        }
    }
    // A healthy bond is allowed, as in the captured vendor transaction.
    var connectButtonTitle:String {"Connect & Validate"}
    @Published private(set) var offerForgetRecovery=false
    private var recoveryAttempted=false
    private var loaderDirectAttempted=false
    private func supportedName(_ name:String) -> Bool {
        let n=name.lowercased()
        return ["sinco","smc-pad","starrypad","footctrl","chocolate","m-vave","mvave","smk","tank","cube baby","galaxia","elemental","pocket amp","fm-1","ir box","blackbox"].contains(where:{n.contains($0)})
    }
    var visiblePeers: [Peer] {
        let ordered=peers.sorted { a,b in
            let rank:(Peer)->Int = { $0.rssi != 127 ? 0 : ($0.advertised == "System-connected" ? 1 : 2) }
            if rank(a) != rank(b) {return rank(a) < rank(b)}
            return a.rssi > b.rssi
        }
        var seen=Set<String>()
        return ordered.filter { peer in
            let live=peer.rssi != 127 || peer.advertised == "System-connected"
            guard (live || showAll || (active && peer.id == selection)),
                  (showAll || peer.id == selection || supportedName(peer.name) || peer.advertised.contains("AE00") || peer.advertised.contains("AE40") || peer.advertised.contains("03B80E5A") || peer.advertised == "System-connected") else{return false}
            // Only collapse exact resolved addresses, never matching names.
            if let c=central,let p=peripherals[peer.id],let address=resolvedAddress(p,c) {
                if active && peer.id == selection {return true}
                if active,let id=selection,let selected=peripherals[id],resolvedAddress(selected,c) == address {return false}
                return seen.insert(address).inserted
            }
            return true
        }
    }
    @Published private(set) var status = "Click Scan Bluetooth. Standard dual-bank firmware writer available for admitted packages."
    @Published private(set) var log = ""
    @Published private(set) var active = false
    @Published private(set) var scanning = false
    @Published private(set) var canReadIdentity = false
    @Published private(set) var identity = ""
    // Historical readback, never used for write admission.
    @Published private(set) var lastIdentityText = ""
    @Published private(set) var restartVerification = ""
    @Published private(set) var transferMetrics = ""
    @Published private(set) var phaseProgressKnown = false
    @Published var verboseTransferLog = false
    private var identityOnly = false
    private var restartAutoScanPending=false
    private var postRestartAddress:String?
    private var postRestartApplicationPeer:UUID?
    private var transferPhase=""
    private var phaseStart:Double=0
    private var lastMetricUpdate:Double=0
    private var installStart:Double=0
    private var lastTransferLogBytes=0
    private var transferBlocks=0
    private var lastWriteMTU:Int?
    @Published private(set) var rcspAvailable = false
    @Published private(set) var packageText = "No package inspected."
    // macOS has no public BLE unpair API. Only the explicitly selected,
    // address-resolved controller may be forgotten. Never match by name.
    private var forgetAddress: String?
    private var forgetOriginalID: UUID?
    private var forgetGeneration = 0
    private var forgetStarted: Double = 0
    @Published private(set) var forgetNeedsSettings = false
    private var forgetAdvertisements = 0
    private var forgetUUIDMatches = 0
    private var forgetAddressMatches = 0
    private var forgetUnresolved = 0
    private var forgetLastGate = "No matching advertisement"
    private struct ForgetCandidate {
        let peripheral: CBPeripheral
        let address: String?
        let seen: Double
    }
    private var forgetCandidates = [UUID:ForgetCandidate]()
    private var freshOTAPeer: UUID?
    @Published private(set) var forgetStatus = "Only for connection recovery"
    private func normalizedAddress(_ value:String?) -> String? {
        guard let value=value else{return nil}
        let a=value.lowercased().replacingOccurrences(of:":",with:"").replacingOccurrences(of:"-",with:"")
        guard a.range(of:"^[0-9a-f]{12}$",options:.regularExpression) != nil,
              a != "000000000000",a != "ffffffffffff" else{return nil}
        return a
    }
    private func resolvedAddress(_ p:CBPeripheral,_ c:CBCentralManager) -> String? {
        // Same undocumented selector used by Bleak's optional macOS address resolver.
        let selector=NSSelectorFromString("retrieveAddressForPeripheral:")
        guard c.responds(to:selector),let value=c.perform(selector,with:p)?.takeUnretainedValue() as? Data,value.count == 6 else{return nil}
        return normalizedAddress(value.map{String(format:"%02x",$0)}.joined())
    }
    private func pairedDevice(_ address:String) -> IOBluetoothDevice? {
        let devices=IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        return devices.first{normalizedAddress($0.addressString) == address}
    }
    private func pairedAddress(_ address:String) -> Bool {pairedDevice(address) != nil}
    func openBluetoothSettings() {
        let pane = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 13 ? "x-apple.systempreferences:com.apple.BluetoothSettings" : "x-apple.systempreferences:com.apple.preferences.Bluetooth"
        if let url=URL(string:pane) {NSWorkspace.shared.open(url)}
    }
    private func systemConnected(_ address:String,_ id:UUID,_ c:CBCentralManager) -> Bool {
        c.retrieveConnectedPeripherals(withServices:discoveryServices).contains {
            $0.identifier == id || resolvedAddress($0,c) == address
        }
    }
    private var central: CBCentralManager?
    private var peripherals: [UUID:CBPeripheral] = [:]
    private var chosen: CBPeripheral?
    private var controlWrite: CBCharacteristic?
    private var controlNotify: CBCharacteristic?
    private var waitingForIdentity = false
    private var waitingForControlRelease = false
    private enum ProbeSubscription { case idle, disabling, enabling }
    private var probeSubscription: ProbeSubscription = .idle
    private var probePairAttempts = 0
    private var pairingRxCount = 0
    private var pairingTxCount = 0
    private var verifiedPeer: UUID?
    private var nextRCSPSequence: UInt8 = 0
    private var identityBytes = [UInt8]()
    private var timeout: DispatchWorkItem?
    private var pendingScan = false
    private var pendingServices = Set<CBUUID>()
    private var rcspWrite = false, rcspNotify = false
    private var otaWrite: CBCharacteristic?, otaNotify: CBCharacteristic?
    @Published private(set) var writing = false
    @Published var crossModel = false { didSet { if crossModel != oldValue { authorized=false } } }
    @Published var singleBank = false { didSet { if singleBank != oldValue { authorized=false } } }
    private var originalOTAPeer: UUID?
    private var originalOTAAddress: String?
    private var loaderScanRefresh = 0
    private var loaderAdvertisementCount = 0
    private var loaderDiagnosticPeers = Set<UUID>()
    private var loaderVendorCount = 0
    private var loaderRejectedBindings = 0
    private var loaderAttemptConnected = false
    private var boundLoaderPeer: UUID?
    private var loaderScanning = false
    private var loaderCandidates = [UUID:CBPeripheral]()
    private var reconnectingLoader = false
    private var reconnectAttempts = 0
    private var reconnectGeneration = 0
    private var reconnectDeadline: Double = 0
    private var probingTopology = false
    private var pairing: JieliHashPair?
    private var pairingGeneration = 0
    private var pairingChallengeSent = false
    @Published private(set) var pairingStatus = "Not paired"
    var canProbeTopology: Bool { !labMode && !writing && rcspAvailable && !waitingForIdentity && !waitingForControlRelease && chosen?.state == .connected && PadWriteAdmission.normalIdentity(identity) }
    var admissionText: String {
        guard let f=selectedFile, !identity.isEmpty else { return "Select firmware and read device identity." }
        do { try PadWriteAdmission.check(f.info,sha:f.sha,live:identity,experimentalConfirmed:true,crossModelConfirmed:crossModel); return crossModel ? "Laboratory admission: \(identity) → \(f.info.identity). All decoded member CRCs pass. Physical board/layout compatibility is NOT verified." : "Host policy permits this selection; device eligibility and topology still required." }
        catch { return error.localizedDescription }
    }
    @Published private(set) var selectedFile: PadFirmwareFile?
    @Published private(set) var writeProgress: Double = 0
    private var session: RCSPInstallSession?
    private var decoder=PadRCSPDecoder()
    private var outgoing=[Data](), inFlight=false
    private var completion: ((String)->Void)?
    private var totalDeadline: Double=0
    private var postRestartIdentity: String?
    private var postRestartPeer: UUID?
    var installBlocker: String? {
        guard !labMode else{return "Bluetooth Lab is read-only. Disconnect and scan from Bluetooth OTA first."}
        guard !writing else {return "Bluetooth operation in progress."}
        guard active, chosen?.state == .connected, selection == chosen?.identifier else {return "Connect & Validate the selected Bluetooth device."}
        guard freshOTAPeer == chosen?.identifier else {return "Selected-device connection preflight not completed."}
        guard rcspAvailable, !waitingForIdentity, PadWriteAdmission.normalIdentity(identity) else {return "Live SINCO identity or RCSP service not verified."}
        guard pairingStatus == "Verified", verifiedPeer == chosen?.identifier, otaNotify?.isNotifying == true, let topology=topology else {return "Complete Jieli pairing and topology validation."}
        guard topology != .unsupported else {return "Unsupported bank/loader topology; no update commands sent."}
        guard (topology == .singleBank) == singleBank else {return topology == .singleBank ? "Enable experimental single-bank OTA for this device." : "Disable single-bank OTA for this dual-bank device."}
        guard let f=selectedFile else {return "Choose firmware."}
        do {try PadWriteAdmission.check(f.info,sha:f.sha,live:identity,experimentalConfirmed:true,crossModelConfirmed:crossModel)}
        catch {return error.localizedDescription}
        return nil
    }
    var canInstall: Bool { installBlocker == nil }
    var firmwareWriting: Bool { writing && !probingTopology }
    func open() { if central == nil || (!active && !scanning && peers.isEmpty) {scan()} }
    func chooseWriteFile() {
        do { if let f=try PadFirmwareFile.choose(){ authorized=false; selectedFile=f; crossModel=false; singleBank=false; packageText="\(f.info.identity) · \(f.experimental ? "experimental reconstruction" : "full FWSC")\nSHA-256 \(f.sha)\nDecoded member CRCs: \(f.info.allDecodedMembersValid ? "all pass" : "not fully validated")" } }
        catch { selectedFile=nil; authorized=false; packageText=error.localizedDescription }
    }
    func startWrite(confirmed:Bool, finished:@escaping (String)->Void) {
        guard confirmed,canInstall,let f=selectedFile,let p=chosen,let n=otaNotify else {finished("BLE preflight incomplete");return}
        do {
            try PadWriteAdmission.check(f.info,sha:f.sha,live:identity,experimentalConfirmed:confirmed,crossModelConfirmed:crossModel)
            probingTopology=false; note("Host admission: \(identity) -> \(f.info.identity), cross-model=\(crossModel), SHA-256 \(f.sha)"); originalOTAPeer=p.identifier; originalOTAAddress=central.flatMap{resolvedAddress(p,$0)}; boundLoaderPeer=nil; loaderScanning=false; loaderCandidates=[:]; reconnectingLoader=false; reconnectAttempts=0; reconnectGeneration += 1; session=try RCSPInstallSession(ufw:f.info.ufw,profile:singleBank ? .bleSingleBank : .bleDualBank, initialSequence:nextRCSPSequence); decoder=PadRCSPDecoder();outgoing=[];inFlight=false
            postRestartIdentity=nil;postRestartPeer=nil;postRestartApplicationPeer=nil;postRestartAddress=nil;restartAutoScanPending=false;restartVerification=""
            installStart=ProcessInfo.processInfo.systemUptime;transferPhase="";phaseStart=installStart;lastMetricUpdate=0;lastTransferLogBytes=0;transferBlocks=0;lastWriteMTU=nil
            transferMetrics="Preparing update…";phaseProgressKnown=false
            completion=finished;writing=true;writeProgress=0;totalDeadline=installStart+600
            guard n.isNotifying, verifiedPeer == p.identifier, p.state == .connected else {throw PadRCSPError("Validated RCSP connection changed; reconnect and validate before installing")}
            note("Reusing verified Jieli authentication on unchanged connected UUID; no second reset. Rechecking target topology before eligibility.")
            try beginWrite()
        } catch {endWrite("Stopped: \(error.localizedDescription)")}
    }
    func probeTopology() {
        guard canProbeTopology,let p=chosen,let n=otaNotify,p.state == .connected,!waitingForControlRelease else {return}
        identityOnly=false
        do {
            session=try RCSPInstallSession(ufw:[],profile:.bleProbe); probingTopology=true
            decoder=PadRCSPDecoder();outgoing=[];inFlight=false;writing=true;writeProgress=0
            totalDeadline=ProcessInfo.processInfo.systemUptime+50;probePairAttempts=1
            note("Read-only RCSP target info probe; no eligibility, update entry or data transfer")
            startProbeSubscription(p,n)
        } catch {endWrite("Topology probe stopped: \(error.localizedDescription)")}
    }
    // Only the non-writing probe may retry a silent pairing attempt.
    private func startProbeSubscription(_ p:CBPeripheral,_ n:CBCharacteristic) {
        guard writing,probingTopology,chosen === p,p.state == .connected else {endWrite("Read-only probe connection lost");return}
        pairing=nil;pairingGeneration += 1;pairingChallengeSent=false;pairingStatus="Pairing…";verifiedPeer=nil
        pairingRxCount=0;pairingTxCount=0;outgoing=[];inFlight=false
        status="Refreshing RCSP notifications (attempt \(probePairAttempts)/2)…"
        note("AE02 notification state before probe: \(n.isNotifying); attempt \(probePairAttempts)/2")
        deadline(8){[weak self] in self?.endWrite("AE02 notification subscription timed out; no firmware commands sent.")}
        if n.isNotifying {
            probeSubscription = .disabling;p.setNotifyValue(false,for:n)
        } else {
            probeSubscription = .enabling;p.setNotifyValue(true,for:n)
        }
    }
    private func pairingTimedOut() {
        note("Pairing timeout: AE01 chunks submitted=\(pairingTxCount), AE02 notifications=\(pairingRxCount), queued=\(outgoing.count), inFlight=\(inFlight)")
        if probingTopology,probePairAttempts == 1,pairingRxCount == 0,pairing?.phase == .waiting,
           pairingTxCount > 0,outgoing.isEmpty,!inFlight,let p=chosen,let n=otaNotify,p.state == .connected,
           ProcessInfo.processInfo.systemUptime+20 < totalDeadline {
            probePairAttempts=2
            note("No AE02 response; retrying read-only pairing once on the same connected UUID with fresh challenge and subscription.")
            startProbeSubscription(p,n);return
        }
        endWrite(probingTopology ? "Jieli hash-pair timed out. No eligibility or firmware transfer attempted. No unpaired fallback." : "Jieli hash-pair timed out. No unpaired RCSP fallback. Keep device powered if in loader mode.")
    }
    private func writeTimeout() {deadline(25){[weak self] in self?.endWrite(self?.probingTopology == true ? "Read-only RCSP response timed out; no firmware transfer initiated." : "BLE RCSP response timed out. Keep device powered and use its vendor recovery path.")}}
    private func beginPairing() throws {
        guard writing,session != nil,pairing == nil,let p=chosen,let n=otaNotify,n.isNotifying,p.state == .connected else {throw PadRCSPError("Pairing preflight incomplete")}
        pairing=try JieliHashPair.fresh();pairingGeneration += 1;let generation=pairingGeneration
        pairingChallengeSent=false;pairingRxCount=0;pairingTxCount=0;verifiedPeer=nil;pairingStatus="Pairing…";status="Jieli hash-pair: resetting session…"
        note("Jieli hash-pair reset; fresh challenge follows. No firmware commands yet.")
        try enqueueRaw([JieliHashPair.resetFrame])
        deadline(10){[weak self] in self?.pairingTimedOut()}
        DispatchQueue.main.asyncAfter(deadline:.now()+(probingTopology ? 1.0 : 0.5)){[weak self] in
            guard let self=self,self.writing,self.pairingGeneration == generation,self.chosen === p,let pair=self.pairing else{return}
            do {
                self.pairingChallengeSent=true
                try self.enqueueRaw([pair.challengeFrame])
                self.note("Jieli hash-pair challenge queued (16 random bytes); pending BLE chunks=\(self.outgoing.count)")
                self.status="Jieli hash-pair: awaiting verified response…"
            } catch {self.endWrite("Pairing stopped: \(error.localizedDescription)")}
        }
    }
    private func receivePairing(_ data:Data) {
        pairingRxCount += 1;note("AE02 pairing notification: \(data.count) bytes")
        do {
            guard var pair=pairing,ProcessInfo.processInfo.systemUptime<totalDeadline else {throw PadRCSPError("Pairing session unavailable")}
            let replies=try pair.receive(Array(data))
            guard pairingChallengeSent || pair.phase == .waiting else {throw PadRCSPError("Pairing reply before fresh challenge")}
            pairing=pair;try enqueueRaw(replies)
            if pair.phase == .verified {note("Jieli hash-pair peer response verified; awaiting completion")}
            if pair.phase == .complete {
                pairing=nil;pairingGeneration += 1;pairingChallengeSent=false
                pairingStatus="Verified";verifiedPeer=chosen?.identifier;note("Jieli hash-pair completed on selected peer")
                try beginWrite()
            }
        } catch {endWrite("Jieli hash-pair refused: \(error.localizedDescription). No unpaired RCSP fallback.")}
    }
    private func beginWrite() throws {
        guard pairingStatus == "Verified",pairing == nil,let p=chosen,p.state == .connected,verifiedPeer == p.identifier,otaNotify?.isNotifying == true,var s=session else{throw PadRCSPError("No paired BLE session")}
        let packet: PadRCSPPacket
        if reconnectingLoader {
            packet=try s.resumeAfterReconnect(samePeer:chosen?.identifier == boundLoaderPeer && boundLoaderPeer != nil)
            reconnectingLoader=false; reconnectGeneration += 1
            status="Checking reconnected mandatory loader before firmware transfer…"
        } else { packet=try s.begin();status="Reading RCSP bank topology before any update command…" }
        session=s;try enqueue([packet]);writeTimeout()
    }
    private func enqueue(_ packets:[PadRCSPPacket]) throws {
        var frames=[[UInt8]]()
        for packet in packets {
            if packet.opcode != 0xe5 || packet.payload.isEmpty || verboseTransferLog {
                note(String(format:"TX RCSP %02X seq=%d payload=%d",packet.opcode,packet.sequence,packet.payload.count))
            }
            frames.append(try packet.encode())
        }
        try enqueueRaw(frames)
    }
    private func enqueueRaw(_ frames:[[UInt8]]) throws {
        guard let p=chosen,let c=otaWrite,p.state == .connected else {throw PadRCSPError("BLE connection unavailable")}
        let type:CBCharacteristicWriteType=c.properties.contains(.write) ? .withResponse : .withoutResponse
        let mtu=p.maximumWriteValueLength(for:type)
        guard mtu>0,mtu<=1024 else {throw PadRCSPError("Invalid BLE write MTU")}
        if lastWriteMTU != mtu {lastWriteMTU=mtu;note("AE01 maximum write length: \(mtu) B (\(type == .withResponse ? "with response" : "without response"))")}
        for bytes in frames {for i in stride(from:0,to:bytes.count,by:mtu){outgoing.append(Data(bytes[i..<min(i+mtu,bytes.count)]))}}
        guard outgoing.count<=1024 else{throw PadRCSPError("BLE send queue overflow")}
        pump()
    }
    private func pump(){
        guard writing,let p=chosen,let c=otaWrite,p.state == .connected else{return}
        if c.properties.contains(.write){
            if !inFlight && !outgoing.isEmpty {
                inFlight=true;let d=outgoing.removeFirst()
                if pairing != nil {pairingTxCount += 1;note("AE01 pairing chunk submitted: \(d.count) bytes (with response)")}
                p.writeValue(d,for:c,type:.withResponse)
            }
        } else {
            while !outgoing.isEmpty && p.canSendWriteWithoutResponse {
                let d=outgoing.removeFirst()
                if pairing != nil {pairingTxCount += 1;note("AE01 pairing chunk submitted: \(d.count) bytes (without response)")}
                p.writeValue(d,for:c,type:.withoutResponse)
            }
        }
    }
    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral){if chosen === peripheral{pump()}}
    private func receiveOTA(_ data:Data) {
        do {
            guard ProcessInfo.processInfo.systemUptime<totalDeadline,var s=session else{throw PadRCSPError("BLE session limit reached")}
            for packet in try decoder.append(Array(data)) {
                // Reboot can be acknowledged or followed by immediate disconnect.
                if s.stage == .rebootAcknowledged {continue}
                if packet.opcode != 0xe5 || verboseTransferLog || packet.payload == [0,0,0,0,0,0] {
                    note(String(format:"RX RCSP %02X seq=%d status=%d payload=%d",packet.opcode,packet.sequence,Int(packet.status ?? 255),packet.payload.count))
                }
                if verboseTransferLog,packet.opcode == 0xe5,packet.command,packet.payload.count == 6 {
                    note("E5 offset=\(PadRCSPPacket.be(packet.payload.prefix(4))) length=\(PadRCSPPacket.be(packet.payload.suffix(2)))")
                }
                if s.stage == .features || s.stage == .reconnectFeatures {
                    let attrs=try RCSPInstallSession.attributes(packet.payload)
                    note("Target info (private fields redacted): " + RCSPInstallSession.describeTopology(attrs))
                }
                if !packet.command && [UInt8(0xe1),0xe2,0xe3,0xe6,0x0b,0xe7].contains(packet.opcode) {
                    note(String(format:"RCSP %02X result bytes: %@",packet.opcode,packet.payload.isEmpty ? "(empty)" : packet.payload.map { String(format:"%02x",$0) }.joined(separator:" ")))
                }
                let wasLoaderFeatures=s.stage == .reconnectFeatures
                let wasTransfer=s.stage == .transfer
                let previousPhase=s.transferPhaseName
                let previousRequested=s.transferRequestedBytes
                let previousUnique=s.transferUniqueBytes
                let previousTotal=s.transferReportedTotal
                let replies=try s.receive(packet);session=s
                if !probingTopology {
                    if wasTransfer && s.stage != .transfer {
                        note("\(previousPhase) phase complete: \(previousRequested) payload bytes requested, \(previousUnique) unique bytes, E8 total=\(previousTotal.map{String($0)} ?? "unknown").")
                    }
                    if s.stage == .transfer {
                        updateTransferMetrics(s,packet:packet)
                    } else {
                        phaseProgressKnown=false
                        transferMetrics="\(s.stage) · elapsed \(Int(ProcessInfo.processInfo.systemUptime-installStart)) s"
                    }
                }
                if wasLoaderFeatures && s.stage == .entering {note("Validated bound loader: \(s.topologyDescription)")}
                if s.stage == .topologyRead {
                    finishTopology(s);return
                }
                try enqueue(replies)
                status="BLE RCSP: \(s.stage)";writeTimeout()
                if s.stage == .rebootAcknowledged {
                    note("Matching successful E7 reboot acknowledgement; waiting for disconnect.")
                    status="Firmware verified; reboot acknowledged. Waiting for restart…"
                    deadline(15){[weak self] in self?.endWrite("Firmware verification and reboot acknowledgement received, but restart not observed. Recheck device identity using vendor guidance.")}
                    return
                }
                if s.stage == .awaitingReconnect {
                    guard outgoing.isEmpty,let p=chosen,let c=central,p.identifier == originalOTAPeer else { throw PadRCSPError("Cannot bind loader handoff to original BLE UUID") }
                    boundLoaderPeer=nil;loaderDirectAttempted=false
                    reconnectingLoader=true;reconnectAttempts=0;reconnectGeneration += 1
                    loaderScanRefresh=0;loaderAdvertisementCount=0;loaderAttemptConnected=false;loaderDiagnosticPeers=[];loaderVendorCount=0;loaderRejectedBindings=0
                    reconnectDeadline=min(totalDeadline,ProcessInfo.processInfo.systemUptime+85)
                    note("Loader route acknowledged: \(s.routeResult ?? 255). Waiting for device-initiated disconnect; vendor-style direct UUID reconnect for legacy response, bound scan fallback.")
                    status="Waiting for original device's loader…"
                    deadline(85){[weak self] in
                        guard let self=self else{return}
                        self.endWrite("Loader reconnect timed out (advertisements=\(self.loaderAdvertisementCount), attempts=\(self.reconnectAttempts)). Keep device powered; use the same firmware with vendor recovery.")
                    }
                    let generation=reconnectGeneration
                    // Vendor capture shows the device disconnecting itself.
                    // Do not cancel immediately after 0B. If offline callback
                    // never arrives, cancel our connection once after six seconds.
                    DispatchQueue.main.asyncAfter(deadline:.now()+6){[weak self] in
                        guard let self=self,self.writing,self.reconnectingLoader,self.reconnectGeneration == generation else{return}
                        self.note("Loader offline wait expired; old peripheral state=\(p.state.rawValue).")
                        if p.state == .disconnected {self.reconnectLoaderAfterDisconnect();return}
                        c.cancelPeripheralConnection(p)
                        DispatchQueue.main.asyncAfter(deadline:.now()+2){[weak self] in
                            guard let self=self,self.writing,self.reconnectingLoader,self.reconnectGeneration == generation else{return}
                            if p.state == .disconnected {self.reconnectLoaderAfterDisconnect()} else {self.scanForLoader()}
                        }
                    }
                    return
                }
                if s.stage == .loaderRequired {throw PadRCSPError("Unexpected loader handoff on this profile")}
                if s.stage == .verified {
                    postRestartIdentity=selectedFile?.info.identity;postRestartPeer=chosen?.identifier
                    postRestartApplicationPeer=originalOTAPeer;postRestartAddress=originalOTAAddress
                    restartVerification="Device verified transfer; awaiting reboot and live identity."
                    phaseProgressKnown=true;writeProgress=1
                    transferMetrics="Device verification passed · elapsed \(Int(ProcessInfo.processInfo.systemUptime-installStart)) s"
                    let reboot=try s.reboot();session=s;try enqueue([reboot]);status="Device verified firmware; requesting restart. Reconnect and verify identity.";writeTimeout()
                }
            }
        } catch {endWrite("Stopped: \(error.localizedDescription)")}
    }
    private func updateTransferMetrics(_ s:RCSPInstallSession,packet:PadRCSPPacket) {
        let now=ProcessInfo.processInfo.systemUptime
        let phase=s.transferPhaseName
        if transferPhase != phase {
            transferPhase=phase;phaseStart=now;lastMetricUpdate=0;lastTransferLogBytes=0;transferBlocks=0
            phaseProgressKnown=false;writeProgress=0
            note("Starting \(phase.lowercased()) transfer phase.")
        }
        if packet.command,packet.opcode == 0xe5,packet.payload.count == 6,packet.payload != [0,0,0,0,0,0] {transferBlocks += 1}
        let sent=s.transferRequestedBytes
        let unique=s.transferUniqueBytes
        let total=s.transferReportedTotal
        let elapsed=max(0.001,now-phaseStart)
        if packet.opcode == 0xe8 {note("E8 \(phase): total=\(total.map{String($0)} ?? "unknown") B, current=\(s.transferReportedCurrent.map{String($0)} ?? "unknown") B")}
        guard now-lastMetricUpdate >= 0.5 || packet.opcode == 0xe8 else{return}
        lastMetricUpdate=now
        if let estimate=s.estimatedPhaseProgress {phaseProgressKnown=true;writeProgress=estimate} else {phaseProgressKnown=false}
        let speed=Double(sent)/elapsed
        let eta:String
        if let total=total,elapsed>=3,unique>0,unique<total {
            eta=" · ETA ~\(Int(ceil(Double(total-unique)*elapsed/Double(unique)))) s"
        } else {eta=""}
        let totalText=total.map{String(format:" / %.1f KiB reported",Double($0)/1024)} ?? " · total unknown"
        transferMetrics=String(format:"%@ · %.1f KiB unique%@ · %.1f KiB/s requested · elapsed %d s%@",phase,Double(unique)/1024,totalText,speed/1024,Int(now-installStart),eta)
        if sent-lastTransferLogBytes >= 16384 {
            lastTransferLogBytes=sent
            note("\(transferMetrics) · \(transferBlocks) E5 blocks (queued payload; not flash readback)")
        }
    }
    private func reconnectLoaderAfterDisconnect() {
        guard reconnectingLoader,writing,session?.stage == .awaitingReconnect,
              let original=originalOTAPeer,let c=central else{return}
        guard session?.routeResult == 0,!loaderDirectAttempted else{scanForLoader();return}
        loaderDirectAttempted=true;reconnectGeneration += 1;let generation=reconnectGeneration
        note("Vendor-style loader reconnect: retrieve original UUID after one-second settle.")
        DispatchQueue.main.asyncAfter(deadline:.now()+1){[weak self] in
            guard let self=self,self.writing,self.reconnectingLoader,self.reconnectGeneration == generation else{return}
            guard let p=c.retrievePeripherals(withIdentifiers:[original]).first(where:{$0.identifier == original}),
                  p.state == .disconnected || p.state == .connected else{self.scanForLoader();return}
            if let expected=self.originalOTAAddress,let observed=self.resolvedAddress(p,c),expected != observed {
                self.note("Retrieved original UUID returned conflicting BLE address; using bound scan fallback.");self.scanForLoader();return
            }
            if let old=self.chosen,old !== p {old.delegate=nil}
            self.chosen=p;self.boundLoaderPeer=original;self.loaderScanning=false
            self.note("Retrieved original loader UUID; reconnect without waiting for advertisement.")
            self.retryLoaderConnection(p)
        }
    }
    private func scanForLoader() {
        guard reconnectingLoader,writing,let route=session?.routeResult,let original=originalOTAPeer,let c=central,c.state == .poweredOn,
              route == 0 || (route == 1 && session?.reconnectAddress != nil),
              ProcessInfo.processInfo.systemUptime < reconnectDeadline else {endWrite("Cannot scan for bound loader");return}
        if let old=chosen {old.delegate=nil;if old.state != .disconnected {c.cancelPeripheralConnection(old)}}
        chosen=nil;boundLoaderPeer=nil;loaderAttemptConnected=false
        resetServices();decoder=PadRCSPDecoder();outgoing=[];inFlight=false
        loaderCandidates=[:];loaderScanning=true;reconnectGeneration += 1
        let generation=reconnectGeneration
        status="Scanning for original device's loader…"
        note("Loader scan: route=\(route), original UUID=\(original.uuidString), pre-update address resolved=\(originalOTAAddress != nil), RCSP EDR address available=\(session?.reconnectEDRAddress != nil), RCSP BLE address available=\(session?.reconnectAddress != nil)")
        c.stopScan();c.scanForPeripherals(withServices:nil,options:[CBCentralManagerScanOptionAllowDuplicatesKey:true])
        refreshLoaderScan(generation)
    }
    private func refreshLoaderScan(_ generation:Int) {
        DispatchQueue.main.asyncAfter(deadline:.now()+8){[weak self] in
            guard let self=self,self.writing,self.reconnectingLoader,self.loaderScanning,self.reconnectGeneration == generation,let c=self.central,
                  ProcessInfo.processInfo.systemUptime < self.reconnectDeadline else{return}
            self.loaderScanRefresh += 1
            self.note("Loader scan refresh \(self.loaderScanRefresh); advertisements=\(self.loaderAdvertisementCount), bound candidates=\(self.loaderCandidates.count), vendor callbacks=\(self.loaderVendorCount), rejected bound callbacks=\(self.loaderRejectedBindings)")
            c.stopScan();c.scanForPeripherals(withServices:nil,options:[CBCentralManagerScanOptionAllowDuplicatesKey:true])
            self.refreshLoaderScan(generation)
        }
    }
    private func matchLoader(_ p:CBPeripheral,_ advertisement:[String:Any]) {
        guard loaderScanning,let route=session?.routeResult,let original=originalOTAPeer,let c=central else{return}
        loaderAdvertisementCount += 1
        let observed=resolvedAddress(p,c)
        let uuidMatch=p.identifier == original
        let addressMatch=originalOTAAddress != nil && observed == originalOTAAddress
        let bytes=(advertisement[CBAdvertisementDataManufacturerDataKey] as? Data).map{Array($0)} ?? []
        let manufacturer=RCSPInstallSession.loaderAddress(bytes)
        let markerMatch=session?.reconnectAddress != nil && manufacturer == session?.reconnectAddress
        let legacyEDR=RCSPInstallSession.legacyLoaderEDR(bytes)
        let edrMatch=session?.reconnectEDRAddress != nil && legacyEDR == session?.reconnectEDRAddress
        let vendor=bytes.prefix(2).elementsEqual([UInt8(0xd6),0x05])
        let ids=(advertisement[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(short)
        if vendor {loaderVendorCount += 1}
        let bound=route == 1 ? markerMatch : (edrMatch || addressMatch || (uuidMatch && (observed == nil || originalOTAAddress == nil)))
        if !bound && (uuidMatch || addressMatch || edrMatch || markerMatch) {loaderRejectedBindings += 1}
        if (vendor || uuidMatch || addressMatch || markerMatch || ids.contains("AE00")),loaderDiagnosticPeers.count < 24,loaderDiagnosticPeers.insert(p.identifier).inserted {
            note("Loader observation: vendor=\(vendor), services=\(ids.joined(separator:",")), manufacturer bytes=\(bytes.count), legacy EDR present=\(legacyEDR != nil), ATOLJ present=\(manufacturer != nil), UUID match=\(uuidMatch), address match=\(addressMatch), EDR match=\(edrMatch), ATOLJ match=\(markerMatch), state=\(p.state.rawValue), accepted binding=\(bound)")
        }
        guard bound,p.state == .disconnected else{return}
        let first=loaderCandidates.isEmpty;loaderCandidates[p.identifier]=p
        guard loaderCandidates.count == 1 else {endWrite("Ambiguous loader binding: multiple peers matched; no firmware data sent");return}
        guard first else{return}
        note("Bound loader advertisement: UUID match=\(uuidMatch), exact address match=\(addressMatch), EDR match=\(edrMatch), ATOLJ match=\(markerMatch)")
        let generation=reconnectGeneration
        DispatchQueue.main.asyncAfter(deadline:.now()+1.0){[weak self] in
            guard let self=self,self.writing,self.loaderScanning,self.reconnectGeneration == generation,self.loaderCandidates.count == 1,
                  let candidate=self.loaderCandidates.values.first else{return}
            self.central?.stopScan();self.loaderScanning=false;self.loaderCandidates=[:]
            self.chosen=candidate;self.boundLoaderPeer=candidate.identifier
            self.note("Matched fresh loader advertisement; bound UUID \(candidate.identifier.uuidString)")
            self.retryLoaderConnection(candidate)
        }
    }
    private func retryLoaderConnection(_ p: CBPeripheral) {
        guard reconnectingLoader,writing,p.identifier == boundLoaderPeer,let c=central,
              c.state == .poweredOn,reconnectAttempts < 5,ProcessInfo.processInfo.systemUptime < reconnectDeadline else {
            endWrite("Bound loader reconnect unavailable. Keep device powered; use vendor recovery with the same firmware.");return
        }
        reconnectAttempts += 1;reconnectGeneration += 1;let generation=reconnectGeneration
        loaderAttemptConnected=false
        resetServices();decoder=PadRCSPDecoder();outgoing=[];inFlight=false
        note("Loader reconnect attempt \(reconnectAttempts) to \(p.identifier.uuidString)")
        guard p.state == .disconnected || p.state == .connected else{scanForLoader();return}
        p.delegate=self
        if p.state == .connected {centralManager(c,didConnect:p)} else {c.connect(p,options:nil)}
        DispatchQueue.main.asyncAfter(deadline:.now()+10){[weak self] in
            guard let self=self,self.writing,self.reconnectingLoader,self.reconnectGeneration == generation,self.chosen === p,!self.loaderAttemptConnected else{return}
            self.note("Loader connection attempt expired; cancel and rescan.")
            self.scanForLoader()
        }
    }
    private func finishTopology(_ s:RCSPInstallSession) {
        timeout?.cancel();timeout=nil;session=nil;outgoing=[];inFlight=false;decoder=PadRCSPDecoder()
        topology=s.applicationTopology;topologyText=s.topologyDescription;nextRCSPSequence=s.nextCommandSequence
        probingTopology=false;writing=false
        status="Validation complete. Read-only topology: \(s.topologyDescription). No update command sent."
        note(status)
        if let peer=chosen,let c=central {
            let id=peer.identifier
            let address=resolvedAddress(peer,c)
            var ids=UserDefaults.standard.stringArray(forKey:rememberedKey) ?? []
            ids.removeAll { value in
                if value == id.uuidString {return true}
                guard let uuid=UUID(uuidString:value) else{return true}
                if let address=address,let previous=peripherals[uuid],resolvedAddress(previous,c) == address {return true}
                return false
            }
            ids.insert(id.uuidString,at:0)
            UserDefaults.standard.set(Array(ids.prefix(16)),forKey:rememberedKey)
            if let address=address {
                var addresses=UserDefaults.standard.stringArray(forKey:rememberedAddressesKey) ?? []
                addresses.removeAll{$0 == address};addresses.insert(address,at:0)
                UserDefaults.standard.set(Array(addresses.prefix(32)),forKey:rememberedAddressesKey)
            }
        }
    }
    private func endWrite(_ message:String){
        let callback=completion;completion=nil;pairing=nil;pairingGeneration += 1;pairingChallengeSent=false;writing=false;probingTopology=false;reconnectingLoader=false;reconnectGeneration += 1;originalOTAPeer=nil;originalOTAAddress=nil;boundLoaderPeer=nil;loaderScanning=false;loaderCandidates=[:];session=nil;outgoing=[];inFlight=false;stop();status=message;note(message);callback?(message)
    }
    private func short(_ uuid: CBUUID) -> String {
        let s = uuid.uuidString.uppercased()
        if s.count == 36 && s.hasPrefix("0000") && s.hasSuffix("-0000-1000-8000-00805F9B34FB") { return String(s.dropFirst(4).prefix(4)) }
        return s
    }
    private func note(_ text: String) {
        let stamp=String(format:"%.3f",ProcessInfo.processInfo.systemUptime)
        log += "[\(stamp)] " + text + "\n"
        if log.count > 64000 { log = String(log.suffix(56000)) }
    }
    private func deadline(_ seconds: Double, _ action: @escaping () -> Void) {
        timeout?.cancel()
        let w = DispatchWorkItem(block: action); timeout = w
        DispatchQueue.main.asyncAfter(deadline:.now()+seconds,execute:w)
    }
    func scan(research:Bool=false) {
        guard !active,!writing,!scanning,!pendingScan else{return}
        guard !research || !restartAutoScanPending else{return}
        labMode=research;labReady=false;labPending=[:]
        if research {labSnapshots=[:];labStart=ProcessInfo.processInfo.systemUptime;offerForgetRecovery=false;forgetNeedsSettings=false}
        peers=[];peripherals=[:];selection=nil;pendingScan=true
        if central == nil { central = CBCentralManager(delegate:self,queue:.main) }
        if central?.state == .poweredOn { beginScan() }
        else { status = "Waiting for Bluetooth permission / powered-on adapter…" }
    }
    private func beginScan() {
        guard pendingScan, let c = central, c.state == .poweredOn else { return }
        pendingScan = false; scanning = true
        let remembered=(UserDefaults.standard.stringArray(forKey:rememberedKey) ?? []).compactMap{UUID(uuidString:$0)}
        let known=c.retrievePeripherals(withIdentifiers:remembered)
        let connected=c.retrieveConnectedPeripherals(withServices:discoveryServices)
        if !labMode {for p in known {recordPeer(p,name:p.name ?? "Known device",rssi:127,advertised:"Remembered only")}}
        for p in connected {
            if labMode && labSnapshots.count<128 {
                var snap=BLELabSnapshot(uuid:p.identifier.uuidString,name:String((p.name ?? "Connected device").prefix(256)),capturedAt:Date())
                snap.systemConnected=true;labSnapshots[p.identifier]=snap
            }
            recordPeer(p,name:p.name ?? "Connected device",rssi:127,advertised:"System-connected")
        }
        note("Remembered UUIDs: \(known.count); system-connected peers: \(connected.count).")
        status = "Discovering advertising and already connected Bluetooth devices…"
        note("Retrieved \(peers.count) known / system-connected BLE peers before advertisement scan.")
        c.scanForPeripherals(withServices:nil, options:[CBCentralManagerScanOptionAllowDuplicatesKey:labMode])
        deadline(12) { [weak self] in
            guard let self = self, self.scanning else { return }; self.central?.stopScan(); self.scanning = false
            if self.labMode {self.status="Lab scan complete. Select an endpoint by UUID and inspect GATT. No device commands sent.";return}
            if let id=self.selection,!self.visiblePeers.contains(where:{$0.id == id}) {self.selection=nil}
            self.status = "Scan complete. Select your physical device and click Connect & Validate or Read Identity Only."
            if self.restartAutoScanPending {
                self.restartAutoScanPending=false
                let candidates=self.visiblePeers.filter { peer in
                    guard peer.rssi != 127 || peer.advertised == "System-connected",
                          let p=self.peripherals[peer.id],let c=self.central else{return false}
                    let observed=self.resolvedAddress(p,c)
                    let uuidMatch=peer.id == self.postRestartApplicationPeer || peer.id == self.postRestartPeer
                    if let expected=self.postRestartAddress,let observed=observed {return observed == expected}
                    return uuidMatch
                }
                if candidates.count == 1 {
                    self.selection=candidates[0].id
                    self.note("Post-reboot scan found unique UUID/address-bound peer; reading identity only.")
                    self.connect(readOnlyIdentity:true)
                } else {
                    self.restartVerification="Awaiting identity readback. Select the physical updated controller; a new UUID/address cannot be matched by name alone."
                    self.note(self.restartVerification)
                }
            }
        }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn { beginScan(); return }
        if central.state == .unknown || central.state == .resetting { return }
        failed(central.state == .unauthorized ? "Bluetooth access denied. Check System Settings → Privacy & Security → Bluetooth." : "Bluetooth unavailable (state \(central.state.rawValue)).")
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String:Any], rssi RSSI: NSNumber) {
        if loaderScanning {matchLoader(peripheral,advertisementData);return}
        guard scanning else { return }
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "Unnamed device"
        let ids = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(short).joined(separator:", ")
        if labMode {captureLabAdvertisement(peripheral,name:name,data:advertisementData,rssi:RSSI.intValue);recordPeer(peripheral,name:name,rssi:RSSI.intValue,advertised:ids);return}
        if let address=forgetAddress,let original=forgetOriginalID {
            forgetAdvertisements += 1
            let observed=resolvedAddress(peripheral,central)
            if observed == nil {forgetUnresolved += 1}
            if peripheral.identifier == original {forgetUUIDMatches += 1}
            if observed == address {forgetAddressMatches += 1}
            // Restore 0.3.25 exact-address rediscovery and strict release gate.
            guard observed == address else{return}
            let paired=pairedAddress(address)
            let connected=systemConnected(address,original,central) || systemConnected(address,peripheral.identifier,central)
            let gate="Matching advertisement: disconnected=\(peripheral.state == .disconnected), paired entry=\(paired), system-connected=\(connected)"
            if gate != forgetLastGate {note(gate);forgetLastGate=gate}
            guard ProcessInfo.processInfo.systemUptime >= forgetStarted,
                  peripheral.state == .disconnected,!paired,!connected else{return}
            let required=forgetRequiredForSelection
            note(required ? "Fresh advertisement from exact selected Bluetooth address; no matching paired/connected entry observed." : "New controller: fresh exact-address advertisement and release verified; no forget required.")
            recordPeer(peripheral,name:name,rssi:RSSI.intValue,advertised:ids)
            forgetAddress=nil;forgetOriginalID=nil;selection=peripheral.identifier
            connectFresh(peripheral,central,requiredForget:required,pairedRecordRetained:false);return
        }
        recordPeer(peripheral,name:name,rssi:RSSI.intValue,advertised:ids)
    }
    private func recordPeer(_ peripheral:CBPeripheral,name:String,rssi:Int,advertised:String) {
        let id=peripheral.identifier
        if let i=peers.firstIndex(where:{$0.id == id}) {
            let old=peers[i]
            peers[i]=Peer(id:id,name:name == "Unnamed device" ? old.name : name,rssi:rssi,advertised:advertised.isEmpty ? old.advertised : advertised)
        } else {
            guard peers.count < 128 else {return}
            peers.append(Peer(id:id,name:name,rssi:rssi,advertised:advertised))
        }
        peripherals[id]=peripheral
        // Do not leave a stale remembered UUID selected when the same
        // exact address has a live advertisement. Never switch by name.
        if !labMode,!active,rssi != 127,let old=selection,old != id,let c=central,
           let previous=peripherals[old],let address=resolvedAddress(peripheral,c),
           resolvedAddress(previous,c) == address,
           peers.first(where:{$0.id == old})?.rssi == 127 {selection=id}
    }
    func connect(recoverBond:Bool = false,readOnlyIdentity:Bool = false) {
        guard !labMode else {status="Disconnect and run a normal Bluetooth OTA scan before OTA validation.";return}
        guard let id = selection, let p = peripherals[id], let c = central, c.state == .poweredOn, !active else { return }
        guard visiblePeers.contains(where:{$0.id == id && ($0.rssi != 127 || $0.advertised == "System-connected")}) else {
            status="Select a currently advertising or system-connected controller, not a remembered-only entry.";return
        }
        forgetNeedsSettings=false;identityOnly=readOnlyIdentity
        let peer=peers.first(where:{$0.id == id})
        guard supportedName(peer?.name ?? p.name ?? "") || peer?.advertised.contains("AE00") == true || peer?.advertised.contains("AE40") == true || peer?.advertised.contains("03B80E5A") == true else {
            status="Select a supported OTA or Bluetooth MIDI controller; unrelated Bluetooth devices will not be forgotten.";return
        }
        if !recoverBond {
            // Connect to the explicitly selected live peer, including a healthy
            // system/MIDI bond; no private address lookup or unpair required.
            guard p.state == .disconnected || p.state == .connected else {status="Selected peer is transitioning; retry after it settles.";return}
            recoveryAttempted=false;offerForgetRecovery=false
            note("Direct selected-peer connection: UUID=\(id.uuidString), system connection or advertisement verified; no forget.")
            connectFresh(p,c,requiredForget:false,pairedRecordRetained:false)
            return
        }
        guard let address=resolvedAddress(p,c) else {
            forgetStatus="Unavailable";status="Cannot resolve selected BLE address for targeted recovery. No device forgotten.";note(status);return
        }
        let known=isKnown(p,address,c)
        guard known || offerForgetRecovery else{status="No known connection record to recover; use Connect & Validate.";return}
        recoveryAttempted=true;offerForgetRecovery=false
        var forgetDevice:IOBluetoothDevice?
        let remove=NSSelectorFromString("remove")
        if known {
            let formatted=stride(from:0,to:12,by:2).map { i in
                String(address.dropFirst(i).prefix(2))
            }.joined(separator:":")
            guard let device=IOBluetoothDevice(addressString:formatted),
                  normalizedAddress(device.addressString) == address,device.responds(to:remove) else {
                forgetStatus="Unavailable";status="Cannot attempt mandatory forget on the exact known device on this macOS. OTA blocked.";note(status);return
            }
            forgetDevice=device
        }
        timeout?.cancel();c.stopScan();scanning=false;resetServices();active=true
        forgetRequiredForSelection=known
        forgetAddress=address;forgetOriginalID=id
        forgetStatus=known ? "Forgetting known controller…" : "Not required — new controller"
        status=known ? "Forgetting selected Bluetooth controller before validation…" : "Preparing fresh connection to new controller…"
        if let device=forgetDevice {
            note("Mandatory OTA forget requested for known selected UUID \(id.uuidString); using original 0.3.25 address-based remove; no other device targeted.")
            note("Before forget: paired entry=\(pairedAddress(address)), system-connected=\(systemConnected(address,id,c)), peripheral state=\(p.state.rawValue).")
            c.cancelPeripheralConnection(p)
            _ = device.perform(remove)
            let remembered=(UserDefaults.standard.stringArray(forKey:rememberedKey) ?? []).filter { value in
                guard let uuid=UUID(uuidString:value),uuid != id else{return false}
                if let old=peripherals[uuid],resolvedAddress(old,c) == address {return false}
                return true
            }
            // Preserve knowledge of the physical address even if macOS issues a new UUID.
            var addresses=UserDefaults.standard.stringArray(forKey:rememberedAddressesKey) ?? []
            addresses.removeAll{$0 == address};addresses.insert(address,at:0)
            UserDefaults.standard.set(Array(addresses.prefix(32)),forKey:rememberedAddressesKey)
            UserDefaults.standard.set(remembered,forKey:rememberedKey)
        } else {note("New controller: no remembered UUID/address, paired entry or system connection; skipping forget.")}
        forgetAdvertisements=0;forgetUUIDMatches=0;forgetAddressMatches=0;forgetUnresolved=0;forgetLastGate="No matching advertisement"
        // Original 0.3.25 sequence: remove once, scan immediately, accept
        // exact-address advertisements only after two seconds. No polling,
        // paired-list-object retries, or retained-record connection bypass.
        forgetStarted=ProcessInfo.processInfo.systemUptime+(known ? 2 : 0)
        status=known ? "Waiting for selected controller to advertise after forgetting…" : "Waiting for fresh advertisement from new controller…"
        note("After connection preflight: paired entry=\(pairedAddress(address)), system-connected=\(systemConnected(address,id,c)).")
        scanning=true;c.scanForPeripherals(withServices:nil,options:[CBCentralManagerScanOptionAllowDuplicatesKey:true])
        deadline(25){[weak self] in
            guard let self=self,self.forgetAddress != nil else{return}
            self.note("Preflight timeout: advertisements=\(self.forgetAdvertisements), UUID matches=\(self.forgetUUIDMatches), address matches=\(self.forgetAddressMatches); last gate: \(self.forgetLastGate)")
            let paired=self.pairedAddress(address)
            self.note("At timeout: original paired entry=\(paired), original system-connected=\(self.systemConnected(address,id,c)).")
            self.failed("Original forget/rediscovery preflight incomplete: \(self.forgetLastGate). No firmware commands sent.")
            self.forgetNeedsSettings=paired
            self.forgetStatus=paired ? "Paired record persists — removal not verified" : "Fresh release not verified"
        }
    }
    private func connectFresh(_ p:CBPeripheral,_ c:CBCentralManager,requiredForget:Bool,pairedRecordRetained:Bool) {
        let id=p.identifier
        timeout?.cancel();c.stopScan();scanning=false;chosen=p;active=true
        resetServices();freshOTAPeer=id;retainedPairingWarning=pairedRecordRetained
        forgetStatus=pairedRecordRetained ? "Attempted — macOS paired record retained" : (requiredForget ? "Recovery attempted — release verified" : "Not needed — direct validation")
        identity="";crossModel=false;singleBank=false;p.delegate=self
        note("Selected BLE name: \(peers.first(where: {$0.id == id})?.name ?? p.name ?? "Unnamed")")
        note("Advertised services: \(peers.first(where: {$0.id == id})?.advertised ?? "")")
        status = labMode ? "Connecting for read-only GATT discovery…" : (identityOnly ? "Connecting to read firmware identity only…" : "Connecting & validating selected device…")
        deadline(15) { [weak self] in self?.failed("Connection/service discovery timed out.") }
        if p.state == .connected {centralManager(c,didConnect:p)} else {c.connect(p,options:nil)}
    }
    private func resetServices() {
        managementSession=nil;managementSnapshot=nil;managementBusy=false;managementBytes=Data()
        freshOTAPeer=nil;retainedPairingWarning=false;forgetStatus="Only for connection recovery"
        pairing=nil;pairingGeneration += 1;pairingChallengeSent=false;pairingStatus="Not paired";topology=nil;topologyText="Not validated";authorized=false
        probeSubscription = .idle;waitingForControlRelease=false;probePairAttempts=0;pairingRxCount=0;pairingTxCount=0;verifiedPeer=nil;nextRCSPSequence=0
        controlWrite = nil; controlNotify = nil; pendingServices = []; waitingForIdentity = false; identityBytes = []; canReadIdentity = false; rcspAvailable = false; rcspWrite = false; rcspNotify = false; otaWrite=nil; otaNotify=nil
    }
    func stop() {
        if labMode {labEvent("stop","Local research connection released");labReady=false;labPending=[:]}
        forgetAddress=nil;forgetOriginalID=nil;forgetCandidates=[:];forgetGeneration += 1
        pendingScan = false; timeout?.cancel(); timeout = nil; central?.stopScan(); scanning = false
        if let p = chosen { p.delegate = nil; central?.cancelPeripheralConnection(p) }
        chosen = nil; active = false; resetServices(); identity=""
    }
    private func failed(_ message: String) { if writing {endWrite(message);return};note(message); stop(); status = message }
    func disconnect() { guard !writing else{return};stop(); status = "Disconnected." }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard chosen === peripheral else { return }
        if reconnectingLoader {
            loaderAttemptConnected=true
            note("Bound loader connected; discovering GATT services.")
        }
        status = "Discovering GATT services…"; peripheral.discoverServices(nil)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard chosen === peripheral else { return }
        if reconnectingLoader {note(error?.localizedDescription ?? "Loader connection failed");scanForLoader();return}
        let e=error as NSError?
        if let e=e {note("CoreBluetooth connection failure: \(e.domain) code=\(e.code)")}
        if labMode {labEvent("connect-error",e.map{"\($0.domain) code=\($0.code)"} ?? "No error details");failed(error?.localizedDescription ?? "BLE lab connection failed");return}
        let bondLost=e?.domain == CBErrorDomain && e?.code == 14
        let mayRecover=bondLost && !recoveryAttempted
        failed(error?.localizedDescription ?? "BLE connection failed")
        if bondLost {
            offerForgetRecovery=mayRecover
            status=mayRecover ? "Peer removed pairing information. Use Forget & Retry on this selected controller." : "Selected-device bond recovery did not restore the connection. No firmware commands sent."
        }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard chosen === peripheral else { return }
        if reconnectingLoader,writing,session?.stage == .awaitingReconnect {
            note("Loader handoff disconnect observed.")
            reconnectLoaderAfterDisconnect();return
        }
        if writing,session?.stage == .rebootRequested || writing && session?.stage == .rebootAcknowledged {
            let ack=session?.stage == .rebootAcknowledged
            endWrite("Device reported successful verification" + (ack ? " and acknowledged reboot" : "") + ", then disconnected for restart. Firmware identity readback pending.")
            restartAutoScanPending=true
            restartVerification="Restart observed; searching for bound device."
            DispatchQueue.main.asyncAfter(deadline:.now()+2){[weak self] in
                guard let self=self,self.restartAutoScanPending,!self.active,!self.scanning,!self.writing else{return}
                self.scan()
            }
            return
        }
        if let e=error as NSError? {note("CoreBluetooth disconnect: \(e.domain) code=\(e.code)");labEvent("disconnect","\(e.domain) code=\(e.code)")}
        else {labEvent("disconnect","No error details")}
        if probingTopology,!identity.isEmpty {
            let observed=identity
            let detail=pairingChallengeSent ? "during authentication" : "before fresh challenge"
            endWrite("Firmware identity \(observed) was read successfully; OTA validation disconnected \(detail). Installation remains disabled. Use Read Identity Only to verify without AE02.")
            return
        }
        failed(error?.localizedDescription ?? "BLE disconnected")
    }
    func peripheral(_ peripheral:CBPeripheral,didModifyServices invalidatedServices:[CBService]) {
        guard chosen === peripheral else{return}
        if reconnectingLoader,session?.stage == .awaitingReconnect,!loaderAttemptConnected {
            note("Expected service invalidation during loader handoff; will rediscover on bound connection.");return
        }
        if labMode {
            if var snap=labSnapshots[peripheral.identifier] {snap.discoveryComplete=false;labSnapshots[peripheral.identifier]=snap}
            labEvent("invalidated","GATT services changed");failed("Lab GATT services changed. Inspect again.");return
        }
        if invalidatedServices.contains(where:{[ "AE00","AE40" ].contains(short($0.uuid))}) {
            failed("Selected peer changed SINCO/RCSP services; validation invalidated.")
        }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard chosen === peripheral else { return }
        if let error = error { failed(error.localizedDescription); return }
        let services = peripheral.services ?? []
        guard !services.isEmpty else { failed("No GATT services discovered."); return }
        if labMode {
            guard services.count<=128,var snap=labSnapshots[peripheral.identifier] else{failed("Lab service count exceeds bounds.");return}
            snap.services=services.map{BLELabSnapshot.Service(uuid:short($0.uuid),primary:$0.isPrimary)}
            labSnapshots[peripheral.identifier]=snap;labPending=[:]
            for (i,s) in services.enumerated(){labPending[ObjectIdentifier(s)]=i;peripheral.discoverCharacteristics(nil,for:s)}
            labEvent("services","\(services.count) GATT services discovered");return
        }
        pendingServices = Set(services.map(\.uuid))
        for s in services { note("Service \(s.uuid.uuidString)"); peripheral.discoverCharacteristics(nil,for:s) }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard chosen === peripheral else{return}
        if labMode {
            guard let index=labPending.removeValue(forKey:ObjectIdentifier(service)),var snap=labSnapshots[peripheral.identifier] else{return}
            if let error=error {labEvent("gatt-error",error.localizedDescription);failed(error.localizedDescription);return}
            let chars=service.characteristics ?? []
            guard chars.count<=128,snap.services.indices.contains(index) else{failed("Lab characteristic count exceeds bounds.");return}
            snap.services[index].characteristics=chars.map{.init(uuid:short($0.uuid),properties:$0.properties.rawValue,notifying:$0.isNotifying)}
            labSnapshots[peripheral.identifier]=snap
            if labPending.isEmpty {
                let controls=(peripheral.services ?? []).filter{short($0.uuid)=="AE40"}
                if controls.count==1 {
                    let ws=(controls[0].characteristics ?? []).filter{short($0.uuid)=="AE41" && ($0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse))}
                    let ns=(controls[0].characteristics ?? []).filter{short($0.uuid)=="AE42" && ($0.properties.contains(.notify) || $0.properties.contains(.indicate))}
                    if ws.count==1,ns.count==1 {controlWrite=ws[0];controlNotify=ns[0];canReadIdentity=true}
                }
                timeout?.cancel();timeout=nil;labReady=true;snap.discoveryComplete=true;labSnapshots[peripheral.identifier]=snap
                status="GATT discovery complete. No device commands sent. Optional SINCO identity query if supported."
                labEvent("gatt-complete","\(snap.services.count) services; \(snap.profile). No role inferred from UUIDs.")
            }
            return
        }
        guard pendingServices.contains(service.uuid) else{return}
        if let error = error { failed(error.localizedDescription); return }
        let sid = short(service.uuid)
        for c in service.characteristics ?? [] {
            let cid = short(c.uuid)
            let canWrite = c.properties.contains(.write) || c.properties.contains(.writeWithoutResponse)
            let canNotify = c.properties.contains(.notify) || c.properties.contains(.indicate)
            note("  \(c.uuid.uuidString) properties=0x\(String(c.properties.rawValue,radix:16))")
            if sid == "AE40" && cid == "AE41" && canWrite { controlWrite = c }
            if sid == "AE40" && cid == "AE42" && canNotify { controlNotify = c }
            if sid == "AE00" && cid == "AE01" && canWrite { rcspWrite = true;otaWrite=c }
            if sid == "AE00" && cid == "AE02" && canNotify { rcspNotify = true;otaNotify=c }
        }
        pendingServices.remove(service.uuid)
        if pendingServices.isEmpty {
            rcspAvailable = rcspWrite && rcspNotify
            if reconnectingLoader {
                guard rcspAvailable,let n=otaNotify,peripheral.identifier == boundLoaderPeer else {endWrite("Loader RCSP service unavailable on bound peer");return}
                note("Rediscovered loader AE00/AE01/AE02; subscribing before fresh target-info query")
                if n.isNotifying {do {try beginPairing()} catch {endWrite(error.localizedDescription)}} else {peripheral.setNotifyValue(true,for:n)}
                return
            }
            timeout?.cancel()
            // Unknown vendor names are allowed on a selected peer with both known GATT profiles.
            let n = (peers.first(where: {$0.id == peripheral.identifier})?.name ?? peripheral.name ?? "").lowercased()
            let known = ["sinco","smc-pad","starrypad","footctrl","chocolate","m-vave","mvave","smk","tank","cube baby","galaxia","elemental","pocket amp","fm-1","ir box","blackbox"].contains(where:{n.contains($0)})
            canReadIdentity = (known || rcspAvailable) && controlWrite != nil && controlNotify != nil
            note("RCSP candidate AE00/AE01/AE02: \(rcspAvailable ? "present" : "not found")")
            note("SINCO control AE40/AE41/AE42 identity probe available: \(canReadIdentity)")
            guard canReadIdentity,rcspAvailable else {failed("Selected device does not expose both supported SINCO and RCSP services.");return}
            readIdentity()
        }
    }
    func readIdentity() {
        guard canReadIdentity,!managementBusy,!waitingForIdentity,!waitingForControlRelease,(!labMode || labReady),let p = chosen, p.state == .connected, let n = controlNotify else { return }
        identity = ""; identityBytes = []; waitingForIdentity = true; canReadIdentity = false
        status = "Reading SINCO identity (no firmware writes)…"
        deadline(6) { [weak self] in self?.failed("SINCO identity probe timed out; this BLE protocol may differ.") }
        if n.isNotifying { sendIdentity(p) } else { p.setNotifyValue(true,for:n) }
    }
    private func sendIdentity(_ p: CBPeripheral) {
        guard chosen === p, waitingForIdentity, let c = controlWrite else { return }
        let t: CBCharacteristicWriteType = c.properties.contains(.write) ? .withResponse : .withoutResponse
        guard p.maximumWriteValueLength(for:t) >= WirelessIdentityProbe.request.count,
              t == .withResponse || p.canSendWriteWithoutResponse else { failed("BLE identity request cannot be queued safely."); return }
        p.writeValue(WirelessIdentityProbe.request,for:c,type:t)
        note("Sent read-only SINCO identity query (command 0x11).")
        labEvent("identity-tx",Self.labHex(Data(WirelessIdentityProbe.request)))
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard chosen === peripheral else{return}
        if labMode && managementBusy && characteristic === controlNotify {
            if let error=error {failed(error.localizedDescription);return}
            guard characteristic.isNotifying else{failed("Management notification subscription lost");return}
            sendManagement(peripheral);return
        }
        if characteristic === controlNotify, waitingForControlRelease {
            if let e=error {failed("SINCO notification release failed: \(e.localizedDescription)");return}
            guard !characteristic.isNotifying else {failed("SINCO notification release not confirmed");return}
            waitingForControlRelease=false;timeout?.cancel()
            note("AE42 SINCO notification release confirmed")
            if identityOnly {status="Identity verified; OTA validation not requested. No firmware commands sent.";note(status);return}
            guard canProbeTopology else {failed("Normal SINCO identity or RCSP topology probe unavailable.");return}
            probeTopology();return
        }
        if !writing,characteristic === otaNotify,verifiedPeer != nil {
            if error != nil || !characteristic.isNotifying {failed("Validated RCSP subscription lost; reconnect and validate.")}
            return
        }
        if writing, characteristic === otaNotify {
            if let error=error {endWrite(error.localizedDescription);return}
            if probingTopology {
                switch probeSubscription {
                case .disabling:
                    guard !characteristic.isNotifying else {endWrite("AE02 notification disable not confirmed");return}
                    note("AE02 disabled; requesting fresh subscription")
                    probeSubscription = .enabling;peripheral.setNotifyValue(true,for:characteristic);return
                case .enabling:
                    guard characteristic.isNotifying else {endWrite("AE02 notification enable not confirmed");return}
                    probeSubscription = .idle
                    // V100 disconnected twice before the old 750 ms settle expired.
                    // Try immediate reset on that exact application version only.
                    if identity == "SMC-PAD Pocket_100" {
                        note("AE02 subscription confirmed; V100 immediate HashPair reset (experimental timing).")
                        do {try beginPairing()} catch {endWrite(error.localizedDescription)}
                    } else {
                        note("AE02 notification subscription confirmed; settling before pairing")
                        let generation=pairingGeneration
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.75){[weak self] in
                            guard let self=self,self.writing,self.probingTopology,self.pairingGeneration == generation,self.chosen === peripheral else{return}
                            do {try self.beginPairing()} catch {self.endWrite(error.localizedDescription)}
                        }
                    }
                    return
                case .idle:
                    if !characteristic.isNotifying {endWrite("AE02 notifications lost during read-only probe")}
                    return
                }
            }
            guard characteristic.isNotifying else{endWrite("RCSP notification subscription failed");return}
            do{try beginPairing()}catch{endWrite(error.localizedDescription)};return
        }
        guard characteristic === controlNotify, waitingForIdentity else { return }
        if let error = error { failed(error.localizedDescription); return }
        guard characteristic.isNotifying else { failed("Identity notification subscription failed"); return }
        sendIdentity(peripheral)
    }
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard chosen === peripheral else{return}
        if writing,characteristic === otaWrite {inFlight=false;if let e=error {endWrite(e.localizedDescription);return};pump();return}
        guard characteristic === controlWrite, waitingForIdentity else { return }
        if let error = error { failed(error.localizedDescription) }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard chosen === peripheral else{return}
        if labMode && managementBusy && characteristic === controlNotify {
            if let error=error {failed(error.localizedDescription);return}
            guard let d=characteristic.value else{failed("Missing management notification");return}
            receiveManagement(peripheral,d);return
        }
        if writing, characteristic === otaNotify {
            if let e=error {endWrite(e.localizedDescription);return}
            if let data=characteristic.value {
                if probingTopology,pairing == nil,pairingStatus != "Verified" {
                    note("AE02 notification before fresh pairing: \(data.count) bytes; not accepted as authentication")
                } else if pairing != nil {receivePairing(data)}
                else if pairingStatus == "Verified" {receiveOTA(data)}
                else {endWrite("Unexpected unpaired OTA notification")}
            }
            return
        }
        guard characteristic === controlNotify, waitingForIdentity else { return }
        if let error = error { failed(error.localizedDescription); return }
        guard let d = characteristic.value, d.count <= 256-identityBytes.count else { failed("Identity response exceeds limit"); return }
        identityBytes += d
        labEvent("identity-rx",Self.labHex(d))
        do {
            if let id = try WirelessIdentityProbe.parse(identityBytes) {
                timeout?.cancel(); waitingForIdentity = false; identity = id; canReadIdentity = true
                note("Verified SINCO identity: \(id)")
                if labMode,var snap=labSnapshots[peripheral.identifier] {snap.identity=id;labSnapshots[peripheral.identifier]=snap;labEvent("identity",id)}
                lastIdentityText="\(id) · UUID \(peripheral.identifier.uuidString)"
                status="Identity read successfully; choose an admitted FWSC."
                if !labMode,let expected=postRestartIdentity {
                    let observed=central.flatMap{resolvedAddress(peripheral,$0)}
                    let uuidMatch=peripheral.identifier == postRestartPeer || peripheral.identifier == postRestartApplicationPeer
                    let bound:Bool
                    if let old=postRestartAddress,let now=observed {bound=old == now} else {bound=uuidMatch}
                    if id == expected {
                        restartVerification=bound ? "Expected firmware \(id) read back on UUID/address-bound device. Flash bytes not independently compared." : "Expected firmware \(id) read back on selected device with changed/unresolved identity binding. Confirm physical unit; flash bytes not independently compared."
                    } else {
                        restartVerification="Expected \(expected); selected peer returned \(id). Update identity not confirmed."
                    }
                    note(restartVerification)
                }
                if characteristic.isNotifying {
                    waitingForControlRelease=true
                    status="Finishing SINCO identity notification subscription…"
                    note("Requesting AE42 notification release before RCSP")
                    deadline(6){[weak self] in self?.failed("SINCO notification release timed out; no RCSP commands sent.")}
                    peripheral.setNotifyValue(false,for:characteristic)
                } else {
                    if identityOnly {status="Identity verified; OTA validation not requested. No firmware commands sent.";note(status);return}
                    guard canProbeTopology else {failed("Normal SINCO identity or RCSP topology probe unavailable.");return}
                    probeTopology()
                }
            }
        } catch { failed(error.localizedDescription) }
    }
    func inspectPackage() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false; panel.allowedContentTypes = [UTType(filenameExtension:"fwsc") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let v = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard v.isRegularFile == true, v.isSymbolicLink != true, let size = v.fileSize, size > 0, size <= WirelessPackageInfo.maxBytes else { throw WirelessInspectError("Select a bounded regular FWSC file") }
            let d = try Data(contentsOf:url); let p = try WirelessPackageInfo.parse(Array(d))
            let digest = SHA256.hash(data:d).map { String(format:"%02x",$0) }.joined()
            packageText = "\(url.lastPathComponent)\n\(p.identity) · \(p.chip) · \(p.wrapperCount)-byte wrapper\nSHA-256 \(digest)\n\(p.hasLoader ? "OTA component present (stored CRC passes)" : "No validated OTA component — archive only")\n" + p.members.map { "\($0.name) · \($0.length) B · \($0.storedCRCMatches ? "stored CRC OK" : "decoded CRC not verified")" }.joined(separator:"\n")
            if !identity.isEmpty { packageText += "\nLive identity: \(identity) (compatibility not established)" }
        } catch { packageText = "Inspection refused: \(error.localizedDescription)" }
    }
    func copy() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(log,forType:.string) }
}

struct BluetoothOTAView: View {
    @ObservedObject var model: Model
    @ObservedObject var probe: BluetoothOTAProbe
    @State private var confirm=false
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            Card(title:"Bluetooth OTA",symbol:"antenna.radiowaves.left.and.right") {
                Text("Native RCSP dual-bank and experimental single-bank OTA. Preserve healthy Bluetooth bonds; direct original UUID loader reconnect with identity-bound scan fallback. Fresh Jieli hash-pair before RCSP on each connection. USB update is separate.").foregroundColor(.secondary)
                HStack {
                    Button("Scan Bluetooth") { probe.scan() }.disabled(probe.active || probe.scanning || probe.writing)
                    Button("Disconnect / Stop") { probe.disconnect() }.disabled(probe.writing || (!probe.active && !probe.scanning))
                    Button("Copy BLE Log") { probe.copy() }
                }
                Toggle("Show all Bluetooth devices (including remembered-only)",isOn:$probe.showAll).disabled(probe.active)
                if !probe.visiblePeers.isEmpty {
                    Picker("BLE device",selection:$probe.selection) {
                        Text("Select your physical controller…").tag(UUID?.none)
                        ForEach(probe.visiblePeers) { peer in Text("\(peer.name) \(peer.rssi == 127 ? "" : "(\(peer.rssi) dBm)") \(peer.advertised)").tag(Optional(peer.id)) }
                    }.disabled(probe.active)
                    Button(probe.connectButtonTitle) { probe.connect() }.disabled(probe.selection == nil || probe.active || probe.labMode)
                    Button("Read Identity Only"){probe.connect(readOnlyIdentity:true)}.disabled(probe.selection == nil || probe.active || probe.labMode)
                    if probe.active && probe.canProbeTopology && probe.topology == nil {
                        Button("Validate OTA"){probe.probeTopology()}
                    }
                    if probe.offerForgetRecovery {
                        Button("Forget & Retry selected device"){probe.connect(recoverBond:true)}.disabled(probe.active)
                    }
                    Text("Connect directly to new or known controllers, including healthy MIDI connections. Targeted forget is only a recovery option after a stale-bond connection error. SINCO identity, Jieli authentication and topology remain mandatory.").font(.system(size:11)).foregroundColor(.secondary)
                }
                Text(probe.status).textSelection(.enabled)
                if probe.labMode {Text("Bluetooth Lab owns the current scan/session. Disconnect and Scan Bluetooth to return to OTA.").foregroundColor(.secondary)}
                if !probe.lastIdentityText.isEmpty {ValueRow(key:"Last observed identity (historical)",value:probe.lastIdentityText)}
                if !probe.restartVerification.isEmpty {ValueRow(key:"Post-update readback",value:probe.restartVerification)}
                ValueRow(key:"Bluetooth bond recovery",value:probe.forgetStatus)
                if probe.retainedPairingWarning {Text("macOS retained an internal pairing record after the mandatory attempt. Validation uses the fresh connection; successful unpairing is not confirmed.").font(.system(size:11)).foregroundColor(.secondary)}
                if probe.forgetNeedsSettings && !probe.active {
                    Button("Open Bluetooth Settings…"){probe.openBluetoothSettings()}
                }
                if probe.active {
                    ValueRow(key:"RCSP OTA GATT candidate",value:probe.rcspAvailable ? "AE00 present" : "Not detected / discovering")
                    ValueRow(key:"Jieli hash-pair",value:probe.pairingStatus)
                    if !probe.identity.isEmpty { ValueRow(key:"Device identity",value:probe.identity) }
                    ValueRow(key:"Topology",value:probe.topologyText)
                }
            }
            Card(title:"FWSC preflight",symbol:"doc.badge.magnifyingglass") {
                Button("Choose Firmware for Bluetooth…") { probe.chooseWriteFile() }.disabled(probe.writing)
                Text(probe.packageText).font(.system(size:11,design:.monospaced)).textSelection(.enabled)
                Text("Normal updates require reviewed same-model firmware. Bluetooth laboratory mode allows any vendor/model direction for a valid AC636N FWSC with all decoded CRCs passing. A different board, pin map or flash layout may brick the device. Package chip is not proof of the connected chip. Device eligibility, pairing and topology remain mandatory.").foregroundColor(.secondary)
                Toggle("Experimental: allow cross-vendor / cross-model firmware",isOn:$probe.crossModel).disabled(probe.writing)
                Toggle("Experimental single-bank OTA (UUID / address-bound)",isOn:$probe.singleBank).disabled(probe.writing)
                Text(probe.admissionText).font(.system(size:11)).textSelection(.enabled)
                Toggle(probe.crossModel ? "I verified physical hardware compatibility and independent recovery, have this unit’s backup, and accept cross-model installation risk." : "I have the same unit’s backup and accept experimental installation risk.",isOn:$probe.authorized).disabled(probe.writing)
                Text(probe.installBlocker ?? (probe.authorized ? "Ready for explicit installation confirmation. Device-side eligibility is checked after confirmation." : "Confirm same-unit recovery and installation risk.")).font(.system(size:11)).textSelection(.enabled)
                Button("Install over Bluetooth…") {confirm=true}.buttonStyle(.borderedProminent).disabled(!probe.canInstall || !probe.authorized || probe.writing)
                if probe.firmwareWriting {
                    if probe.phaseProgressKnown {ProgressView(value:probe.writeProgress)}
                    else {ProgressView()}
                    Text(probe.transferMetrics).font(.system(size:11,design:.monospaced)).textSelection(.enabled)
                    Text("Phase estimate uses E8 size and unique requested bytes; payload queued is not flash readback.").font(.system(size:11)).foregroundColor(.secondary)
                } else if !probe.transferMetrics.isEmpty {
                    Text(probe.transferMetrics).font(.system(size:11,design:.monospaced)).textSelection(.enabled)
                }
                Button("Open SincoOTA (vendor Bluetooth updater)"){probe.stop();VendorFirmwareHandoff.open(.bluetooth)}.disabled(probe.writing)
            }
            Card(title:"Bluetooth diagnostics",symbol:"waveform.path") {
                Toggle("Verbose E5 packet logging (may slow transfer)",isOn:$probe.verboseTransferLog).disabled(probe.writing)
                Text(probe.log.isEmpty ? "No selected-device diagnostics yet." : probe.log).font(.system(size:11,design:.monospaced)).textSelection(.enabled)
            }
        }.disabled(model.busy && !probe.firmwareWriting).onAppear { if !model.busy {probe.open()} }.onChange(of:model.busy) {busy in if !busy {probe.open()} }
        .alert("Start experimental Bluetooth update?",isPresented:$confirm){
            Button("Cancel",role:.cancel){}
            Button("Install firmware",role:.destructive){
                guard !model.busy,probe.authorized,probe.canInstall else{return}
                probe.startWrite(confirmed:probe.authorized){message in model.busy=false;model.flashing=false;model.status=message;model.log += "\n"+message+"\n";probe.authorized=false}
                if probe.writing {model.busy=true;model.flashing=true}
            }
        }message:{Text("\(probe.identity) → \(probe.selectedFile?.info.identity ?? "Unknown package")\n\n\(probe.retainedPairingWarning ? "macOS retained an internal pairing record after the forget attempt. Bluetooth reconnection may fail.\n\n" : "")Do not disconnect or power off. Cross-model updates may make recovery impossible. Proceed only with verified hardware compatibility and independent recovery.")}
    }
}
