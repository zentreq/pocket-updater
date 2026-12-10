// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Full-file pins distinguish reviewed official packages and the user's experimental reconstruction.
enum PadWriteAdmission {
    static let official: [String:String] = [
        "cb8e13db6eaf3f1589078167469d31d6bd66ffa5788463f5e80d88abdf45f894":"STARRYPAD MINI_010",
        "1fef3ae037a988228b7ba91a18b5d66e16ad70c188d58c8bb2a301833b6cef3e":"SMC-PAD Pocket_100"
    ]
    static let experimental = "ab119dac3703e8146bf6e4266672378d202ca6839d73ec3a1b006780fb4d045e"
    static let pocket004 = "f9313117bb2f5f3c68f74db68a31294a9b3d513fa84b54472a19d7adf358badd"
    static let rejectedResearch: Set<String> = [
        "443517e6456d30e27e5fa43965b27de72574eb05010b2e6bcd5afa230e57e29d",
        "5771b88c1097dce4343734dcc33b90a2c055fa456e31a00385044ce8540d02d1"
    ]
    static func normalIdentity(_ id:String) -> Bool {
        !id.lowercased().hasPrefix("ota-") && id.utf8.allSatisfy{(32...126).contains($0)} && id.range(of:"^.{1,48}_[0-9]{3,8}$",options:.regularExpression) != nil
    }
    static func family(_ id: String) -> String { id.lastIndex(of:"_").map { String(id[..<$0]) } ?? "" }
    static func check(_ p: WirelessPackageInfo, sha: String, live: String, experimentalConfirmed: Bool, crossModelConfirmed: Bool = false) throws {
        guard p.chip == "AC636N", p.hasLoader, normalIdentity(live),
              sha.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else {
            throw PadRCSPError("Requires a complete AC636N FWSC, SHA-256 and normal live SINCO identity")
        }
        // Only explicit Bluetooth laboratory caller supplies this opt-in.
        // No vendor/model pairing allowlist. Host admission is not board compatibility.
        if crossModelConfirmed {
            guard experimentalConfirmed else {throw PadRCSPError("Explicit laboratory risk consent required")}
            guard !rejectedResearch.contains(sha) else {throw PadRCSPError("Known invalid or incompatible research package")}
            guard p.allDecodedMembersValid else {throw PadRCSPError("Laboratory FWSC must pass every decoded member CRC and allocation check")}
            return
        }
        guard p.members.count == 9,
              ["STARRYPAD MINI","SMC-PAD Pocket"].contains(family(live)),
              family(live) == family(p.identity) else {
            throw PadRCSPError("Normal updates require reviewed same-model firmware. Bluetooth laboratory mode supports other SINCO models.")
        }
        if official[sha] == p.identity { return }
        guard sha == experimental, p.identity == "STARRYPAD MINI_008", live == "STARRYPAD MINI_010", experimentalConfirmed else { throw PadRCSPError("Package is not one of the reviewed originals or explicitly authorized V008 reconstruction") }
    }
}

// A specific raw HID profile, not a generic HID protocol detector. USB transport
// sends 64-byte reports without a report ID, with zero padding only at frame end.
struct RCSPHIDReports {
    private var pending: [UInt8] = []
    static func encode(_ packet: PadRCSPPacket) throws -> [[UInt8]] {
        let wire = try packet.encode()
        return stride(from:0,to:wire.count,by:64).map { i in
            let a = Array(wire[i..<min(i+64,wire.count)]); return a + [UInt8](repeating:0,count:64-a.count)
        }
    }
    mutating func receive(_ report: [UInt8]) throws -> [PadRCSPPacket] {
        guard report.count == 64, pending.count <= 8192-64 else { throw PadRCSPError("Unsupported HID report size") }
        pending += report
        var packets = [PadRCSPPacket]()
        while !pending.isEmpty {
            if pending.allSatisfy({$0 == 0}) { pending=[]; break }
            guard pending.prefix(min(3,pending.count)).elementsEqual(([0xfe,0xdc,0xba] as [UInt8]).prefix(min(3,pending.count))) else { throw PadRCSPError("HID data is not raw RCSP; incompatible loader framing") }
            if pending.count < 7 { break }
            let n = Int(pending[5])*256+Int(pending[6])+8
            guard n >= 9, n <= PadRCSPPacket.maxPayload+10 else { throw PadRCSPError("Invalid HID RCSP length") }
            if pending.count < n { break }
            packets.append(try PadRCSPPacket.decode(Array(pending.prefix(n))));pending.removeFirst(n)
        }
        return packets
    }
}
