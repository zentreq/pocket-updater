// SPDX-License-Identifier: GPL-3.0-only
// A software reboot request is not independent mask-ROM recovery.
import Foundation

struct JieliUSBID: Hashable {
    let vendor: Int
    let product: Int
    var description: String { String(format:"%04X:%04X",vendor,product) }
}
struct JieliUSBDevice: Equatable {
    let id: JieliUSBID
    let location: UInt32
    var serial:String?=nil
}
struct JieliROMRoute: Equatable {
    let name: String
    let normal: Set<JieliUSBID>
    let rom: JieliUSBID
    let needsTankProInputs: Bool
    static let softKey: [UInt8] = [0xf0,0x22,0x24,0x35,0x7d,0xf7]
    // 0x7F is the vendor OTA arm, not this software recovery route.
    static let wl82 = JieliUSBID(vendor:0x4c4a,product:0x8057)
    static let wl83 = JieliUSBID(vendor:0x4c4a,product:0x2942)
    static let br25 = JieliUSBID(vendor:0x4c4a,product:0x2542)
    static let romIDs: Set<JieliUSBID> = [wl82,wl83,br25]
    static let sinco = JieliUSBID(vendor:0x3654,product:0x7756)
    static let customUSB = JieliUSBID(vendor:0x1209,product:0x000a)
    static let fm1USB = JieliUSBID(vendor:0x4c4a,product:0xc755)
    // Observed on physical Galaxia while MIDI identifies as ota-Galaxia_002.
    static let stereoOTAUSB = JieliUSBID(vendor:0x4d4a,product:0x4155)
    static let galaxiaSDKUSB = JieliUSBID(vendor:0x1209,product:0x0007)
    static let knownNormal: Set<JieliUSBID> = [sinco,customUSB,fm1USB,galaxiaSDKUSB,stereoOTAUSB]
    static func profile(_ identity: String) -> JieliROMRoute? {
        // GHR v0.11 source handles the exact software key; Rxx is reset source,
        // not a board ID. This is intentionally not a general GHR grammar.
        if identity.range(of:"^GHR-AMBIENT-0\\.11 R[0-9A-Fa-f]{2}$",options:.regularExpression) != nil {
            return JieliROMRoute(name:"GHR AMBIENT 0.11",normal:[customUSB],rom:wl82,needsTankProInputs:false)
        }
        if identity.range(of:"^(Galaxia|ELEMENTAL PRO)_(001|002|003|004)$",options:.regularExpression) != nil {
            return JieliROMRoute(name:identity.hasPrefix("Galaxia") ? "Galaxia stock" : "Elemental Pro stock",normal:[fm1USB],rom:wl82,needsTankProInputs:false)
        }
        if identity.range(of:"^ota-(Galaxia|ELEMENTAL PRO)_[0-9]{1,8}$",options:.regularExpression) != nil {
            return JieliROMRoute(name:"Stereo stock OTA loader",normal:[stereoOTAUSB],rom:wl82,needsTankProInputs:false)
        }
        if identity.range(of:"^SDK-Galaxia_[0-9]{1,8}$",options:.regularExpression) != nil {
            return JieliROMRoute(name:"Galaxia SDK (shared stereo board)",normal:[galaxiaSDKUSB],rom:wl82,needsTankProInputs:false)
        }
        switch identity {
        case "TANK-Gv2_097","TANK-Bv2_099","TANK-B2_099":
            return JieliROMRoute(name:"Tank v2 stock",normal:[sinco],rom:wl82,needsTankProInputs:false)
        case "FM-1_015","FM-1_016":
            return JieliROMRoute(name:"FM-1 stock",normal:[fm1USB],rom:wl82,needsTankProInputs:false)
        case "TANK PRO_040":
            return JieliROMRoute(name:"Tank Pro v040 stock",normal:[sinco],rom:wl83,needsTankProInputs:true)
        default:return nil
        }
    }
    // A single eligible MIDI pair must also be freshly identified by the caller.
    // The shared normal USB IDs alone do not identify a physical model.
    func preflight(_ devices:[JieliUSBDevice])->UInt32? {
        // SDK and OTA have dedicated IDs: unrelated HUSH hardware may remain
        // connected. Shared 4C4A:C755 stock mode retains the strict gate.
        let candidates = normal == [Self.galaxiaSDKUSB] || normal == [Self.stereoOTAUSB]
            ? devices.filter({normal.contains($0.id) || Self.romIDs.contains($0.id)})
            : devices.filter({Self.knownNormal.contains($0.id) || Self.romIDs.contains($0.id)})
        guard devices.filter({Self.romIDs.contains($0.id)}).isEmpty,
              candidates.count == 1 else{return nil}
        let matches=devices.filter{normal.contains($0.id)}
        guard matches.count == 1,let match=matches.first,match.location != 0,
              devices.filter({$0.location == match.location}).count == 1 else{return nil}
        return match.location
    }
    enum Observation: Equatable {case waiting, arrived, conflict}
    func inspect(_ devices:[JieliUSBDevice],at location:UInt32, midiCount:Int)->Observation {
        guard location != 0,midiCount>=0,midiCount<=1 else{return .conflict}
        if devices.contains(where:{Self.knownNormal.contains($0.id) && $0.location != location}) {return .conflict}
        let candidates=devices.filter{Self.romIDs.contains($0.id)}
        guard candidates.count<=1 else{return .conflict}
        if let candidate=candidates.first {
            guard candidate.id==rom,candidate.location==location else{return .conflict}
            // USB transition can briefly overlap with stale OS/CoreMIDI objects.
            let normalCount=devices.filter{Self.knownNormal.contains($0.id)}.count
            return normalCount==0 && midiCount==0 ? .arrived : .waiting
        }
        if devices.contains(where:{$0.location==location && !normal.contains($0.id)}) {return .conflict}
        return .waiting
    }
    static func describe(_ devices:[JieliUSBDevice])->String {
        let jieli = devices.filter{$0.id.vendor==0x4c4a || $0.id==galaxiaSDKUSB}
        guard !jieli.isEmpty else{return "No JieLi USB identifiers observed. This is not a hardware recovery capability test."}
        let ids=Dictionary(grouping:jieli,by:{$0.id})
        return ids.keys.sorted{$0.description<$1.description}.map { id in
            let label = romIDs.contains(id) ? "ROM VID/PID candidate" : (id==galaxiaSDKUSB ? "Galaxia SDK application or update loader; identify via MIDI" : (id==fm1USB ? "shared FM-1 / Galaxia / Elemental Pro normal USB candidate; identify via MIDI" : "unclassified JieLi USB"))
            return "\(id.description) · \(ids[id]!.count) · \(label)"
        }.joined(separator:"\n")
    }
}

