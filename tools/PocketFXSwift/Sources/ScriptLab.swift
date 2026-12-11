// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Inspection only. No claims of a complete vendor image validator or executable format.
struct ScriptImageInspection {
    static let maxBytes=1024*1024 // Local resource limit, NOT the device slot capacity.
    let bytes:Data
    init(_ bytes:Data)throws {
        guard (48...Self.maxBytes).contains(bytes.count),
              bytes.prefix(4)==Data("SPY1".utf8) else{throw ManagementResearchError("Not a bounded SPY1 candidate (expected 48+ bytes and SPY1 at offset zero).")}
        self.bytes=bytes
    }
    var headerHex:String {ResearchHex.format(bytes.prefix(48))}
    // Full-file CRC32 fingerprint, not verification of the vendor embedded checksum.
    var crc32:UInt32 {
        var crc:UInt32=0xffffffff
        for b in bytes {
            crc ^= UInt32(b)
            for _ in 0..<8 {crc=(crc & 1 != 0) ? (crc >> 1)^0xedb88320 : crc >> 1}
        }
        return ~crc
    }
}
struct ManagementResearchError:LocalizedError {
    let message:String
    init(_ message:String){self.message=message}
    var errorDescription:String?{message}
}
enum ResearchHex {
    static func format(_ data:Data)->String {data.map{String(format:"%02x",$0)}.joined(separator:" ")}
    static func decode(_ text:String)throws->Data {
        let bytes=Array(text.utf8)
        guard bytes.count%2==0,bytes.count<=131072 else{throw ManagementResearchError("Invalid payload hex length")}
        func nibble(_ b:UInt8)throws->UInt8 {
            switch b {
            case 48...57:return b-48
            case 65...70:return b-55
            case 97...102:return b-87
            default:throw ManagementResearchError("Non-hexadecimal payload byte")
            }
        }
        var result=Data();result.reserveCapacity(bytes.count/2)
        for i in stride(from:0,to:bytes.count,by:2){result.append(try (nibble(bytes[i])<<4)|nibble(bytes[i+1]))}
        return result
    }
}
struct ManagementCapture {
    static let maxBytes=4*1024*1024
    struct Frame:Decodable {
        let elapsed:Double
        let direction:String
        let connection:Int
        let generation:Int
        let attribute:Int
        let command:Int
        let payload:String
        let size:Int
        let markers:[String]
        var key:String {
            String(format:"%@ conn %03x/%d attr %04x cmd %02x",direction,connection,generation,attribute,command)
        }
    }
    struct Observation {
        let frame:Frame
        let bytes:Data
        var markers:[String] {
            ["SPYD","SPY1","HOST"].filter{bytes.range(of:Data($0.utf8)) != nil}
        }
        var label:String {String(format:"%.3f s · %@ · %d B",frame.elapsed,frame.key,bytes.count)}
    }
    let frames:[Observation]
    init(_ data:Data)throws {
        guard (1...Self.maxBytes).contains(data.count) else{throw ManagementResearchError("Capture JSON exceeds local size limit")}
        let raw=try JSONDecoder().decode([Frame].self,from:data)
        guard raw.count<=4096 else{throw ManagementResearchError("Too many frames (limit 4096)")}
        frames=try raw.map{f in
            guard f.elapsed.isFinite,f.elapsed>=0,["TX","RX"].contains(f.direction),
                  (0...4095).contains(f.connection),(0...1_000_000).contains(f.generation),
                  (1...65535).contains(f.attribute),(0...255).contains(f.command),
                  (0...65536).contains(f.size),f.payload.utf8.count==2*f.size,
                  f.markers.count<=3,f.markers.allSatisfy({["SPYD","SPY1","HOST"].contains($0)}) else {
                throw ManagementResearchError("Invalid decoded capture frame")
            }
            return Observation(frame:f,bytes:try ResearchHex.decode(f.payload))
        }
    }
    var histogram:String {
        var counts=[String:Int]()
        for x in frames {counts[x.frame.key,default:0]+=1}
        return counts.keys.sorted().map{"\($0): \(counts[$0] ?? 0)"}.joined(separator:"\n")
    }
    static func compare(_ a:Observation,_ b:Observation)->String {
        let x=Array(a.bytes),y=Array(b.bytes)
        var lines=["Payload sizes: \(x.count) → \(y.count)"]
        if a.frame.key != b.frame.key {lines.append("Different transport/command keys; compare cautiously.")}
        var differences=0
        for i in 0..<min(x.count,y.count) where x[i] != y[i] {
            differences+=1
            if differences<=128 {lines.append(String(format:"%04x: %02x → %02x",i,x[i],y[i]))}
        }
        lines.append("Changed overlapping bytes: \(differences)")
        if x.count != y.count {lines.append("Non-overlapping bytes: \(abs(x.count-y.count))")}
        if differences>128 {lines.append("Only first 128 differences shown.")}
        return lines.joined(separator:"\n")
    }
}
