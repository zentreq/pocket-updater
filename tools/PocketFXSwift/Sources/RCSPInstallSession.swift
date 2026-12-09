// SPDX-License-Identifier: GPL-3.0-only
// Standard RCSP dual-bank update session. No authentication bypass, no raw flash writes.
// Evidence: Jieli-Tech WeChat-Mini-Program-OTA 6db11194ba53e9f0caf08321bbbd683a7d904d60.
import Foundation

struct RCSPInstallSession {
    enum Stage: Equatable { case idle, features, topologyRead, fileInfo, eligibility, entering, transfer, verified, rebootRequested, loaderRequired, failed }
    private(set) var stage: Stage = .idle
    private(set) var progress: Double = 0
    enum Profile { case bleDualBank, usbHIDLoader, bleProbe }
    private(set) var topologyDescription = ""
    static func describeTopology(_ attrs: [UInt8:[UInt8]]) -> String {
        let hex: ([UInt8]) -> String = { $0.map { String(format:"%02x",$0) }.joined(separator:" ") }
        let banks = attrs[8] ?? [], flags = attrs[9] ?? []
        let kind: String
        if banks.count >= 2 && banks[1] == 0 && banks[0] == 1 && flags.first == 0 { kind = "ordinary dual-bank" }
        else if banks.count >= 2 && banks[1] == 0 && banks[0] == 0 && flags.first == 1 { kind = "single-bank loader required" }
        else { kind = "unknown/unsupported" }
        return "\(kind); attribute 08=[\(hex(banks))], 09=[\(hex(flags))]; attributes: " + attrs.keys.sorted().map { String(format:"%02x",$0) + "=[" + hex(attrs[$0] ?? []) + "]" }.joined(separator:" ")
    }
    private let profile: Profile
    private var image: [UInt8]
    private var pending: PadRCSPPacket?
    private var transfer: PadRCSPTransfer?
    private var next: UInt8 = 0
    init(ufw: [UInt8], profile: Profile = .bleDualBank) throws {
        guard (profile == .bleProbe || !ufw.isEmpty), ufw.count <= 16*1024*1024 else { throw PadRCSPError("Invalid image extent") }
        image = ufw; self.profile = profile
    }
    private mutating func command(_ op: UInt8,_ data: [UInt8] = []) -> PadRCSPPacket {
        let packet = PadRCSPPacket.cmd(op,next,data);next &+= 1;pending = packet;return packet
    }
    mutating func begin() throws -> PadRCSPPacket {
        guard stage == .idle else { throw PadRCSPError("Session already started") }
        stage = .features
        // Request only version, SDK, bank topology, OTA status, MTU; not auth credentials.
        return command(0x03,[0,0,0x23,0x60,2])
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
            case .loaderFinished: stage = .loaderRequired
            case .firmwareVerified: stage = .verified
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
            if profile == .bleProbe { stage = .topologyRead; return [] }
            guard let banks = attrs[8], banks.count >= 2, let flags = attrs[9], let mandatory = flags.first,
                  banks[1] == 0, (profile == .bleDualBank ? (banks[0] == 1 && mandatory == 0) : (banks[0] == 0 && mandatory == 1)) else {
                throw PadRCSPError("Unsupported RCSP bank/loader profile. No eligibility or write command sent.")
            }
            stage = .fileInfo;return [command(0xe1)]
        case .fileInfo:
            guard p.payload.count == 6 else { throw PadRCSPError("Invalid E1 result") }
            let off = PadRCSPPacket.be(p.payload.prefix(4)), n = PadRCSPPacket.be(p.payload.suffix(2))
            guard n <= PadRCSPPacket.maxPayload, off <= image.count, n <= image.count-off, n > 0 || off == 0 else { throw PadRCSPError("E1 range outside package") }
            stage = .eligibility;return [command(0xe2,n == 0 ? [profile == .usbHIDLoader ? 2 : 0] : Array(image[off..<off+n]))]
        case .eligibility:
            guard p.payload == [0] else { throw PadRCSPError("Device refused package eligibility") }
            stage = .entering;return [command(0xe3)]
        case .entering:
            guard p.payload == [0] else { throw PadRCSPError("Device refused update mode") }
            transfer = try PadRCSPTransfer(ufw:image,nextSequence:next);stage = .transfer;return []
        default: throw PadRCSPError("Unexpected RCSP response")
        }
    }
    mutating func reboot() throws -> PadRCSPPacket {
        guard stage == .verified else { throw PadRCSPError("No device firmware verification") }
        // E6 consumed the sequence next; use the following value for reboot.
        next &+= 1;stage = .rebootRequested;return command(0xe7,[0])
    }
}
