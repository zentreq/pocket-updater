// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Read-only protocol and package inspection. No command to enter OTA, erase,
// write flash, or reboot is exposed here. Keep this parser independent of the
// existing USB firmware allowlist.
struct WirelessInspectError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
struct WirelessPackageInfo {
    struct Member {
        let name: String
        let type: Int
        let offset: Int
        let length: Int
        let storedCRCMatches: Bool
    }
    let identity: String
    let chip: String
    let ufw: [UInt8]
    let members: [Member]
    let wrapperCount: Int
    let allDecodedMembersValid: Bool
    init(identity:String,chip:String,ufw:[UInt8],members:[Member],wrapperCount:Int,allDecodedMembersValid:Bool = false) {
        self.identity=identity;self.chip=chip;self.ufw=ufw;self.members=members;self.wrapperCount=wrapperCount
        self.allDecodedMembersValid=allDecodedMembersValid
    }
    var hasLoader: Bool { members.contains { $0.type == 100 && $0.name == "ota.bin" && $0.length > 0 && $0.storedCRCMatches } }
    static let maxBytes = 16 * 1024 * 1024
    static func crc(_ bytes: ArraySlice<UInt8>) -> Int {
        var c = 0
        for x in bytes { c ^= Int(x) << 8; for _ in 0..<8 { c = ((c << 1) ^ ((c & 0x8000) == 0 ? 0 : 0x1021)) & 65535 } }
        return c
    }
    static func xor(_ b: ArraySlice<UInt8>) -> [UInt8] {
        var k = 0xffff
        return b.map { x in let v = x ^ UInt8(k & 255); k = ((k << 1) ^ ((k & 0x8000) == 0 ? 0 : 0x1021)) & 65535; return v }
    }
    static func le(_ b: [UInt8], _ i: Int, _ n: Int) -> Int {
        (0..<n).reduce(0) { $0 | (Int(b[i+$1]) << (8*$1)) }
    }
    static func ascii(_ bytes: ArraySlice<UInt8>) -> String? {
        let prefix = bytes.prefix { $0 != 0 }
        guard !prefix.isEmpty, prefix.allSatisfy({ (32...126).contains($0) }) else { return nil }
        return String(bytes: prefix, encoding: .ascii)
    }
    static func parse(_ raw: [UInt8]) throws -> WirelessPackageInfo {
        guard raw.count >= 1024, raw.count <= maxBytes else { throw WirelessInspectError("Firmware size is outside inspection limits.") }
        var matches: [WirelessPackageInfo] = []
        for count in [20,36] {
            if let p = try? parseWrapped(raw, count) { matches.append(p) }
        }
        guard matches.count == 1, let result = matches.first else { throw WirelessInspectError("No unique, valid FWSC envelope and code-member CRC chain. Raw dumps are not FWSC.") }
        return result
    }
    // AC636N ancillary encryption uses absolute UFW offsets in 32-byte blocks.
    // Validate the logical CRC and full allocated extent of each entry.
    static func decodedMembersValid(_ ufw:[UInt8],_ table:ArraySlice<UInt8>,_ count:Int) -> Bool {
        guard count > 0, count <= 64, table.count == count*80 else {return false}
        let start=table.startIndex
        var ranges=[Range<Int>]()
        for i in 0..<count {
            let e=xor(table[(start+i*80)..<(start+(i+1)*80)])
            let off=le(e,8,4), size=le(e,12,4), alloc=le(e,16,4), flags=le(e,24,4)
            guard off >= 64+count*80, off <= ufw.count, off%32 == 0,
                  size <= alloc, alloc <= ufw.count-off, alloc%32 == 0,
                  flags == 0 || flags == alloc else {return false}
            if alloc > 0 {
                let r=off..<(off+alloc)
                guard !ranges.contains(where:{$0.overlaps(r)}) else {return false}
                ranges.append(r)
            }
            var c=0, k=0
            for j in 0..<size {
                if j%32 == 0 {k=(0x980f ^ ((off+j)>>2)) & 65535}
                let x=flags == 0 ? ufw[off+j] : ufw[off+j] ^ UInt8(k&255)
                if flags != 0 {k=((k<<1)^((k&0x8000)==0 ? 0 : 0x1021))&65535}
                c ^= Int(x)<<8
                for _ in 0..<8 {c=((c<<1)^((c&0x8000)==0 ? 0 : 0x1021))&65535}
            }
            guard c == le(e,4,2) else {return false}
        }
        return true
    }
    private static func parseWrapped(_ raw: [UInt8], _ count: Int) throws -> WirelessPackageInfo {
        guard raw.count >= count*48 else { throw WirelessInspectError("Short wrapper") }
        var ufw = [UInt8](), name = [UInt8](), ended = false
        ufw.reserveCapacity(raw.count-count)
        for i in 0..<count {
            ufw += raw[i*48..<i*48+47]
            let m = raw[i*48+47]
            // Some Sinco packages pad with '@', others use 0x7d. Interpret
            // terminator only as the start of uniform trailing padding.
            let remaining = (i..<count).map { raw[$0*48+47] }
            if (m == 0x40 || m == 0x7d) && remaining.allSatisfy({$0 == m}) { ended = true }
            if ended { continue }
            let v = UInt8(truncatingIfNeeded: Int(m)-i-1)
            guard (32...126).contains(v) else { throw WirelessInspectError("Invalid product metadata") }
            name.append(v)
        }
        ufw += raw[(count*48)...]
        guard let id = String(bytes:name,encoding:.ascii), id.range(of:"^.{1,28}_[0-9]{3,8}([A-Za-z0-9._-]*)$",options:.regularExpression) != nil,
              ufw.count >= 64 else { throw WirelessInspectError("Missing product identity") }
        let h = xor(ufw[0..<64]), n = le(h,8,2)
        guard le(h,0,2) == crc(h[2...]), le(h,4,4) == ufw.count,
              let chip = ascii(h[16..<32]), chip.range(of:"^AC[0-9A-Z]{3,10}$",options:.regularExpression) != nil,
              (1...64).contains(n), 64+n*80 <= ufw.count else { throw WirelessInspectError("Header CRC or extent") }
        let table = ufw[64..<64+n*80]
        guard crc(table) == le(h,2,2) else { throw WirelessInspectError("Directory CRC") }
        var entries: [Member] = [], ranges: [Range<Int>] = [], names = Set<String>()
        for i in 0..<n {
            let e = xor(table[(64+i*80)..<(144+i*80)])
            let t = le(e,0,2), a = le(e,8,4), s = le(e,12,4), flags = le(e,24,4)
            guard let label = ascii(e[64..<80]), names.insert(label).inserted,
                  a >= 64+n*80, a <= ufw.count, s <= ufw.count-a else { throw WirelessInspectError("Invalid member extent/name") }
            let range = a..<a+s
            if s > 0 {
                guard !ranges.contains(where: {$0.overlaps(range)}) else { throw WirelessInspectError("Overlapping members") }
                ranges.append(range)
            }
            let ok = crc(ufw[range]) == le(e,4,2)
            if [0,32,100].contains(t) {
                guard flags == 0, s > 0, ok else { throw WirelessInspectError("Code-member CRC or flags") }
            }
            entries.append(Member(name:label,type:t,offset:a,length:s,storedCRCMatches:ok))
        }
        guard entries.filter({$0.type == 0 && $0.name == "flash.bin"}).count == 1 else { throw WirelessInspectError("Missing primary flash") }
        return WirelessPackageInfo(identity:id,chip:chip,ufw:ufw,members:entries,wrapperCount:count,allDecodedMembersValid:chip == "AC636N" && decodedMembersValid(ufw,table,n))
    }
}

