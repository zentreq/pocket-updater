import Foundation
import CryptoKit

enum StudioError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case let .message(s) = self { return s }; return nil }
}
func require(_ yes: Bool, _ why: String) throws { if !yes { throw StudioError.message(why) } }
func hex(_ n: Int, _ digits: Int = 6) -> String { String(format: "%0*X", digits, n) }
func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
func readLocal(_ url: URL, max: Int) throws -> Data {
    let v = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    try require(v.isRegularFile == true && (v.fileSize ?? 0) > 0 && (v.fileSize ?? 0) <= max, "Unexpected file type or size.")
    let data = try Data(contentsOf: url)
    try require(data.count == v.fileSize && data.count <= max, "File size changed.")
    return data
}
enum Wire {
    static let recovery: [UInt8] = [0xf0,0x22,0x24,0x35,0x7d,0xf7]
    static func pack(_ raw: [UInt8], widthIn: Int, widthOut: Int) -> [UInt8] {
        var a = 0, bits = 0, out = [UInt8]()
        for b in raw {
            a |= Int(b) << bits; bits += widthIn
            while bits >= widthOut {
                out.append(UInt8(a & ((1 << widthOut) - 1))); a >>= widthOut; bits -= widthOut
            }
        }
        if widthIn > widthOut && bits > 0 {out.append(UInt8(a))}
        return out
    }
    static func le(_ n: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: n >> ($0*8)) } }
    static func int(_ b: [UInt8], _ off: Int, _ count: Int) -> Int {
        (0..<count).reduce(0) { $0 | (Int(b[off+$1]) << ($1*8)) }
    }
    static func stock(_ cmd: UInt8, _ payload: [UInt8] = []) -> [UInt8] {
        let header = [UInt8(0),0x59,cmd] + le(payload.count,3)
        return [0xf0] + pack(header + payload + [UInt8(truncatingIfNeeded: ~payload.reduce(0){$0+Int($1)})],widthIn:8,widthOut:7) + [0xf7]
    }
    static func stockReply(_ msg: [UInt8], command: UInt8) -> [UInt8]? {
        guard msg.count >= 10, msg.first == 0xf0,msg.last == 0xf7,msg.dropFirst().dropLast().allSatisfy({$0<128}) else {return nil}
        let a = pack(Array(msg.dropFirst().dropLast()),widthIn:7,widthOut:8)
        guard a.count >= 7,a[0]==0,a[1]==0x59,a[2]==command,int(a,3,3)==a.count-7 else{return nil}
        let p = Array(a[6..<(a.count-1)])
        guard a.last == UInt8(truncatingIfNeeded: ~p.reduce(0){$0+Int($1)}) else{return nil}
        return p
    }
    static func lumen(_ op: UInt8, id: UInt8, args: [UInt8] = []) throws -> [UInt8] {
        try require(id > 0 && id < 128 && op < 128 && args.allSatisfy{$0<128}, "Invalid MIDI fields.")
        return [0xf0,0x7d,0x4f,0x58,0x38,1,id,op] + args + [0xf7]
    }
    static func lumenReply(_ a: [UInt8], op: UInt8, id: UInt8) throws -> [UInt8]? {
        guard a.count >= 10, Array(a.prefix(5)) == [0xf0,0x7d,0x4f,0x58,0x78], a.last == 0xf7,
              a[6]==id,a[7]==op else{return nil}
        try require(a.dropFirst().dropLast().allSatisfy{$0<128} && a[5]==1,"Unsupported or malformed Lumen protocol.")
        try require(a[8]==0,"Lumen rejected operation \(op), status \(a[8]).")
        return Array(a[9..<(a.count-1)])
    }
    // Validate variable-length Lumen slots consistently for discovery and editing.
    static func checkedSlot(_ r: [UInt8], index: Int) throws -> [UInt8] {
        let declared = r.count >= 5 ? Int(r[4]) : -1
        let valid = r.count >= 5 && Int(r[0]) == index && r[3] <= 1 && (0...6).contains(declared) && r.count >= 5 + declared
        try require(valid, "Invalid Lumen slot reply for slot \(index): length=\(r.count), declared values=\(declared).")
        return r
    }
    static func text(_ b: [UInt8]) -> String { String(decoding: b.prefix(while:{$0 != 0}),as:UTF8.self) }
}
struct Splitter {
    private var frame = [UInt8]()
    mutating func receive(_ bytes: [UInt8]) -> [[UInt8]] {
        var out = [[UInt8]]()
        for b in bytes {
            if b >= 0xf8 { continue }
            if b == 0xf0 { frame = [b] }
            else if b == 0xf7, !frame.isEmpty { frame.append(b); out.append(frame); frame.removeAll(keepingCapacity:true) }
            else if b < 0x80 && !frame.isEmpty && frame.count < 8192 {frame.append(b)}
            else { frame.removeAll(keepingCapacity:true) }
        }
        return out
    }
}
struct ImageReport {
    let sha: String, size: Int, appSize: Int, area: Int, changedSectors: Int?, stockCompatible: Bool
    var description: String {
        "PRCT size: \(size.formatted()) bytes\nSHA-256: \(sha)\nApplication: \(appSize.formatted()) bytes\nArea bytes: \(area.formatted())\nDirectory and payload CRCs: valid\nStock comparison: \(stockCompatible ? "boot and protected tail match" : "not established")\nChanged 4 KiB sectors: \(changedSectors.map(String.init) ?? "—")\nThis is an offline image assessment, not permission to flash."
    }
}
enum PRCT {
    static let size = 0x13c000, appStart = 0x5000
    static let sampleSHA = "e8385c388ed21c204c5790e9030517b214febab1e098d21c1d88968e7b527d41"
    static let referenceSHA = "02aef4fbe91affc83bc098d71572b50ea93bde7383a8b0f3341d3bd602ab8a8a"
    static let bootSHA = "c2ca146b474ffe40e4194af9a4ab3991b8336bfc108fc3b57eca58eed2a3e45d"
    static func crc(_ b: ArraySlice<UInt8>) -> Int {
        var a=0
        for v in b { a ^= Int(v)<<8; for _ in 0..<8 { a = ((a << 1) ^ ((a & 0x8000) != 0 ? 0x1021 : 0)) & 65535 } }
        return a
    }
    static func plain(_ image: [UInt8]) -> [UInt8] {
        var out = [UInt8]();out.reserveCapacity(image.count)
        for i in stride(from:0,to:image.count,by:32) {
            var key = 0x980f ^ ((i>>2)&65535)
            for x in image[i..<min(i+32,image.count)] {
                out.append(x ^ UInt8(truncatingIfNeeded:key))
                key = ((key << 1) ^ ((key & 0x8000) != 0 ? 0x1021 : 0)) & 65535
            }
        }
        return out
    }
    static func inspect(_ image: Data, reference: Data?) throws -> ImageReport {
        try require(image.count == size,"Image is not a 0x13C000-byte Tank Pro raw PRCT.")
        let bytes = Array(image), p = plain(Array(bytes[appStart...]))
        let names = ["app_area_head","app.bin","cfg_tool.bin"]
        for (i,name) in names.enumerated() {
            let at=i*32
            try require(Wire.text(Array(p[(at+16)..<(at+32)]))==name && crc(p[(at+2)..<(at+32)]) == Wire.int(p,at,2),"PRCT directory entry \(i) invalid.")
        }
        let area = Wire.int(p,8,4), ao=Wire.int(p,36,4), al=Wire.int(p,40,4), co=Wire.int(p,68,4), cl=Wire.int(p,72,4)
        try require(Wire.int(p,4,4)==0x18000120 && area>=0x120 && area<=p.count && ao>=0x120 && ao<=area && al>0 && al<=area-ao && co>=ao+al && co<=area && cl>0 && cl<=area-co,"Invalid PRCT bounds.")
        try require(crc(p[32..<area])==Wire.int(p,2,2) && crc(p[ao..<ao+al])==Wire.int(p,34,2) && crc(p[co..<co+cl])==Wire.int(p,66,2),"PRCT payload CRC mismatch.")
        var compatible=false; var changed:Int?
        if let reference=reference {
            try require(reference.count>=size,"Reference is shorter than PRCT.")
            let ref=Array(reference.prefix(size)), tail=(appStart+area+4095)&(~4095)
            changed = stride(from:0,to:size,by:4096).filter { bytes[$0..<$0+4096] != ref[$0..<$0+4096] }.count
            compatible=bytes[..<appStart]==ref[..<appStart] && bytes[tail...]==ref[tail...]
        }
        return ImageReport(sha:digest(image),size:size,appSize:al,area:area,changedSectors:changed,stockCompatible:compatible)
    }
}
