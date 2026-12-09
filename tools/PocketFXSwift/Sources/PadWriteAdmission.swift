// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Full-file pins distinguish reviewed official packages and the user's experimental reconstruction.
enum PadWriteAdmission {
    static let official: [String:String] = [
        "cb8e13db6eaf3f1589078167469d31d6bd66ffa5788463f5e80d88abdf45f894":"STARRYPAD MINI_010",
        "1fef3ae037a988228b7ba91a18b5d66e16ad70c188d58c8bb2a301833b6cef3e":"SMC-PAD Pocket_100"
    ]
    static let experimental = "ab119dac3703e8146bf6e4266672378d202ca6839d73ec3a1b006780fb4d045e"
    static func family(_ id: String) -> String { id.lastIndex(of:"_").map { String(id[..<$0]) } ?? "" }
    static func check(_ p: WirelessPackageInfo, sha: String, live: String, experimentalConfirmed: Bool, crossModelConfirmed: Bool = false) throws {
        guard p.chip == "AC636N", p.hasLoader, p.members.count == 9,
              ["STARRYPAD MINI","SMC-PAD Pocket"].contains(family(live)),
              ["STARRYPAD MINI","SMC-PAD Pocket"].contains(family(p.identity)),
              live.range(of:"^.{1,28}_[0-9]{3}$",options:.regularExpression) != nil else { throw PadRCSPError("Not a complete AC636N package or recognized mini-pad identity") }
        if family(live) != family(p.identity) {
            // Explicit Bluetooth-only laboratory policy. The USB caller uses the default false.
            // V100 has a distinct partition map; do not cross-flash it. No arbitrary hashes.
            guard crossModelConfirmed, experimentalConfirmed, live == "SMC-PAD Pocket_004",
                  (official[sha] == "STARRYPAD MINI_010" && p.identity == "STARRYPAD MINI_010" ||
                   sha == experimental && p.identity == "STARRYPAD MINI_008") else {
                throw PadRCSPError("Cross-model update requires explicit experimental consent and reviewed older-layout Donner firmware on Pocket V004; V100 and unreviewed packages are excluded")
            }
            return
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
