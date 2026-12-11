// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Only transactions observed in the MidiSuite 2.0 V100 management log.
// No generic region/address write interface is exposed to the UI.
enum V100MusicRole:UInt8,CaseIterable {
    case auto=0x80,central=0x81,peripheral=0x82
    var title:String {
        switch self {case .auto:return "Auto";case .central:return "Central / master";case .peripheral:return "Peripheral / slave"}
    }
    var writeObserved:Bool {self != .peripheral}
}
struct V100ManagementError:LocalizedError {
    let message:String
    init(_ message:String){self.message=message}
    var errorDescription:String?{message}
}
struct V100ManagementSnapshot {
    var info:[UInt8]=[]
    var slots:[[UInt8]]=[]
    var host:[UInt8]=[]
    var peer:[UInt8]=[]
    var slotCount:Int {info.count==64 ? Int(info[5]):0}
    var capacity:Int {info.count==64 ? Int(info[12]) | Int(info[13])<<8 | Int(info[14])<<16 | Int(info[15])<<24 : 0}
    var capabilities:Int {info.count==64 ? Int(info[8]) | Int(info[9])<<8 | Int(info[10])<<16 | Int(info[11])<<24 : 0}
    var role:V100MusicRole? {host.count==40 ? V100MusicRole(rawValue:host[7]):nil}
    var blankTargetProfile:Bool {host.count==40 && host[5]==0 && host[6]<=1 && host[8...].allSatisfy{$0==0}}
    var originalIndicators:Bool {info.count==64 && info[6]==255 && info[40]==255}
}
struct V100ManagementSession {
    enum Operation {case refresh,role(V100MusicRole),original}
    private enum Step {
        case info,slot(Int),host,peer,writeHost,verifyHost,writeOriginal,verifyOriginal,done
    }
    private var step=Step.info
    private let operation:Operation
    private var expectedHost:[UInt8]=[]
    private(set) var snapshot=V100ManagementSnapshot()
    init(_ operation:Operation){self.operation=operation}
    var complete:Bool {if case .done=step{return true};return false}
    private static func le(_ n:Int,_ count:Int)->[UInt8] {(0..<count).map{UInt8(truncatingIfNeeded:n >> ($0*8))}}
    private static func packet(_ command:UInt8,_ payload:[UInt8])->Data {
        let checksum=UInt8(truncatingIfNeeded:~payload.reduce(0){$0+Int($1)})
        return Data([0,0x59,command]+le(payload.count,3)+payload+[checksum])
    }
    private static func header(_ addr:Int,_ length:Int)->[UInt8] {[7]+le(addr,4)+le(length,3)}
    private var readRange:(Int,Int)? {
        switch step {
        case .info,.verifyOriginal:return (0,64)
        case .slot(let i):return (0x100+16*i,16)
        case .host,.verifyHost:return (0x600,40)
        case .peer:return (0x640,65)
        default:return nil
        }
    }
    var request:Data? {
        if let (a,n)=readRange {return Self.packet(0x23,Self.header(a,n))}
        switch step {
        case .writeHost:return Self.packet(0x22,Self.header(0x600,40)+expectedHost)
        case .writeOriginal:
            let command=Array("SPYC".utf8)+[1,3,255,0]+[UInt8](repeating:0,count:12)
            return Self.packet(0x22,Self.header(0,20)+command)
        default:return nil
        }
    }
    static func completeLength(_ data:Data)throws->Int? {
        let b=Array(data)
        guard b.count<=128 else{throw V100ManagementError("Management response exceeds bound")}
        if b.count>=2 && Array(b.prefix(2)) != [0,0x59] {throw V100ManagementError("Unexpected SINCO header")}
        guard b.count>=6 else{return nil}
        let n=7+Int(b[3])+(Int(b[4])<<8)+(Int(b[5])<<16)
        guard n<=128,b.count<=n else{throw V100ManagementError("Invalid management frame length")}
        return n
    }
    private static func decode(_ data:Data)throws->(UInt8,[UInt8]) {
        guard let n=try completeLength(data),n==data.count else{throw V100ManagementError("Incomplete management frame")}
        let b=Array(data)
        guard b.dropFirst(6).reduce(0,{$0+Int($1)}) & 255 == 255 else{throw V100ManagementError("Management checksum mismatch")}
        return (b[2],Array(b[6..<(b.count-1)]))
    }
    private static func checkInfo(_ b:[UInt8])throws {
        guard b.count==64,Array(b.prefix(4))==Array("SPYD".utf8),b[4]==1,b[5]==4,
              Array(b[56..<64])==[8,0,0,0,3,0,0,0] else{throw V100ManagementError("Unreviewed INFO signature, version, slot count or target; no write sent")}
    }
    private static func checkHost(_ b:[UInt8])throws {
        guard b.count==40,Array(b.prefix(4))==Array("BHCF".utf8),b[4]==1,
              V100MusicRole(rawValue:b[7]) != nil else{throw V100ManagementError("Unreviewed HOST structure or role")}
    }
    mutating func accept(_ data:Data)throws {
        let (cmd,p)=try Self.decode(data)
        let bytes:[UInt8]
        if let (a,n)=readRange {
            guard cmd==0x23,p.count==8+n,Array(p.prefix(8))==Self.header(a,n) else{throw V100ManagementError("Read response did not match region, address and length")}
            bytes=Array(p.dropFirst(8))
        }else{
            guard cmd==0,p==[0] else{throw V100ManagementError("Write was not acknowledged; reconnect and inspect before retrying")}
            bytes=[]
        }
        switch step {
        case .info:
            try Self.checkInfo(bytes);snapshot.info=bytes
            switch operation {
            case .refresh:step = .slot(0)
            case .role(let role):
                guard role.writeObserved,snapshot.originalIndicators else{throw V100ManagementError("Role write requires observed role and original-program indicators")}
                step = .host
            case .original:step = .writeOriginal
            }
        case .slot(let i):
            snapshot.slots.append(bytes)
            step = i==3 ? .host : .slot(i+1)
        case .host:
            try Self.checkHost(bytes);snapshot.host=bytes
            if case .role(let role)=operation {
                // Capture has blank filter and only runtime byte 6 changing.
                // Do not infer named-filter encoding or write unknown fields.
                guard snapshot.blankTargetProfile else{throw V100ManagementError("HOST has unreviewed fields or a nonblank target filter; no write sent")}
                if snapshot.role==role {step = .peer;return}
                expectedHost=bytes;expectedHost[6]=0;expectedHost[7]=role.rawValue
                step = .writeHost
            } else {step = .peer}
        case .writeHost:step = .verifyHost
        case .verifyHost:
            try Self.checkHost(bytes)
            var normalized=bytes
            guard normalized[6]<=1 else{throw V100ManagementError("Unknown HOST runtime byte after write")}
            normalized[6]=0
            guard normalized==expectedHost else{throw V100ManagementError("HOST readback differs; write outcome uncertain")}
            snapshot.host=bytes;step = .peer
        case .peer:
            guard bytes.count==65,Array(bytes.prefix(4))==Array("BHPR".utf8),bytes[4]==1 else{throw V100ManagementError("Unreviewed peer status structure")}
            snapshot.peer=bytes;step = .done
        case .writeOriginal:step = .verifyOriginal
        case .verifyOriginal:
            try Self.checkInfo(bytes);snapshot.info=bytes
            guard snapshot.originalIndicators else{throw V100ManagementError("Original-program indicators do not match captured original state")}
            step = .done
        case .done:throw V100ManagementError("Unexpected response after completion")
        }
    }
}