// Documented SINCO control identity request only. BLE uses raw 00 59 frames,
// unlike the seven-bit USB MIDI wrapping. Never send this on the OTA service.
enum WirelessIdentityProbe {
    static let request = Data([0,0x59,0x11,0,0,0,0xff])
    static func parse(_ b: [UInt8]) throws -> String? {
        guard b.count <= 256 else { throw WirelessInspectError("Identity response too large") }
        if b.count < 6 { return nil }
        guard b[0] == 0, b[1] == 0x59, b[2] == 0x11 else { throw WirelessInspectError("Not a SINCO identity response") }
        let n = Int(b[3]) | Int(b[4]) << 8 | Int(b[5]) << 16
        guard (1...128).contains(n) else { throw WirelessInspectError("Invalid identity length") }
        if b.count < 7+n { return nil }
        guard b.count == 7+n else { throw WirelessInspectError("Trailing data in identity response") }
        let payload = Array(b[6..<6+n])
        guard b[6+n] == UInt8(truncatingIfNeeded: ~payload.reduce(0){$0+Int($1)}),
              let id = WirelessPackageInfo.ascii(payload[...]),
              id.range(of:"^.{1,48}_[0-9]{3,8}$",options:.regularExpression) != nil else { throw WirelessInspectError("Invalid identity checksum or text") }
        return id
    }
}
