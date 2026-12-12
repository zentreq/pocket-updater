// SPDX-License-Identifier: GPL-3.0-only
import Foundation

enum SoundLibraryError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case let .invalid(message) = self { return message }; return nil }
}

enum SoundPresetFormat: String, CaseIterable {
    case tank = "Tank G/B · Station G/B"
    case pocket = "Pocket AMP · Blackbox · SK17"
    case pro = "Tank Pro"
    case mk20 = "MK20 · URM-500"
    case mk300 = "MK300 · URM-1000"

    var count: Int {
        switch self { case .tank: return 36; case .pocket: return 80; case .pro: return 120; case .mk20: return 150; case .mk300: return 160 }
    }
    var stride: Int {
        switch self { case .tank: return 21; case .pocket: return 92; case .pro: return 388; case .mk20: return 412; case .mk300: return 448 }
    }
    var prefix: Int { self == .tank ? 2 : 0 }
    var suffix: Int { self == .tank ? 0 : (self == .pocket ? 10 : 8) }
    var size: Int { prefix + count * stride + suffix }
    var named: Bool { self == .pro || self == .mk20 || self == .mk300 }
    var confidence: String {
        self == .pocket ? "Candidate record geometry; fields unverified" : "Observed factory record geometry; fields and device compatibility unverified"
    }
}

struct SoundPresetRow: Identifiable {
    let index: Int
    let offset: Int
    let candidateName: String?
    var id: Int { index }
}

struct SoundBankMarker: Identifiable {
    let offset: Int
    let kind: String
    let candidateName: String?
    var id: Int { offset }
}

enum SoundLibrary {
    static let maxBytes = 16 * 1024 * 1024

    static func asciiName(_ bytes: ArraySlice<UInt8>) -> String? {
        let field = bytes.prefix { $0 != 0 }
        guard !field.isEmpty, field.allSatisfy({ (32...126).contains($0) }) else { return nil }
        let name = String(decoding: field, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    static func presets(_ data: Data, format: SoundPresetFormat) throws -> [SoundPresetRow] {
        let b = [UInt8](data)
        guard b.count == format.size else { throw SoundLibraryError.invalid("Unexpected length for selected format") }
        if format == .tank {
            guard b.prefix(2).elementsEqual([0xA5, 0x5A]) else { throw SoundLibraryError.invalid("Missing A5 5A header") }
        } else {
            let at = format.count * format.stride
            guard b[at..<at+8].elementsEqual("PATCHEND".utf8) else { throw SoundLibraryError.invalid("Missing PATCHEND trailer") }
        }
        return (0..<format.count).map { i in
            let at = format.prefix + i * format.stride
            return SoundPresetRow(index: i, offset: at, candidateName: format.named ? asciiName(b[at..<at+20]) : nil)
        }
    }

    static func markers(_ data: Data) throws -> [SoundBankMarker] {
        guard (4...maxBytes).contains(data.count) else { throw SoundLibraryError.invalid("Bank outside inspection size limit") }
        let b = [UInt8](data)
        let tags = ["AM2", "AM3", "AM4", "CAB"]
        return stride(from: 0, to: b.count - 3, by: 4096).compactMap { at in
            guard b[at+3] == 0, let tag = tags.first(where: { b[at..<at+3].elementsEqual($0.utf8) }) else { return nil }
            let end = min(at+20, b.count)
            return SoundBankMarker(offset: at, kind: tag, candidateName: asciiName(b[at+4..<end]))
        }
    }

    static func differingBytes(_ a: Data, _ b: Data) throws -> Int {
        guard a.count == b.count, a.count <= maxBytes else { throw SoundLibraryError.invalid("Compare only equal-sized bounded files") }
        return zip(a,b).reduce(0) { $0 + ($1.0 == $1.1 ? 0 : 1) }
    }
}

enum URM1000MIDI {
    static let controls: [(Int,String)] = [
        (0,"Bank select"),(10,"WAH"),(11,"FX"),(12,"Gate"),(13,"Distortion"),(14,"Amp"),(15,"Cab"),(16,"EQ"),(17,"Mod"),(18,"Delay"),(19,"Reverb"),(20,"Volume switch"),
        (21,"Looper"),(22,"Drum"),(23,"Drum BPM sync"),(24,"Drum BPM to looper"),(25,"Tuner"),(26,"Preset list"),(32,"Looper stop"),(33,"Looper once"),(34,"Auto rec once"),(35,"Auto rec hold"),(36,"Head/tail"),(37,"Drum sync 1"),(39,"Drum sync 2"),(41,"Pedal 1"),(42,"Pedal 2"),(46,"Knob 1"),(47,"Knob 2"),(48,"Knob 3"),(49,"Master")
    ]

    // Channel uses conventional human numbering 1...16. Address range is not slot count.
    static func program(channel: Int, address: Int) throws -> [[UInt8]] {
        guard (1...16).contains(channel), (0...255).contains(address) else { throw SoundLibraryError.invalid("Invalid channel or preset address") }
        return [[UInt8(0xB0+channel-1),0,address >= 128 ? 127 : 0],[UInt8(0xC0+channel-1),UInt8(address%128)]]
    }

    static func control(channel: Int, cc: Int, value: Int) throws -> [UInt8] {
        guard (1...16).contains(channel), (0...127).contains(value), controls.contains(where: { $0.0 == cc }) else { throw SoundLibraryError.invalid("Undocumented CC or invalid MIDI value") }
        return [UInt8(0xB0+channel-1),UInt8(cc),UInt8(value)]
    }

    static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }
}
