// SPDX-License-Identifier: GPL-3.0-only
// RCSP dual-bank and experimental single-bank BLE update session. No authentication bypass, no raw flash writes.
// Evidence: Jieli-Tech WeChat-Mini-Program-OTA 6db11194ba53e9f0caf08321bbbd683a7d904d60.
import Foundation

struct RCSPInstallSession {
    enum Stage: Equatable { case idle, features, topologyRead, fileInfo, eligibility, entering, transfer, route, awaitingReconnect, reconnectFeatures, verified, rebootRequested, rebootAcknowledged, loaderRequired, failed }
    private(set) var stage: Stage = .idle
    private(set) var progress: Double = 0
    // Telemetry only; no change to transfer admission, packet handling or bounds.
    var transferPhaseName: String {loaderPhase ? "Loader" : "Firmware"}
    var transferRequestedBytes: Int {transfer?.requestedBytes ?? 0}
    var transferUniqueBytes: Int {transfer?.uniqueBytes ?? 0}
    var transferReportedTotal: Int? {transfer?.reportedTotal}
    var transferReportedCurrent: Int? {transfer?.reportedCurrent}
    var estimatedPhaseProgress: Double? {
        guard let t=transfer,let total=t.reportedTotal,total>0 else{return nil}
        // E8 is device-reported phase size, not whole UFW size. Pull requests
        // include metadata, overlap and retries, so this is an estimate only.
        return min(0.99,Double(max(t.uniqueBytes,t.reportedCurrent ?? 0))/Double(total))
    }
    enum Profile { case bleDualBank, usbHIDLoader, bleProbe, bleSingleBank }
    private var needsLoader = false
    private var loaderPhase = false
    private var resumed = false
    private(set) var routeResult: UInt8?
    private(set) var reconnectAddress: [UInt8]?
    private(set) var reconnectEDRAddress: [UInt8]?
    // Attribute 17 (0x11): BLE-only flag then six address bytes, public SDK.
    static func address(_ attrs: [UInt8:[UInt8]]) -> [UInt8]? {
        guard let a=attrs[17], a.count >= 7 else {return nil}
        let mac=Array(a[1..<7]);guard !mac.allSatisfy({$0 == 0}), !mac.allSatisfy({$0 == 255}) else {return nil}
        return mac
    }
    // Jieli RCSP target-info attribute 2: six EDR address bytes, then optional flags.
    static func edrAddress(_ attrs:[UInt8:[UInt8]]) -> [UInt8]? {
        guard let a=attrs[2],a.count >= 6 else{return nil}
        let mac=Array(a.prefix(6))
        guard !mac.allSatisfy({$0 == 0}),!mac.allSatisfy({$0 == 255}) else{return nil}
        return mac
    }
    // Public Jieli OTA 2.2.0 legacy matching: D6 05 company identifier
    // starts seven bytes before the original EDR address. CoreBluetooth
    // manufacturer data excludes the AD length/type but includes company ID.
    static func legacyLoaderEDR(_ manufacturer:[UInt8]) -> [UInt8]? {
        guard manufacturer.count >= 13,manufacturer.count <= 256,
              manufacturer.prefix(2).elementsEqual([UInt8(0xd6),0x05]) else{return nil}
        let mac=Array(manufacturer[7..<13])
        guard !mac.allSatisfy({$0 == 0}),!mac.allSatisfy({$0 == 255}) else{return nil}
        return mac
    }
    // SincoOTA 2.0.0 SDK advert parser: ATOLJ marker, skip one byte,
    // extract six bytes, reverse. Reject truncated or ambiguous matches.
    static func loaderAddress(_ manufacturer: [UInt8]) -> [UInt8]? {
        let marker: [UInt8]=[0x41,0x54,0x4f,0x4c,0x4a]
        guard manufacturer.count >= 12, manufacturer.count <= 256 else {return nil}
        var hits=[Int]()
        for i in 0...manufacturer.count-marker.count where manufacturer[i..<i+marker.count].elementsEqual(marker) {hits.append(i)}
        guard hits.count == 1,let i=hits.first,i+12 <= manufacturer.count else {return nil}
        return Array(manufacturer[(i+6)..<(i+12)].reversed())
    }
    private var targetInfoPayload: [UInt8] {
        // SincoOTA hardware capture: full target info on authenticated BLE.
        // Preserve existing USB and explicit dual-bank install mask.
        profile == .bleSingleBank || profile == .bleProbe ? [255,255,255,255,1] : [0,0,0x23,0x60,2]
    }
    enum ApplicationTopology: Equatable { case dualBank, singleBank, unsupported }
    private(set) var applicationTopology: ApplicationTopology = .unsupported
    static func classifyApplicationTopology(_ attrs: [UInt8:[UInt8]]) -> ApplicationTopology {
        guard let banks=attrs[8], banks.count >= 2, attrs[9]?.first == 0 else { return .unsupported }
        if banks[0] == 1 && banks[1] == 0 { return .dualBank }
        if banks[0] == 0 && banks[1] <= 1 { return .singleBank }
        return .unsupported
    }
    private(set) var topologyDescription = ""
    static func describeTopology(_ attrs: [UInt8:[UInt8]]) -> String {
        let hex: ([UInt8]) -> String = { $0.map { String(format:"%02x",$0) }.joined(separator:" ") }
        let banks = attrs[8] ?? [], flags = attrs[9] ?? []
        let kind: String
        if banks.count >= 2 && banks[1] == 0 && banks[0] == 1 && flags.first == 0 { kind = "ordinary dual-bank" }
        else if banks.count >= 2 && banks[0] == 0 && banks[1] == 1 && flags.first == 0 { kind = "single-bank, download loader first" }
        else if banks.count >= 2 && banks[0] == 0 && banks[1] == 0 && flags.first == 0 { kind = "single-bank, route to existing loader" }
        else if banks.count >= 2 && banks[0] == 0 && banks[1] == 0 && flags.first == 1 { kind = "single-bank mandatory/recovery loader" }
        else { kind = "unknown/unsupported" }
        return "\(kind); attribute 08=[\(hex(banks))], 09=[\(hex(flags))]; attributes: " + attrs.keys.sorted().map { key in
            // Full query can include private address, authentication or licensing data.
            [UInt8(5),6,8,9,13].contains(key) ? String(format:"%02x",key) + "=[" + hex(attrs[key] ?? []) + "]" : String(format:"%02x",key) + "=[\(attrs[key]?.count ?? 0) bytes]"
        }.joined(separator:" ")
    }
    private let profile: Profile
    private var image: [UInt8]
    private var pending: PadRCSPPacket?
    private var transfer: PadRCSPTransfer?
    private var next: UInt8 = 0
    var nextCommandSequence: UInt8 { next }
    init(ufw: [UInt8], profile: Profile = .bleDualBank, initialSequence: UInt8 = 0) throws {
        guard (profile == .bleProbe || !ufw.isEmpty), ufw.count <= 16*1024*1024 else { throw PadRCSPError("Invalid image extent") }
        image = ufw; self.profile = profile; next = initialSequence
    }
    private mutating func command(_ op: UInt8,_ data: [UInt8] = []) -> PadRCSPPacket {
        let packet = PadRCSPPacket.cmd(op,next,data);next &+= 1;pending = packet;return packet
    }
    mutating func begin() throws -> PadRCSPPacket {
        guard stage == .idle else { throw PadRCSPError("Session already started") }
        stage = .features
        // Request target info after authenticated link; diagnostics redact non-topology fields.
        return command(0x03,targetInfoPayload)
    }
    // Caller must bind reconnect to original UUID (route 0) or exact original
    // address from ATOLJ manufacturer data (route 1), then rediscover AE00.
    mutating func resumeAfterReconnect(samePeer: Bool) throws -> PadRCSPPacket {
        guard profile == .bleSingleBank, stage == .awaitingReconnect, samePeer, !resumed else {
            stage = .failed; throw PadRCSPError("Unexpected or different-peer loader reconnect")
        }
        resumed = true; stage = .reconnectFeatures; progress = 0
        return command(0x03,targetInfoPayload)
    }
    private mutating func beginTransfer(loader: Bool) throws {
        loaderPhase = loader; transfer = try PadRCSPTransfer(ufw:image,nextSequence:next); stage = .transfer
    }
    private mutating func routeToLoader() -> [PadRCSPPacket] {
        stage = .route; return [command(0x0b,[0,1])] // Captured vendor request, even without attr 17; response selects actual route.
    }
    static func attributes(_ data: [UInt8]) throws -> [UInt8:[UInt8]] {
        var a = [UInt8:[UInt8]](), i = 0
        while i < data.count {
            let n = Int(data[i]);i += 1
            guard n >= 1, n <= data.count-i, a[data[i]] == nil else { throw PadRCSPError("Malformed RCSP target info") }
            a[data[i]] = Array(data[(i+1)..<(i+n)]);i += n
        }
        return a
    }
    mutating func receive(_ p: PadRCSPPacket) throws -> [PadRCSPPacket] {
        do { return try handle(p) } catch { stage = .failed; throw error }
    }
    private mutating func handle(_ p: PadRCSPPacket) throws -> [PadRCSPPacket] {
        if stage == .transfer {
            guard var t = transfer else { throw PadRCSPError("Missing transfer") }
            let out = try t.receive(p); transfer = t
            progress = min(0.99,Double(t.uniqueBytes)/Double(image.count))
            switch t.phase {
            case .loaderFinished:
                if profile == .bleSingleBank {
                    guard loaderPhase, !resumed else { throw PadRCSPError("Unexpected second loader handoff") }
                    next &+= 1; transfer = nil; loaderPhase = false
                    return out + routeToLoader()
                }
                stage = .loaderRequired
            case .firmwareVerified:
                guard !loaderPhase, profile != .bleSingleBank || resumed else { throw PadRCSPError("Loader phase cannot complete firmware installation") }
                stage = .verified
            default: break
            }
            return out
        }
        guard let q = pending, !p.command, p.status == 0, p.opcode == q.opcode, p.sequence == q.sequence else { throw PadRCSPError("RCSP command refused or response mismatch") }
        pending = nil
        switch stage {
        case .features:
            let attrs = try Self.attributes(p.payload)
            topologyDescription = Self.describeTopology(attrs)
            applicationTopology = Self.classifyApplicationTopology(attrs)
            if profile == .bleProbe { stage = .topologyRead; return [] }
            guard let banks = attrs[8], banks.count >= 2, let mandatory = attrs[9]?.first else {
                throw PadRCSPError("Missing RCSP bank/loader profile")
            }
            switch profile {
            case .bleDualBank:
                guard banks[0] == 1, banks[1] == 0, mandatory == 0 else { throw PadRCSPError("Not ordinary dual-bank; no eligibility sent") }
            case .usbHIDLoader:
                guard banks[0] == 0, banks[1] == 0, mandatory == 1 else { throw PadRCSPError("Not USB mandatory loader") }
            case .bleSingleBank:
                guard banks[0] == 0, banks[1] <= 1, mandatory == 0 else { throw PadRCSPError("Not a normal single-bank application; no eligibility sent") }
                needsLoader = banks[1] == 1; reconnectAddress = Self.address(attrs);reconnectEDRAddress=Self.edrAddress(attrs)
            case .bleProbe: throw PadRCSPError("Unexpected probe state")
            }
            stage = .fileInfo;return [command(0xe1)]
        case .fileInfo:
            guard p.payload.count == 6 else { throw PadRCSPError("Invalid E1 result") }
            let off = PadRCSPPacket.be(p.payload.prefix(4)), n = PadRCSPPacket.be(p.payload.suffix(2))
            guard n <= PadRCSPPacket.maxPayload, off <= image.count, n <= image.count-off, n > 0 || off == 0 else { throw PadRCSPError("E1 range outside package") }
            stage = .eligibility;return [command(0xe2,n == 0 ? [profile == .usbHIDLoader ? 2 : 0] : Array(image[off..<off+n]))]
        case .eligibility:
            guard p.payload == [0] else { throw PadRCSPError("Device refused package eligibility") }
            if profile == .bleSingleBank {
                if needsLoader { try beginTransfer(loader:true); return [] }
                return routeToLoader()
            }
            stage = .entering;return [command(0xe3)]
        case .route:
            // Public Jieli RCSP 2.2.0 CmdChangeCommunicationWay uses ResponseResult,
            // initialized to zero and overridden only when a result byte is present.
            // A successful status-only legacy response therefore requests UUID reconnect.
            // The common guard above still requires matching opcode/SN and status zero.
            guard p.payload.isEmpty || p.payload == [0] || p.payload == [1] else { throw PadRCSPError("Unexpected BLE loader route result") }
            let result = p.payload.first ?? 0
            guard result == 0 || reconnectAddress != nil else {throw PadRCSPError("Device requested MAC reconnect but original BLE address is unavailable")}
            routeResult = result; stage = .awaitingReconnect; return []
        case .reconnectFeatures:
            let attrs = try Self.attributes(p.payload)
            topologyDescription = Self.describeTopology(attrs)
            guard profile == .bleSingleBank,resumed,attrs[9]?.first == 1 else {
                throw PadRCSPError("Bound peer did not report mandatory update; no firmware data sent")
            }
            // Jieli OTA 2.2.0 onDeviceInit resumes on mandatoryUpgradeFlag.
            // Hardware 0.3.28: SDK 2 loader reports only 06=02, 09=01,
            // and six-byte EDR attribute 02 in reverse application byte order.
            // Admit this narrow compact response only after an already bound,
            // freshly authenticated single-bank handoff; never infer bank mode
            // from a missing attribute on initial application admission.
            let explicitBanks=attrs[8]
            let full=explicitBanks.map{$0.count >= 2 && $0[0] == 0 && $0[1] == 0} ?? false
            let observedEDR=Self.edrAddress(attrs)
            let compact:Bool
            if routeResult == 0,explicitBanks == nil,attrs[6] == [2],attrs[9] == [1],
               Set(attrs.keys) == Set([UInt8(2),6,9]),attrs[2]?.count == 6,
               let expected=reconnectEDRAddress,let observed=observedEDR {
                compact = observed == expected || observed == Array(expected.reversed())
            } else {compact=false}
            guard full || compact else {throw PadRCSPError("Bound peer did not report supported mandatory loader profile; no firmware data sent")}
            if let expected=reconnectAddress,let observed=Self.address(attrs),observed != expected {throw PadRCSPError("Reconnected loader returned a different BLE address")}
            if !compact,let expected=reconnectEDRAddress,let observed=observedEDR,observed != expected {throw PadRCSPError("Reconnected loader returned a different EDR address")}
            if compact {topologyDescription="Mandatory compact SDK 2 loader; original EDR verified (including observed byte-order variant)"}
            stage = .entering; return [command(0xe3)]
        case .entering:
            let capturedSuccess=profile == .bleSingleBank && resumed && p.payload == [0,0,0,0]
            guard p.payload == [0] || capturedSuccess else { throw PadRCSPError("Device refused update mode") }
            try beginTransfer(loader:false);return []
        case .rebootRequested:
            // Captured status-zero, matching E7/SN and four-byte zero result.
            // Legacy single-byte zero and status-only acknowledgements accepted.
            guard p.payload.isEmpty || p.payload == [0] || p.payload == [0,0,0,0] else {throw PadRCSPError("Device refused reboot acknowledgement")}
            stage = .rebootAcknowledged;return []
        default: throw PadRCSPError("Unexpected RCSP response")
        }
    }
    mutating func reboot() throws -> PadRCSPPacket {
        guard stage == .verified else { throw PadRCSPError("No device firmware verification") }
        // E6 consumed the sequence next; use the following value for reboot.
        next &+= 1;stage = .rebootRequested;return command(0xe7,[0])
    }
}
