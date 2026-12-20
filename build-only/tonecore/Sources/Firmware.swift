import Foundation
import CryptoKit

enum Pedal: UInt16, CaseIterable, Identifiable, Codable {
    case velrix = 1, aether, corven, zenith
    var id: UInt16 { rawValue }
    var name: String {
        switch self { case .velrix: return "VELRIX"; case .aether: return "AETHER"; case .corven: return "CORVEN"; case .zenith: return "ZENITH" }
    }
}
// Host-code and authenticated application evidence, not live device authentication.
enum PD200USBProfile {
    static func classify(vendor: UInt16, product: UInt16) -> String? {
        if vendor == 0x2e3c, product > 0x5754, product <= 0x5758,
           let model = Pedal(rawValue: product - 0x5754) {
            return model.name + " runtime candidate"
        }
        if (vendor == 0x2e3c && [0x5751,0x5752,0x3522,0x3526].contains(product))
            || (vendor == 0x3e3c && product == 0x3731) {
            return "ToneCommand DFU candidate (model unknown)"
        }
        return nil
    }
}
enum ToneError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case let .invalid(s) = self { return s }; return "Invalid data" }
}
func hex(_ n: UInt32) -> String { String(format: "0x%08X", n) }
func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
func bytes(_ hex: String) -> Data {
    var result = Data(); var i = hex.startIndex
    while i < hex.endIndex {
        let j = hex.index(i, offsetBy: 2)
        result.append(UInt8(hex[i..<j], radix: 16)!)
        i = j
    }
    return result
}
func le32(_ data: Data, _ i: Int) -> UInt32 {
    UInt32(data[i]) | UInt32(data[i+1]) << 8 | UInt32(data[i+2]) << 16 | UInt32(data[i+3]) << 24
}
func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xffffffff
    for b in data {
        crc ^= UInt32(b)
        for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) != 0 ? 0xedb88320 : 0) }
    }
    return ~crc
}
let flashBase: UInt32 = 0x08000000
let appBase: UInt32 = 0x0800C000
let nominalFlash = 1024 * 1024
let appOffset = Int(appBase - flashBase)
// Specific to the observed ToneCommand 1.3.8 four-pedal host admission path.
// Not a claim about physical flash capacity, bootloader limits, or partition sizes.
let observedHostPayloadLimit = 119 * 4096
let dfuEntryMarker = bytes("f07d44465501f7")
func dfuEntryOffsets(_ image: Data) -> [String] {
    var offsets: [String] = []
    var start = image.startIndex
    while start < image.endIndex,
          let range = image.range(of: dfuEntryMarker, in: start..<image.endIndex) {
        offsets.append(hex(appBase + UInt32(range.lowerBound - image.startIndex)))
        start = range.upperBound
    }
    return offsets
}
struct FirmwareInfo: Codable, Equatable {
    let model: String, version: String, file: String
    let modelID: UInt16
    let flags: UInt8
    let revision: UInt32
    let packageBytes: Int, payloadBytes: Int
    let packageSHA256: String, payloadSHA256: String
    let loadAddress: String, initialSP: String, resetVector: String, plaintextCRC32: String
    let stackMinimumKiB: Int
    let signatureVerified: Bool, crcVerified: Bool
    let observedHostPayloadLimitBytes: Int
    let withinObservedHostPayloadLimit: Bool
    let dfuEntryMarkerAddresses: [String]
}
struct Firmware: Identifiable {
    let info: FirmwareInfo
    let signed: Data
    let payload: Data
    var id: String { info.packageSHA256 }
    var pedal: Pedal { Pedal(rawValue: info.modelID)! }
    // Publisher's PUBLIC verification key, extracted from pinned ToneCommand 1.3.8.
    static let publicKey = bytes("e672050bbb537ca3f6992ddea28b3d61b7445809790c4c270292294375216763")
    // Published re-nanocore firmware-decoding.txt stream key, NOT signing material.
    static let streamKey = bytes("125a6c3e9bc107a4d2ff348955aae119c7425d2b800f6397182c4e713bd5e8f0")
    static func parse(url: URL) throws -> Firmware {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
        guard size >= 105, size <= nominalFlash + 128 else { throw ToneError.invalid("Unsupported package size.") }
        return try parse(Data(contentsOf: url), filename: url.lastPathComponent)
    }
    static func parse(_ raw: Data, filename: String) throws -> Firmware {
        try parseVerified(raw, filename:filename, verificationKey:publicKey)
    }
    #if TONECORE_TESTING
    static func parseSynthetic(_ raw: Data, verificationKey: Data) throws -> Firmware {
        try parseVerified(raw,filename:"synthetic.fmu",verificationKey:verificationKey)
    }
    #endif
    private static func parseVerified(_ raw: Data, filename: String, verificationKey: Data) throws -> Firmware {
        let b = Data(raw)
        guard b.count >= 105, b.count <= nominalFlash + 128, b.prefix(4) == Data("LUM0".utf8), b[4] == 2 else { throw ToneError.invalid("Not a supported PD200 LUM0 v2 package.") }
        guard b[5] == 1 || b[5] == 3 else { throw ToneError.invalid("Unrecognized package flags.") }
        let modelID = UInt16(b[6]) | (UInt16(b[7]) << 8)
        guard let model = Pedal(rawValue: modelID) else { throw ToneError.invalid("Only VELRIX, AETHER, CORVEN and ZENITH are supported.") }
        let address = le32(b, 8), count = Int(le32(b, 12)), rev = le32(b, 16)
        let versionCount = Int(b[36]), start = 37 + versionCount
        guard address == appBase, count >= 8, count <= nominalFlash - appOffset, versionCount > 0, versionCount <= 32, start + count + 68 == b.count else { throw ToneError.invalid("Invalid load address, length or version field.") }
        let end = start + count
        guard let version = String(data: b.subdata(in: 37..<start), encoding: .utf8), version.utf8.allSatisfy({ (32...126).contains($0) }) else { throw ToneError.invalid("Invalid version string.") }
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: verificationKey)
        guard key.isValidSignature(Data(b.suffix(64)), for: Data(b.dropLast(64))) else { throw ToneError.invalid("Ed25519 publisher signature is invalid; package rejected.") }
        let nonce = b.subdata(in: 20..<36)
        var decoded = Data(capacity: count)
        for offset in stride(from: 0, to: count, by: 32) {
            var ctr = UInt64(offset / 32).littleEndian
            var material = streamKey; material.append(nonce)
            withUnsafeBytes(of: &ctr) { material.append(contentsOf: $0) }
            let stream = Array(SHA256.hash(data: material))
            for j in 0..<min(32, count-offset) { decoded.append(b[start+offset+j] ^ stream[j]) }
        }
        let crc = crc32(decoded)
        guard crc == le32(b, end) else { throw ToneError.invalid("Decoded plaintext CRC32 mismatch.") }
        let sp = le32(decoded, 0), reset = le32(decoded, 4)
        guard sp > 0x20000000, sp <= 0x20080000, sp % 4 == 0, (reset & 1) == 1, (reset & ~UInt32(1)) >= appBase, UInt64(reset & ~UInt32(1)) < UInt64(appBase) + UInt64(count) else { throw ToneError.invalid("Unexpected Cortex-M vector table.") }
        let minRAM = max(128, ((Int(sp - 0x20000000) + 65535) / 65536) * 64)
        let info = FirmwareInfo(model: model.name, version: version, file: filename, modelID: modelID, flags: b[5], revision: rev,
          packageBytes: b.count, payloadBytes: count, packageSHA256: sha256(b), payloadSHA256: sha256(decoded),
          loadAddress: hex(address), initialSP: hex(sp), resetVector: hex(reset), plaintextCRC32: hex(crc), stackMinimumKiB: minRAM,
          signatureVerified: true, crcVerified: true,
          observedHostPayloadLimitBytes: observedHostPayloadLimit,
          withinObservedHostPayloadLimit: count <= observedHostPayloadLimit,
          dfuEntryMarkerAddresses: dfuEntryOffsets(decoded))
        return Firmware(info: info, signed: b, payload: decoded)
    }
}
struct BackupReport: Codable {
    let firstHash: String, secondHash: String
    let byteCount: Int
    let equal, expectedSize, nonblank: Bool
    let bootVector, applicationVector: String
    let applicationMatchesSelectedPackage: Bool?
    var matchingCapture: Bool { equal && expectedSize && nonblank }
    static func compare(_ first: Data, _ second: Data, expected: Int, firmware: Firmware?) -> BackupReport {
        let sizeOK = first.count == expected && second.count == expected
        let nonblank = first.contains { $0 != 0 } && first.contains { $0 != 0xff }
        let boot = first.count >= 8 ? hex(le32(first,4)) : "Unavailable"
        let app = first.count >= appOffset+8 ? hex(le32(first,appOffset+4)) : "Unavailable"
        let matched: Bool? = firmware.map { f in
            first.count >= appOffset + f.payload.count && first.subdata(in: appOffset..<(appOffset + f.payload.count)) == f.payload
        }
        return BackupReport(firstHash: sha256(first), secondHash: sha256(second), byteCount: first.count, equal: first == second, expectedSize: sizeOK, nonblank: nonblank, bootVector: boot, applicationVector: app, applicationMatchesSelectedPackage: matched)
    }
}
struct Check: Codable, Identifiable {
    var id: String { title }
    let title: String, state: String, detail: String
}
struct Preflight: Encodable {
    let target: String
    let candidate: FirmwareInfo?
    let reportedFlashKiB: Int?
    let reportedSRAMKiB: Int?
    let backup: BackupReport?
    let checks: [Check]
    let hardwareWriteEnabled = false
    init(target: Pedal, candidate: Firmware?, flash: Int?, sram: Int?, backup: BackupReport?) {
        self.target = target.name; self.candidate = candidate?.info; reportedFlashKiB = flash; reportedSRAMKiB = sram; self.backup = backup
        var c: [Check] = []
        func add(_ t: String, _ s: String, _ d: String) { c.append(Check(title:t,state:s,detail:d)) }
        if let f = candidate {
            add("Signed package", "PASS", "Ed25519, decoded CRC32 and vector table verified.")
            add("Observed host payload limit", f.info.withinObservedHostPayloadLimit ? "PASS" : "BLOCK",
                "ToneCommand 1.3.8 four-model host path: maximum 487,424 bytes (476 KiB). Not physical flash capacity.")
            add("Model match", f.pedal == target ? "PASS" : "BLOCK", f.pedal == target ? "Same model (manually selected target)." : "Cross-model signed target: " + f.pedal.name + ". Model field is authenticated; no override.")
            if let flash = flash {
                add("Flash extent", appOffset+f.payload.count <= flash*1024 ? "PASS" : "BLOCK", "Checks application extent only; persistent storage layout remains unverified.")
            } else { add("Flash extent","UNKNOWN","Obtain F_SIZE from the actual MCU.") }
            if let sram = sram {
                add("SRAM lower bound", sram >= f.info.stackMinimumKiB ? "PASS" : "BLOCK", "Initial stack implies at least \(f.info.stackMinimumKiB) KiB; not a full memory requirement analysis.")
            } else { add("SRAM lower bound","UNKNOWN","Read EOPB0 from the actual MCU.") }
        } else { add("Signed package","BLOCK","Import a verified FMU.") }
        add("Backup comparison", backup?.matchingCapture == true ? "REVIEW" : "BLOCK", backup?.matchingCapture == true ? "Two files match; same-unit capture provenance and restore remain unverified." : "Obtain two independent complete reads and option-byte evidence.")
        add("Device identity","UNKNOWN","Manual target is not a live authenticated identity.")
        add("Transport and recovery","BLOCK","PD200 bootloader transfer, memory map and independent recovery are not validated.")
        checks = c
    }
}
func pretty<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]; return try encoder.encode(value)
}
