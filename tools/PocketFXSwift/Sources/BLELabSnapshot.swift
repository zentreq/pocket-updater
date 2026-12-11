// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct BLELabSnapshot: Codable, Equatable {
    static let schema = "pocket-updater-ble-lab-v1"
    static let maxBytes=512*1024
    struct Characteristic:Codable,Equatable {
        var uuid:String
        var properties:UInt
        var notifying:Bool
    }
    struct Service:Codable,Equatable {
        var uuid:String
        var primary:Bool
        var characteristics:[Characteristic]=[]
    }
    struct Event:Codable,Equatable {
        var elapsed:Double
        var kind:String
        var detail:String
    }
    var format=Self.schema
    var uuid:String
    var name:String
    var capturedAt:Date
    var advertisementCount=0
    var minRSSI:Int?
    var maxRSSI:Int?
    var lastRSSI:Int?
    var advertisedServices:[String]=[]
    var overflowServices:[String]=[]
    var solicitedServices:[String]=[]
    var manufacturerHex:String?
    var serviceData:[String:String]=[:]
    var connectable:Bool?
    var txPower:Int?
    var systemConnected=false
    var discoveryComplete=false
    var services:[Service]=[]
    var identity:String?
    var events:[Event]=[]
    var droppedEvents=0

    mutating func recordRSSI(_ n:Int) {
        advertisementCount=min(1_000_000,advertisementCount+1)
        guard (-127...20).contains(n) else{return}
        lastRSSI=n;minRSSI=min(minRSSI ?? n,n);maxRSSI=max(maxRSSI ?? n,n)
    }
    mutating func event(_ kind:String,_ detail:String,elapsed:Double) {
        guard events.count<128 else{droppedEvents=min(1_000_000,droppedEvents+1);return}
        events.append(.init(elapsed:max(0,elapsed),kind:String(kind.prefix(80)),detail:String(detail.prefix(1024))))
    }
    var profile:String {
        let ids=Set(services.map{$0.uuid.uppercased()})
        var labels=[String]()
        if ids.contains("AE40"){labels.append("SINCO candidate")}
        if ids.contains("AE00"){labels.append("RCSP candidate")}
        if ids.contains("03B80E5A-EDE8-4B33-A751-6CE34EC4C700"){labels.append("BLE MIDI")}
        return labels.joined(separator:" · ")
    }
    private var fingerprint:[String:Int] {
        var result=[String:Int]()
        for s in services {
            result["Service \(s.uuid) primary=\(s.primary)",default:0]+=1
            for c in s.characteristics {result["\(s.uuid)/\(c.uuid) properties=0x\(String(c.properties,radix:16))",default:0]+=1}
        }
        return result
    }
    func comparison(to other:Self)->[String] {
        var lines=[String]()
        if uuid != other.uuid {lines.append("Different CoreBluetooth UUIDs; physical-unit equivalence is not established.")}
        if name != other.name {lines.append("Name: \(name) → \(other.name)")}
        if identity != other.identity {lines.append("SINCO identity: \(identity ?? "not read") → \(other.identity ?? "not read")")}
        if !discoveryComplete || !other.discoveryComplete {lines.append("At least one GATT discovery is incomplete; absence is not evidence of removal.")}
        for (label,a,b) in [("Advertised",advertisedServices,other.advertisedServices),("Overflow",overflowServices,other.overflowServices),("Solicited",solicitedServices,other.solicitedServices)] {
            for id in Set(a).subtracting(Set(b)).sorted(){lines.append("- \(label) \(id)")}
            for id in Set(b).subtracting(Set(a)).sorted(){lines.append("+ \(label) \(id)")}
        }
        if manufacturerHex != other.manufacturerHex {lines.append("Manufacturer data differs")}
        if serviceData != other.serviceData {lines.append("Service data differs")}
        if connectable != other.connectable {lines.append("Connectable flag differs")}
        let a=fingerprint,b=other.fingerprint
        for key in Set(a.keys).union(b.keys).sorted() {
            let d=b[key,default:0]-a[key,default:0]
            if d != 0 {lines.append("\(d>0 ? "+" : "-")\(abs(d)) \(key)")}
        }
        return lines.isEmpty ? ["No differences in compared identity, advertising fields or GATT fingerprints."]:lines
    }
    func encoded()throws->Data {
        let e=JSONEncoder();e.outputFormatting=[.prettyPrinted,.sortedKeys];e.dateEncodingStrategy = .iso8601
        let d=try e.encode(self);guard d.count<=Self.maxBytes else{throw Invalid.snapshot};return d
    }
    static func decode(_ data:Data)throws->Self {
        guard data.count>0,data.count<=maxBytes else{throw Invalid.snapshot}
        let d=JSONDecoder();d.dateDecodingStrategy = .iso8601
        let s=try d.decode(Self.self,from:data)
        guard s.format==schema,UUID(uuidString:s.uuid) != nil,s.name.count<=256,
              s.services.count<=128,s.services.allSatisfy({$0.uuid.count<=64 && $0.characteristics.count<=128 && $0.characteristics.allSatisfy{$0.uuid.count<=64}}),
              s.events.count<=128,s.events.allSatisfy({$0.elapsed.isFinite && $0.elapsed>=0 && $0.kind.count<=80 && $0.detail.count<=1024}),
              s.advertisementCount>=0,s.advertisementCount<=1_000_000,s.droppedEvents>=0,
              [s.advertisedServices,s.overflowServices,s.solicitedServices].allSatisfy({$0.count<=128 && $0.allSatisfy{$0.count<=64}}),
              s.serviceData.count<=128,s.serviceData.allSatisfy({$0.key.count<=64 && $0.value.count<=1024}),
              (s.manufacturerHex?.count ?? 0)<=1024,(s.identity?.count ?? 0)<=256 else{throw Invalid.snapshot}
        return s
    }
    enum Invalid:LocalizedError {
        case snapshot
        var errorDescription:String?{"Invalid or oversized Pocket Updater BLE lab snapshot."}
    }
}
