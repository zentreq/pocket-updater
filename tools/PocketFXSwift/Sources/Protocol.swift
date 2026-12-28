// SPDX-License-Identifier: GPL-3.0-only
// Swift port of Pocket AMP Tools v0.9.0 by vitoramaral10 and contributors.
// https://github.com/vitoramaral10/pocket-amp-tools/blob/v0.9.0/lib/src/ota_protocol.dart
// https://github.com/vitoramaral10/pocket-amp-tools/blob/v0.9.0/lib/src/firmware_package.dart
import Foundation

struct FXError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
struct OTAFrame: Equatable { let command: UInt8; let payload: [UInt8] }
enum OTA {
    static let identity: UInt8 = 0x11
    static let data: UInt8 = 0x30
    static let arm: [UInt8] = [0xf0,0x22,0x24,0x35,0x7f,0xf7]
    static let loaderEnd = 0xe0000000
    static let flashEnd = 0xf0000000
    static func pack(_ raw: [UInt8]) -> [UInt8] {
        var out = [UInt8](), n = 0, acc = 0
        for b in raw { acc |= Int(b) << n; n += 8; while n >= 7 { out.append(UInt8(acc & 127)); acc >>= 7; n -= 7 } }
        if n > 0 { out.append(UInt8(acc & 127)) }; return out
    }
    static func frame(_ cmd: UInt8, _ payload: [UInt8] = []) -> [UInt8] {
        precondition(payload.count <= 520)
        let check = UInt8(truncatingIfNeeded: ~payload.reduce(0) { $0 + Int($1) })
        let header: [UInt8] = [0,0x59,cmd,UInt8(truncatingIfNeeded: payload.count),UInt8(payload.count >> 8),0]
        return [0xf0] + pack(header + payload + [check]) + [0xf7]
    }
    static func parse(_ bytes: [UInt8]) -> OTAFrame? {
        guard (10...1190).contains(bytes.count), bytes.first == 0xf0, bytes.last == 0xf7 else { return nil }
        var raw = [UInt8](), n = 0, acc = 0
        for b in bytes.dropFirst().dropLast() {
            guard b < 128 else { return nil }; acc |= Int(b) << n; n += 7
            if n >= 8 { raw.append(UInt8(acc & 255)); acc >>= 8; n -= 8 }
        }
        guard n < 7, acc == 0, raw.count >= 7, raw[0] == 0, raw[1] == 0x59,
              le(raw,3,3) == raw.count-7, raw.dropFirst(6).reduce(0, { $0 + Int($1) }) & 255 == 255 else { return nil }
        // Only a bounded SINCO read reply may exceed the original OTA frame limit.
        // Outgoing OTA requests/replies retain their existing 520-byte payload cap.
        if bytes.count > 608 {
            guard raw[2] == 0x23, (16...1039).contains(raw.count),
                  (1...1024).contains(le(raw,11,3)), le(raw,11,3) == raw.count-15 else { return nil }
        }
        return OTAFrame(command: raw[2], payload: Array(raw[6..<(raw.count-1)]))
    }
    static func le(_ b: [UInt8], _ at: Int, _ count: Int) -> Int { (0..<count).reduce(0) { $0 | (Int(b[at+$1]) << (8*$1)) } }
    static func asciiZ(_ b: [UInt8]) -> String { String(bytes:b.prefix(while:{$0 != 0}),encoding:.ascii) ?? "" }
    static func hex(_ b: [UInt8]) -> String { b.map { String(format:"%02x",$0) }.joined(separator:" ") }
    static func family(_ id: String) -> String {
        let s = id.hasPrefix("ota-") ? String(id.dropFirst(4)) : id
        return s.lastIndex(of:"_").map { String(s[..<$0]) } ?? s
    }
    static func allowed(_ id: String) -> Bool {
        let s = id.hasPrefix("ota-") ? String(id.dropFirst(4)) : id
        // Deliberately limited to the captured Fame version and official Pocket AMP versions.
        if s == "URM Tour FX_007" { return true }
        return s.range(of:"^Pocket AMP_[0-9]{3}$",options:.regularExpression) != nil
    }
    // Separate profile: never broaden OTA.allowed (AMP ROM helper authorization).
    // 4C4A:C755 and the MIDI name FM-1 are shared with unrelated hardware.
    // Model admission depends on the returned SINCO identity, not descriptors.
    static func galaxiaStock(_ id:String) -> Bool {
        id.range(of:"^(Galaxia|ELEMENTAL PRO)_(001|002|003|004)$",options:.regularExpression) != nil
    }
    static func galaxiaSDK(_ id:String) -> Bool {
        id.range(of:"^SDK-Galaxia_[0-9]{1,8}$",options:.regularExpression) != nil
    }
    static func galaxiaNormal(_ id:String) -> Bool { galaxiaStock(id) || galaxiaSDK(id) }
    static func galaxiaLoader(_ id:String,product:String) -> Bool {
        if galaxiaSDK(product) {
            // The stock Galaxia bootloader retains its stock identity after
            // the SDK loader handoff. Accept only the observed Galaxia OTA
            // identity, never an arbitrary device or opposite-model loader.
            return id == "ota-SDK-Galaxia_900" || id == "ota-Galaxia_002"
        }
        // Blank vendor identity is allowed only in a location-bound handoff,
        // never as a standalone detected device or a resume target.
        return id == "ota-(unnamed)_0" || (id.hasPrefix("ota-") && family(id) == family(product) &&
            id.range(of:"^(ota-Galaxia|ota-ELEMENTAL PRO)_[0-9]{1,3}$",options:.regularExpression) != nil)
    }
    static func fm1Normal(_ id:String) -> Bool {
        id == "FM-1_015" || id == "FM-1_016" || id.range(of:"^FM-1_9([0-9]{2}|[0-9]{7})$",options:.regularExpression) != nil
    }
    static func fm1(_ id:String) -> Bool { fm1Normal(id) || id == "ota-FM-1_900" }
    static func fm1Custom(_ id:String) -> Bool {
        id.range(of:"^FM-1_9([0-9]{2}|[0-9]{7})$",options:.regularExpression) != nil
    }
    static func custom(_ id: String) -> Bool {
        id.range(of:"^Pocket AMP_8[0-9]{2}$",options:.regularExpression) != nil
    }
    static func pendel(_ id: String) -> Bool {
        id.range(of:"^Pocket AMP_9[0-9]{2}$",options:.regularExpression) != nil
    }
    static func version(_ id: String) -> String {
        guard let suffix = id.split(separator:"_").last, suffix.count == 3, suffix.allSatisfy({$0.isNumber}) else { return "Unknown" }
        return String(suffix.prefix(1)) + "." + String(suffix.dropFirst())
    }
    // Returns a response only for a valid request in the expected phase.
    static func response(_ m: OTAFrame, image: [UInt8], finish: Int) throws -> (bytes: [UInt8], range: Range<Int>?, finished: Bool)? {
        guard m.command == data, m.payload.count == 8 else { return nil }
        let a = le(m.payload,1,4), n = le(m.payload,5,3)
        guard (1...512).contains(n) else { throw FXError("Invalid request size: \(n).") }
        if a == loaderEnd || a == flashEnd {
            guard a == finish, n == 8 else { throw FXError("Unexpected end of update phase.") }
            return (frame(data,m.payload + Array("success".utf8) + [0]),nil,true)
        }
        guard a <= image.count, n <= image.count-a else { throw FXError("Device requested data outside the firmware package.") }
        return (frame(data,m.payload + Array(image[a..<a+n])),a..<a+n,false)
    }
}
struct SysExSplitter {
    private var buffer: [UInt8]? = nil
    mutating func feed(_ chunk: [UInt8]) -> [[UInt8]] {
        var out = [[UInt8]]()
        for b in chunk {
            if b == 0xf0 { buffer = [b] }
            else if buffer != nil {
                if b >= 0xf8 { continue }
                buffer!.append(b)
                if b == 0xf7 { out.append(buffer!); buffer = nil }
                else if b > 127 || buffer!.count > 4096 { buffer = nil }
            }
        }; return out
    }
}
struct FirmwarePackage {
    // Release v1.1.0 upstream SHA256SUMS + GitHub release asset digest.
    // The full-file hash binds the loader as well as flash data.
    // Exact verified target artifact from run 46887011080. No name-only trust.
    static let beta1SHA = "6a86d2d5d1f9222e4cec98cc57976f73f5c5434de093af91a8815ad6437849fb"
    static let betaHashes: [String:String] = [
        "Pocket AMP_801":beta1SHA,
        "Pocket AMP_802":"ff439097a5f506d9e85f5f98dd43569ed7de617e26304515822a50df8430ceae",
        "Pocket AMP_803":"eb76e065658d219188992a7318fda9cb04238d74a1d0a6c1cdc2ba1861783447",
        "Pocket AMP_804":"b425f456167b9d695b9fb298a6fcbacff5dee518b6d1f5576860e02626b757a5",
        "Pocket AMP_805":"2dd990883a7637b4af1d7255baf83b4ef2e0e0a319d696137eec9778cfe69396",
        "Pocket AMP_806":"9dd1c51698125a8863599b8407ba3c9ed909cbe7fbbe816f91b1886302bcc60a",
        "Pocket AMP_807":"96884652450f6cf07988b3a621d6e0cb5e3612fa451edd795c2859ea87d5ea73"
    ]
    static let pendelLoaderSHA = "f0cbc3419ef130a2ce21be60b34338cf68722f5117c92d9574fe6c43beea0d32"
    static let pendel911SHA = "4a0ee7b09b34dc39f7320b1322d705a9e75ddf5b207fc82705fc295d35654323"
    static let fm1LoaderSHA = "3dcbefa7d80ba143dce55ed44e899154b003e9ea8ff0ca4c4eabc07b9d2e0273"
    // FOMAJAM v0.1.12 FM-1 release: same Felucca app/protected-region geometry,
    // separately reviewed loader source and exact wrapped-loader bytes.
    static let fomajamLoaderSHA = "b15827b932ca603e5454ac0abeef7852b2fe483a4de1e508f8cdce434849a862"
    static let fm1Loaders = [fm1LoaderSHA:7130, fomajamLoaderSHA:6976]
    static let fm1USB1SHA = "13d8834067ad66116aa684a2fd2b9ccda63f8b89988eac7f76ba52261de4c19e"
    static let fm1USB2SHA = "840f1d789c463fc26fa1abb4a7e0cdcd9c6d7b2454728b1840ea5777cebaaa6b"
    static let fm1Pins: [String:String] = [
        fm1USB1SHA:"FM-1_97010201", fm1USB2SHA:"FM-1_97010201"
    ]
    // Official stock recovery digests from PlayLoop's pinned tools/fm1_install.py.
    static let fm1Stock: [String:String] = [
        "db1642b2b6fa5c2cccb11ffd13878068bb28601678d3644049f99dc40e7edb8a":"FM-1_015",
        "d017fb65e70aca97ee29d944470c3515a74581df5c0576bf70de917c7b2b61d5":"FM-1_016"
    ]
    // Upstream GalaxiaSDK installer metadata (gh-pages) and actual loader bytes;
    // stock digests independently matched against the vendor V04 packages.
    static let galaxiaStockPins: [String:String] = [
        "b26f4e5807d18e46bcb08924249d8490ebca135e370afcbc0dca47ca975a0f77":"Galaxia_004",
        "0642a11425d269b2663e0f3bc695d33773b4f20677bcdd62a474c1b1fd751c14":"ELEMENTAL PRO_004"
    ]
    static let galaxiaSDKPins: Set<String> = [
        "de31580dad0dd51557cd2ef06fe322db33d6e898bdf32f07aede52b9a7c3f4b9",
        "1b4170e076e4ed986a7303fae2326772d2a13aa4269f638e83a258e0baf2a681"
    ]
    static let galaxiaSDKLoader = "9b1133a76a3ff4052184fcb71e6866304bb158ad24abdb0799d768b44c233c34"
    static let galaxiaStockLoader = "9c62bbdfd55f6527a3cffe43abc16c621d0900a8ff47685240abb1ee596eb66e"
    private(set) var galaxiaLayout = false
    private(set) var galaxiaApproved = false
    private(set) var experimentalUserAuthorized = false
    var experimentalGalaxia: Bool { isGalaxia && experimentalUserAuthorized }
    func authorizingExperimental(expectedSHA:String) throws -> FirmwarePackage {
        guard expectedSHA == sha,expectedSHA.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else {
            throw FXError("Experimental approval requires an exact SHA-256 and a structurally valid FWSC.")
        }
        var copy=self;copy.experimentalUserAuthorized=true;return copy
    }
    var isGalaxia: Bool { OTA.galaxiaNormal(product) }
    var galaxiaCandidate: Bool { OTA.galaxiaSDK(product) && galaxiaLayout && loaderHash == Self.galaxiaSDKLoader }
    var galaxiaPinned: Bool {
        galaxiaLayout && ((galaxiaCandidate && Self.galaxiaSDKPins.contains(sha)) ||
            (Self.galaxiaStockPins[sha] == product && loaderHash == Self.galaxiaStockLoader))
    }
    static let officialSHA = "9584e81da98215e8e70ddffc28311423ceaa1a5a8a12a478dc68f4679e10902b"
    static let loaderSHA = "ef1f2db89b011fa53e71df363f0122de0ea896618c53fb53e8da676322004541"
    let product: String, image: [UInt8], sha: String, loaderHash: String
    private(set) var customLayout = false
    private var flashEntry: [UInt8] = []
    // ROM does not execute the FWSC's updater loader or write its boot head.
    // This adapter accepts only the known WL82 stereo app-area geometry.
    func stereoROMApplication(hash:([UInt8])->String) throws -> Data {
        guard experimentalUserAuthorized,flashEntry.count>=0x7c000 else {
            throw FXError("WL82 stereo ROM needs an authorized FWSC containing the complete app area.")
        }
        let area=try Self.galaxiaApp(flashEntry,hash:hash)
        guard area.cfgHash==Self.galaxiaCfgSHA,area.end<=0x7c000,
              flashEntry[0x7c000...].allSatisfy({$0==0xff}) else {
            throw FXError("FWSC cannot be mapped to the supported WL82 stereo app geometry.")
        }
        return Data(flashEntry[0x4000..<0x7c000])
    }
    private(set) var fm1Layout = false
    private(set) var fm1Approved = false
    var isFM1: Bool { OTA.fm1Custom(product) }
    var fm1Pinned: Bool { isFM1 && fm1Layout && loaderHash == Self.fm1LoaderSHA && Self.fm1Pins[sha] == product }
    var fm1Candidate: Bool { isFM1 && fm1Layout && Self.fm1Loaders[loaderHash] != nil }
    init(product:String,image:[UInt8],sha:String,loaderHash:String) {
        self.product=product;self.image=image;self.sha=sha;self.loaderHash=loaderHash
    }
    private(set) var customApproved = false
    var customCandidate: Bool { OTA.custom(product) && customLayout }
    var pendelRollback: Bool { product == "Pocket AMP_911" && sha == Self.pendel911SHA && customLayout }
    var pinnedBeta: Bool { Self.betaHashes[product] == sha && loaderHash == Self.pendelLoaderSHA && customLayout }
    var usesPendelLoader: Bool { customApproved || pendelRollback || pinnedBeta }
    func acceptsBackup(identity: String, size: Int, for device: String) -> Bool {
        guard !isFM1, !isGalaxia, permits(device) else { return false }
        if usesPendelLoader {
            guard size == 1048576 else { return false }
            if OTA.custom(device) || OTA.pendel(device) || (pendelRollback && device == "ota-Pocket AMP_900") {
                return OTA.custom(identity) || OTA.pendel(identity)
            }
            return identity == device && !device.hasPrefix("ota-")
        }
        // Keep the existing official package recovery/identity rule.
        return identity == (device.hasPrefix("ota-") ? String(device.dropFirst(4)) : device)
    }
    func approvingCustom(expectedSHA: String) throws -> FirmwarePackage {
        if isGalaxia {
            guard galaxiaCandidate, expectedSHA == sha,
                  expectedSHA.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else {
                throw FXError("Galaxia SDK requires the reviewed loader, app layout and full local SHA-256.")
            }
            var copy=self;copy.galaxiaApproved=true;return copy
        }
        if isFM1 {
            guard fm1Candidate, expectedSHA == sha, expectedSHA.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else {
                throw FXError("FM-1 layout, reviewed Felucca loader or local checksum does not match.")
            }
            var copy=self;copy.fm1Approved=true;return copy
        }
        guard customCandidate, loaderHash == Self.pendelLoaderSHA, (Self.betaHashes[product] == nil || pinnedBeta), expectedSHA.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
              expectedSHA == sha else { throw FXError("Custom build checksum or package layout does not match.") }
        var copy = self; copy.customApproved = true; return copy
    }
    func permits(_ identity: String) -> Bool {
        // Experimental authorization bypasses product/identity admission only.
        // The selected transport still has to exchange its real protocol.
        if experimentalUserAuthorized {return trusted && !identity.isEmpty}
        // USB1 and USB2 have the same reported ID. Same-ID installs are permitted
        // only for the separate reviewed FM-1 profile; restart ID cannot prove suffix.
        if isGalaxia {
            guard trusted, OTA.galaxiaNormal(identity) else {return false}
            if experimentalGalaxia {return true}
            // Cross-model stock firmware remains gated by native backup and
            // explicit two-click consent in the stereo update UI.
            return OTA.galaxiaSDK(product) || OTA.galaxiaSDK(identity) || OTA.galaxiaStock(product)
        }
        if isFM1 { return trusted && OTA.fm1(identity) }
        guard trusted, OTA.allowed(identity), identity != product else { return false }
        if pendelRollback {
            return OTA.custom(identity) || identity == "ota-Pocket AMP_900"
        }
        if customApproved || pinnedBeta {
            // Initial beta only: supported live stock or Pendel identities, or our own
            // normal mode. Do not start a custom install from a foreign loader.
            return identity == "Pocket AMP_105" || OTA.custom(identity) || OTA.pendel(identity)
        }
        return true
    }
    static func crc(_ b: [UInt8]) -> Int {
        var c = 0
        for x in b { c ^= Int(x) << 8; for _ in 0..<8 { c = ((c << 1) ^ ((c & 0x8000) != 0 ? 0x1021 : 0)) & 0xffff } }; return c
    }
    static func decode(_ b: [UInt8]) -> [UInt8] {
        var k = 0xffff
        return b.map { v in let out = v ^ UInt8(k & 255); k = ((k << 1) ^ ((k & 0x8000) != 0 ? 0x1021 : 0)) & 0xffff; return out }
    }
    // SHA implementation is injected: CryptoKit on macOS, synthetic tests on Linux.
    static func parse(_ raw: [UInt8], sha256: ([UInt8]) -> String, experimentalGalaxia: Bool = false) throws -> FirmwarePackage {
        guard (1024...2097152).contains(raw.count) else { throw FXError("Invalid package size.") }
        let digest=sha256(raw)
        // The vendor Galaxia marker collides with the 0x7D terminator. Only
        // exact official whole-file hashes may override a product marker.
        let stockIdentity=galaxiaStockPins[digest]
        var img = [UInt8](), product = [UInt8](), ended = false
        for i in 0..<20 {
            img += raw[i*48..<i*48+47]; let marker = raw[i*48+47]
            if stockIdentity != nil { continue }
            if marker == 125 { ended = true } else {
                let c = (Int(marker)-i-1) & 255
                guard !ended, (32...126).contains(c) else { throw FXError("Invalid package product name.") }; product.append(UInt8(c))
            }
        }
        img += raw[960...]
        let h = decode(Array(img.prefix(64))), count = OTA.le(h,8,2)
        guard OTA.le(h,0,2) == crc(Array(h.dropFirst(2))), OTA.le(h,4,4) == img.count,
              OTA.asciiZ(Array(h[16..<32])) == "AC791N", (1...12).contains(count), 64+count*80 <= img.count else { throw FXError("Invalid header, chip or directory.") }
        let table = Array(img[64..<64+count*80])
        guard crc(table) == OTA.le(h,2,2) else { throw FXError("Invalid directory CRC.") }
        var flashSizes = [Int](), loaders = [[UInt8]](), ranges = [Range<Int>](), flash = [UInt8]()
        for i in 0..<count {
            let e = decode(Array(table[i*80..<i*80+80])), t = OTA.le(e,0,2), offset = OTA.le(e,8,4), size = OTA.le(e,12,4), flags = OTA.le(e,24,4)
            guard offset >= 64+count*80, offset <= img.count, size <= img.count-offset else { throw FXError("Entry outside firmware package.") }
            let range = offset..<offset+size
            guard !ranges.contains(where:{$0.overlaps(range)}) else { throw FXError("Overlapping firmware entries.") }
            ranges.append(range)
            let data = Array(img[range])
            if (t == 0 || t == 100) && flags != 0 { throw FXError("Unexpected encrypted flash or loader.") }
            if flags == 0 && crc(data) != OTA.le(e,4,2) { throw FXError("Firmware entry CRC mismatch.") }
            if t == 0 { flashSizes.append(size); flash = data }; if t == 100 { loaders.append(data) }
        }
        guard flashSizes.count == 1, (16384...1044480).contains(flashSizes[0]), flashSizes[0] % 4096 == 0,
              loaders.count == 1, (1..<32768).contains(loaders[0].count) else { throw FXError("Invalid flash or loader entry.") }
        var package = FirmwarePackage(product:stockIdentity ?? OTA.asciiZ(product),image:img,sha:digest,loaderHash:sha256(loaders[0]))
        package.flashEntry = flash
        let marker = Array("PENDEL-LOADER-01".utf8)
        let loader = loaders[0]
        let prefix = Array(loader.prefix(160))
        package.customLayout = count == 2 && flashSizes[0] == 0xA5000 &&
            loader.count >= 96 && loader.count <= 0x4e00 &&
            prefix.indices.contains(where:{ i in i+marker.count <= prefix.count && Array(prefix[i..<i+marker.count]) == marker })
        if package.isGalaxia && !experimentalGalaxia {
            if let stock=stockIdentity {
                guard count == 7, package.loaderHash == Self.galaxiaStockLoader,
                      loader.count == 19958, flash.count == (stock=="Galaxia_004" ? 0x42000 : 0x56000),
                      raw.count == (stock=="Galaxia_004" ? 294900 : 376820) else {
                    throw FXError("Reviewed stock stereo-pedal package layout differs.")
                }
            } else {
                guard package.galaxiaCandidateIdentity, count==2, flash.count==0x93000,
                      package.loaderHash==Self.galaxiaSDKLoader, loader.count==7544 else {
                    throw FXError("Unreviewed Galaxia SDK loader or flash layout.")
                }
                let area=try galaxiaApp(flash,hash:sha256)
                guard area.cfgHash==galaxiaCfgSHA, area.end<=0x7c000,
                      flash[0x7c000...].allSatisfy({$0==0xff}),
                      area.identity==package.product else {throw FXError("Galaxia SDK app, cfg or identity mismatch.")}
            }
            package.galaxiaLayout=true
        }
        if package.isFM1 && !experimentalGalaxia {
            guard count == 2, flash.count == 0x93000,
                  Self.fm1Loaders[package.loaderHash] == loader.count,
                  loader.indices.contains(where:{ i in
                      i+16 <= loader.count && Array(loader[i..<i+16]) == Array("FELUCCA-LOADER-1".utf8)
                  }) else { throw FXError("Unsupported FM-1 flash layout or loader (only reviewed Felucca loader).") }
            try checkFM1Area(flash)
            package.fm1Layout=true
        }
        if package.isGalaxia && experimentalGalaxia {package.galaxiaLayout=true}
        return package
    }
    private var galaxiaCandidateIdentity: Bool { OTA.galaxiaSDK(product) }
    static let galaxiaCfgSHA = "276579954f076886a6a7694f65dc71c034a63a2c204b76749065c0ac7b010d1b"
    // Structural verification of a WL82 JLFS app: no read/write USB operations.
    // The full-file loader pin, not the marker text, authorizes executable code.
    static func galaxiaApp(_ flash:[UInt8],hash:([UInt8])->String) throws -> (appHash:String,cfgHash:String,end:Int,identity:String?,stockIdentity:String?) {
        guard flash.count>=0x5000, try flashKey(flash)==0x980f else {throw FXError("Stereo pedal flash key or size mismatch.")}
        let base=0x4000
        var area=[UInt8]();area.reserveCapacity(flash.count-base)
        for i in stride(from:0,to:flash.count-base,by:32) {
            var k=0x980f^(i>>2)
            for x in flash[base+i..<base+min(i+32,flash.count-base)] {
                area.append(x^UInt8(k&255));k=((k<<1)^((k&0x8000) != 0 ? 0x1021 : 0))&65535
            }
        }
        func row(_ at:Int,_ name:String)throws->[UInt8] {
            let e=Array(area[at..<at+32])
            guard crc(Array(e.dropFirst(2)))==OTA.le(e,0,2),
                  OTA.asciiZ(Array(e[16..<32]))==name else {throw FXError("Invalid stereo-pedal JLFS directory: "+name)}
            return e
        }
        let h=try row(0,"app_area_head"), size=OTA.le(h,8,4)
        guard h[12]==0x83, OTA.le(h,4,4)==0x02000120, size>=0x120, size<=area.count,
              crc(Array(area[32..<size]))==OTA.le(h,2,2) else {throw FXError("Invalid stereo-pedal app area.")}
        func member(_ e:[UInt8],at:Int)throws->[UInt8] {
            let n=OTA.le(e,8,4)
            guard e[12]==0x82,OTA.le(e,4,4)==at,at>=0x120,at<=size,n>0,n<=size-at else {throw FXError("Invalid stereo-pedal app member extent.")}
            let bytes=Array(area[at..<at+n])
            guard crc(bytes)==OTA.le(e,2,2) else {throw FXError("Stereo-pedal app member CRC differs.")}
            return bytes
        }
        let app=try member(row(32,"app.bin"),at:0x120)
        let cfg=try member(row(64,"cfg_tool.bin"),at:0x120+app.count)
        guard 0x120+app.count+cfg.count==size else {throw FXError("Stereo-pedal app extent differs.")}
        // Identity comes from an exact NUL-terminated embedded SDK marker.
        let pattern=Array("SDK-Galaxia_".utf8)
        var ids=Set<String>()
        for i in app.indices where i+pattern.count<app.count && app[i]==pattern[0] {
            if Array(app[i..<i+pattern.count]) != pattern {continue}
            let start=i+pattern.count
            let digits=app[start..<min(start+9,app.count)].prefix(while:{(48...57).contains($0)})
            let end=start+digits.count
            if (1...8).contains(digits.count),end<app.count,app[end]==0 {ids.insert("SDK-Galaxia_"+String(decoding:digits,as:UTF8.self))}
        }
        let stockIDs=["Galaxia","ELEMENTAL PRO"].flatMap{model in
            (1...4).map{model+String(format:"_%03d",$0)}
        }.filter{Data(app).range(of:Data(Array($0.utf8)+[0])) != nil}
        return (hash(app),hash(cfg),base+size,ids.count==1 ? ids.first : nil,stockIDs.count==1 ? stockIDs.first : nil)
    }
    private static func checkFM1Area(_ flash:[UInt8]) throws {
        let base=0x4000
        guard flash.count==0x93000, try flashKey(flash)==0x980f else {
            throw FXError("FM-1 flash key or size mismatch.")
        }
        var a=[UInt8]();a.reserveCapacity(flash.count-base)
        for i in stride(from:0,to:flash.count-base,by:32) {
            var k=0x980f^(i>>2)
            for x in flash[base+i..<base+min(i+32,flash.count-base)] {
                a.append(x^UInt8(k&255));k=((k<<1)^((k&0x8000) != 0 ? 0x1021 : 0))&65535
            }
        }
        func row(_ at:Int,_ name:String) throws -> [UInt8] {
            guard at>=0,at<=a.count-32 else {throw FXError("FM-1 directory out of bounds.")}
            let e=Array(a[at..<at+32])
            guard crc(Array(e.dropFirst(2)))==OTA.le(e,0,2),
                  OTA.asciiZ(Array(e[16..<32]))==name else {throw FXError("Invalid FM-1 directory: "+name)}
            return e
        }
        func file(_ e:[UInt8],_ at:Int,_ n:Int) throws {
            guard e[12]==0x82,OTA.le(e,8,4)==n,n>0,at>=0,at<=a.count,n<=a.count-at,
                  crc(Array(a[at..<at+n]))==OTA.le(e,2,2) else {throw FXError("Invalid FM-1 file CRC or extent.")}
        }
        let h=try row(0,"app_area_head"), size=OTA.le(h,8,4)
        guard h[12]==0x83,OTA.le(h,4,4)==0x02000120,size>=0x120,size<=a.count,
              crc(Array(a[32..<size]))==OTA.le(h,2,2) else {throw FXError("Invalid FM-1 app area.")}
        let app=try row(32,"app.bin"), cfg=try row(64,"cfg_tool.bin")
        let appSize=0x8dfbc, cfgAt=0x120+appSize
        guard OTA.le(app,4,4)==0x120,OTA.le(cfg,4,4)==cfgAt,
              size==cfgAt+OTA.le(cfg,8,4) else {throw FXError("FM-1 app/cfg layout mismatch.")}
        try file(app,0x120,appSize);try file(cfg,cfgAt,size-cfgAt)
        for (off,name,addr,n,flags) in [(96,"VM",0x93000,0x56000,0x12),(128,"PRCT",0,0x93000,0x92),(160,"BTIF",0xe9000,0x1000,0x92),(192,"USR",0xea000,0x12000,0x92)] {
            let e=try row(off,name)
            guard Int(e[12])==flags,OTA.le(e,4,4)==addr,OTA.le(e,8,4)==n,
                  (OTA.le(e,14,2) != 0)==(name=="USR") else {throw FXError("FM-1 protected region mismatch.")}
        }
        let nested=try row(size,"cfg"), ns=OTA.le(nested,8,4)
        guard nested[12]==0x83,OTA.le(nested,4,4)==0x20,ns>=64,ns<=a.count-size,
              crc(Array(a[size+32..<size+ns]))==OTA.le(nested,2,2) else {throw FXError("Invalid FM-1 resource directory.")}
        let eq=try row(size+32,"eq_cfg_hw.bin")
        guard OTA.le(eq,4,4)==64,OTA.le(eq,8,4)==ns-64 else {throw FXError("FM-1 resource layout mismatch.")}
        try file(eq,size+64,ns-64)
    }
    // Read-only structural preflight for the known Pocket AMP app/VM layout. It
    // verifies the package against the backup's key, not a live-device serial.
    // Physical ownership is still an explicit operator confirmation.
    func validateRecoveryLayout(_ backup: [UInt8]) throws {
        guard usesPendelLoader, backup.count == 1048576, flashEntry.count == 0xA5000 else {
            throw FXError("Recovery preflight needs a 1 MiB same-unit backup and the known app-area package.")
        }
        let key = try Self.flashKey(backup)
        guard key == 0x980f, try Self.flashKey(flashEntry) == key else {
            throw FXError("Pocket AMP flash key mismatch.")
        }
        try Self.checkAppArea(backup,key:key)
        try Self.checkAppArea(flashEntry,key:key)
    }
    private static func flashKey(_ image: [UInt8]) throws -> Int {
        let header = decode(Array(image[0..<32]))
        guard crc(Array(header.dropFirst(2))) == OTA.le(header,0,2) else { throw FXError("Flash head CRC mismatch.") }
        var key: Int?, base: Int?, ended=false
        for off in stride(from:32,to:0x400,by:32) {
            let e=decode(Array(image[off..<off+32]))
            guard crc(Array(e.dropFirst(2))) == OTA.le(e,0,2) else { throw FXError("Flash directory CRC mismatch.") }
            let name=OTA.asciiZ(Array(e[16..<32])), address=OTA.le(e,4,4), size=OTA.le(e,8,4)
            if name == "isd_config.ini" {
                guard key == nil, address>=0x20, address<=0x4000-34, size>=34, size<=0x4000-address else { throw FXError("Invalid chip configuration bounds.") }
                let blob=Array(image[address..<address+34])
                guard crc(Array(blob.prefix(32)))==OTA.le(blob,32,2) else { throw FXError("Chip configuration CRC mismatch.") }
                let sum=blob.prefix(16).reduce(0){$0+Int($1)}&255
                let threshold=sum>=224 ? 170 : sum<=16 ? 85 : sum
                key=(0..<16).reduce(0){$0 | (Int(blob[16+$1]^blob[15-$1])<threshold ? 1<<$1 : 0)}
            }
            if name == "app_dir_head" && e[12]==0x81 {
                guard base == nil else { throw FXError("Duplicate app directory.") }; base=address
            }
            if OTA.le(e,14,2) != 0 { ended=true; break }
        }
        guard ended, base==0x4000, let key=key else { throw FXError("Unknown Pocket AMP flash layout.") }
        return key
    }
    private static func checkAppArea(_ image:[UInt8],key:Int) throws {
        let base=0x4000, end=0xA5000
        guard image.count>=end else { throw FXError("App area incomplete.") }
        func decipher(_ at:Int,_ count:Int)->[UInt8] {
            var out=[UInt8]();out.reserveCapacity(count)
            for i in stride(from:0,to:count,by:32) {
                var k=key^((at-base+i)>>2)
                for byte in image[at+i..<at+i+min(32,count-i)] {
                    out.append(byte^UInt8(k&255));k=((k<<1)^((k&0x8000) != 0 ? 0x1021 : 0))&65535
                }
            };return out
        }
        let h=decipher(base,32), size=OTA.le(h,8,4)
        guard crc(Array(h.dropFirst(2)))==OTA.le(h,0,2),
              OTA.asciiZ(Array(h[16..<32]))=="app_area_head", h[12]==0x83,
              OTA.le(h,4,4)==0x02000120, size>=0x120, size<=end-base else { throw FXError("Invalid app area header.") }
        let area=decipher(base,size)
        guard crc(Array(area.dropFirst(32)))==OTA.le(h,2,2) else { throw FXError("App area CRC mismatch.") }
        var app=false,vm=false,prct=false,btif=false,otp=false,usr=false,ended=false
        for at in stride(from:32,to:0x120,by:32) {
            let e=Array(area[at..<at+32]), name=OTA.asciiZ(Array(e[16..<32])),off=OTA.le(e,4,4),n=OTA.le(e,8,4)
            guard crc(Array(e.dropFirst(2)))==OTA.le(e,0,2) else { throw FXError("App directory CRC mismatch.") }
            switch name {
            case "app.bin":
                guard !app,e[12]==0x82,off==0x120,n==0xA0024,n<=size-off,
                      crc(Array(area[off..<off+n]))==OTA.le(e,2,2) else { throw FXError("Unexpected app slot or CRC.") }; app=true
            case "VM": vm=off==0xA5000 && n==0x18000
            case "PRCT": prct=off==0 && n==0xA5000
            case "BTIF": btif=off==0xBD000 && n==0x1000
            case "OTP": otp=off==0xBE000 && n==0x1000
            case "USR": usr=off==0xBF000 && n==0x40000
            default: break
            }
            if OTA.le(e,14,2) != 0 { ended=true;break }
        }
        guard ended,app,vm,prct,btif,otp,usr else { throw FXError("App or protected-region layout differs from Pendel Pocket AMP.") }
    }
    var trusted: Bool { if experimentalUserAuthorized {return true}; if isGalaxia {return experimentalGalaxia || galaxiaPinned || (galaxiaApproved && galaxiaCandidate)}; if isFM1 { return fm1Pinned || (fm1Approved && fm1Candidate) }; return (product == "Pocket AMP_105" && sha == Self.officialSHA && loaderHash == Self.loaderSHA) || (customApproved && customCandidate) || pendelRollback || pinnedBeta }
}


// A recovery FWSC is deliberately NOT a ROM backup. Its digest is checked again
// immediately before the update. Returning to official firmware uses the upstream
// FM-1 installer; this profile does not run the AMP backup helper or stock loader.
struct FM1Recovery: Equatable {
    let url:URL, sha:String, identity:String
    var stock:Bool { FirmwarePackage.fm1Stock[sha] == identity }
    static func verify(_ url:URL,hash:(Data)->String) throws -> FM1Recovery {
        guard url.pathExtension.lowercased()=="fwsc" else {throw FXError("Choose an extracted FM-1 recovery FWSC.")}
        let data=try FirmwareInput.bounded(url,maximum:2097152), sha=hash(data)
        guard let id=FirmwarePackage.fm1Stock[sha] ?? FirmwarePackage.fm1Pins[sha] else {
            throw FXError("Recovery must be an exact official FM-1 V15/V16 or reviewed PlayLoop USB1/USB2 FWSC.")
        }
        return FM1Recovery(url:url,sha:sha,identity:id)
    }
    func permits(_ package:FirmwarePackage,device:String)->Bool {
        guard package.isFM1,package.permits(device),sha != package.sha else {return false}
        if device=="FM-1_015" || device=="FM-1_016" {return stock && identity==device}
        if stock {return true}
        return FirmwarePackage.fm1Pins[sha]==identity && (identity==device || device=="ota-FM-1_900")
    }
}

// Verify bounded input bytes, never extract archive entries to disk.
struct FirmwareInput {
    let name: String
    let bytes: Data
    let checksums: [String]
    struct MissingChecksum: LocalizedError {
        var errorDescription:String? { "Paste the firmware's SHA-256 from its release page, then click Verify SHA-256." }
    }
    static func pastedDigest(_ text:String) throws -> String {
        var value=text.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        if value.hasPrefix("sha256:") {value=String(value.dropFirst(7)).trimmingCharacters(in:.whitespacesAndNewlines)}
        guard value.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else {
            throw FXError("Paste the full 64-character SHA-256, with or without the sha256: prefix. A shortened hash or commit ID cannot verify firmware.")
        }
        return value
    }
    static func bounded(_ u:URL, maximum:Int) throws -> Data {
        let v=try u.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard v.isRegularFile == true, v.isSymbolicLink != true, let size=v.fileSize, size>0, size<=maximum else {throw FXError("Invalid or oversized file: "+u.lastPathComponent)}
        let h=try FileHandle(forReadingFrom:u);defer {try? h.close()}
        let d=try h.read(upToCount:maximum+1) ?? Data()
        guard d.count==size else {throw FXError("File changed while being read.")}
        return d
    }
    static func digest(_ data:Data,name:String) throws -> String {
        guard let s=String(data:data,encoding:.utf8) else {throw FXError("Invalid checksum text.")}
        var values=[String]()
        for line in s.split(whereSeparator:{$0.isNewline}) {
            let parts=line.split(maxSplits:1,whereSeparator:{$0.isWhitespace})
            if parts.count==1 && s.trimmingCharacters(in:.whitespacesAndNewlines)==String(parts[0]) {values.append(String(parts[0]).lowercased())}
            else if parts.count==2 {
                let file=String(parts[1]).trimmingCharacters(in:.whitespaces)
                if file==name || file=="*"+name {values.append(String(parts[0]).lowercased())}
            }
        }
        guard values.count==1,let v=values.first,v.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else {throw FXError("Missing, ambiguous or malformed SHA-256 for "+name)}
        return v
    }
    static func unzip(_ args:[String],maximum:Int) throws -> Data {
        let p=Process(),pipe=Pipe()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/unzip");p.arguments=args
        p.standardOutput=pipe;p.standardError=FileHandle.nullDevice;p.standardInput=FileHandle.nullDevice
        try p.run()
        let h=pipe.fileHandleForReading;defer {try? h.close()}
        var d=Data()
        while d.count<=maximum {
            let chunk=try h.read(upToCount:min(65536,maximum+1-d.count)) ?? Data()
            if chunk.isEmpty {break};d.append(chunk)
        }
        if d.count>maximum {if p.isRunning {p.terminate()};try? h.close();p.waitUntilExit();throw FXError("Firmware archive entry exceeds allowed size.")}
        p.waitUntilExit()
        guard p.terminationStatus==0 else {throw FXError("Cannot read firmware archive.")}
        return d
    }
    static func open(_ url:URL) throws -> FirmwareInput {
        if url.pathExtension.lowercased()=="zip" {
            let archive=try bounded(url,maximum:16*1024*1024)
            let folder=FileManager.default.temporaryDirectory.appendingPathComponent("PocketFX-"+UUID().uuidString)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            defer {try? FileManager.default.removeItem(at:folder)}
            let snapshot=folder.appendingPathComponent("firmware.zip");try archive.write(to:snapshot)
            let listing=try unzip(["-Z1",snapshot.path],maximum:65536)
            guard let list=String(data:listing,encoding:.utf8) else {throw FXError("Invalid archive listing.")}
            let names=list.split(whereSeparator:{$0.isNewline}).map(String.init),files=names.filter{$0.lowercased().hasSuffix(".fwsc")}
            guard files.count==1,let name=files.first,name.range(of:"^[A-Za-z0-9][A-Za-z0-9._ -]*[.]fwsc$",options:.regularExpression) != nil,
                names.filter({$0=="SHA256SUMS"}).count<=1,names.filter({$0==name+".sha256"}).count<=1 else {throw FXError("Archive must contain one root-level FWSC and unambiguous checksums.")}
            var hashes=[String]()
            for n in ["SHA256SUMS",name+".sha256"] where names.contains(n) {
                hashes.append(try digest(unzip(["-p",snapshot.path,n],maximum:65536),name:name))
            }
            return FirmwareInput(name:name,bytes:try unzip(["-p",snapshot.path,name],maximum:2097152),checksums:hashes)
        }
        guard url.pathExtension.lowercased()=="fwsc" else {throw FXError("Choose an FWSC or firmware ZIP.")}
        var hashes=[String]();let fm=FileManager.default
        for u in [url.appendingPathExtension("sha256"),url.deletingLastPathComponent().appendingPathComponent("SHA256SUMS")] where fm.fileExists(atPath:u.path) {
            hashes.append(try digest(bounded(u,maximum:65536),name:url.lastPathComponent))
        }
        return FirmwareInput(name:url.lastPathComponent,bytes:try bounded(url,maximum:2097152),checksums:hashes)
    }
    func verified(expectedSHA:String = "",hash:([UInt8])->String,experimentalGalaxia:Bool=false) throws -> FirmwarePackage {
        var expected=checksums
        if !expectedSHA.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {expected.append(try Self.pastedDigest(expectedSHA))}
        let p=try FirmwarePackage.parse(Array(bytes),sha256:hash,experimentalGalaxia:experimentalGalaxia)
        guard expected.allSatisfy({$0==p.sha}) else {throw FXError("SHA-256 mismatch. No firmware will be written.")}
        if experimentalGalaxia {
            guard !expected.isEmpty else {throw MissingChecksum()}
            return try p.authorizingExperimental(expectedSHA:expected[0])
        }
        if p.trusted {return p}
        guard !expected.isEmpty else {throw MissingChecksum()}
        return try p.approvingCustom(expectedSHA:expected[0])
    }
}



// Read-only HUSH/BLACKBOX research. Never part of FirmwareInput.verified,
// OTA.allowed, approval, backup helpers or any installation path.
struct HushResearch {
    struct Region {
        let name: String
        let address: Int
        let length: Int
    }
    struct Report {
        let identity: String
        let sha: String
        let packageBytes: Int
        let flashBytes: Int
        let appBase: Int
        let appBytes: Int
        let entryPoint: Int
        let regions: [Region]
        let modelTags: [String: Int]
        let uncheckedMembers: Int
    }
    struct ResourceSlot {
        let index: Int
        let kind: String
        let name: String
    }
    static func isHushIdentity(_ id: String) -> Bool {
        id.range(of: "^HUSH-I-PRO_[0-9]{3}$", options: .regularExpression) != nil
    }
    static func isResearchIdentity(_ id: String) -> Bool {
        isHushIdentity(id) || id.range(of: "^BlackBox_[0-9]{3}$", options: .regularExpression) != nil
    }
    static func inspect(_ raw: [UInt8], hash: ([UInt8]) -> String) throws -> Report {
        let package = try FirmwarePackage.parse(raw, sha256: hash)
        guard isResearchIdentity(package.product), !package.trusted else {
            throw FXError("HUSH Lab accepts only HUSH-I Pro or BLACKBOX research packages.")
        }
        let img = package.image
        let count = OTA.le(FirmwarePackage.decode(Array(img.prefix(64))), 8, 2)
        var flash: [UInt8] = []
        var unchecked = 0
        for i in 0..<count {
            let at = 64 + i * 80
            let e = FirmwarePackage.decode(Array(img[at..<at+80]))
            let off = OTA.le(e, 8, 4), size = OTA.le(e, 12, 4)
            if OTA.le(e, 24, 4) != 0 { unchecked += 1 }
            if OTA.le(e, 0, 2) == 0 { flash = Array(img[off..<off+size]) }
        }
        guard flash.count >= 0x4000 else { throw FXError("Missing flash image.") }
        func validRow(_ e: [UInt8]) throws {
            guard e.count == 32, FirmwarePackage.crc(Array(e.dropFirst(2))) == OTA.le(e, 0, 2) else {
                throw FXError("Invalid flash directory row CRC.")
            }
        }
        let header = FirmwarePackage.decode(Array(flash.prefix(32)))
        try validRow(header)
        var base: Int?, key: Int?, rootEnded = false
        var rootRegions: [Region] = []
        for off in stride(from: 32, to: 0x400, by: 32) {
            let e = FirmwarePackage.decode(Array(flash[off..<off+32]))
            try validRow(e)
            let name = OTA.asciiZ(Array(e[16..<32])), a = OTA.le(e, 4, 4), n = OTA.le(e, 8, 4)
            if name == "isd_config.ini" {
                guard key == nil, a >= 32, a <= flash.count - 34, n >= 34, n <= flash.count - a else {
                    throw FXError("Invalid configuration extent.")
                }
                let b = Array(flash[a..<a+34])
                guard FirmwarePackage.crc(Array(b.prefix(32))) == OTA.le(b, 32, 2) else {
                    throw FXError("Invalid configuration seed CRC.")
                }
                let sum = b.prefix(16).reduce(0) { $0 + Int($1) } & 255
                let threshold = sum >= 224 ? 170 : sum <= 16 ? 85 : sum
                key = (0..<16).reduce(0) { $0 | (Int(b[16+$1] ^ b[15-$1]) < threshold ? 1 << $1 : 0) }
            }
            if name == "app_dir_head" {
                guard base == nil, e[12] == 0x81 else { throw FXError("Invalid application root.") }
                base = a
            } else {
                rootRegions.append(Region(name: name, address: a, length: n))
            }
            if OTA.le(e, 14, 2) != 0 { rootEnded = true; break }
        }
        guard rootEnded, let b = base, let k = key, b >= 0x4000, b % 4096 == 0,
              b <= flash.count - 0x120 else { throw FXError("Unsupported application root.") }
        var area = [UInt8]()
        area.reserveCapacity(flash.count-b)
        for i in stride(from: 0, to: flash.count-b, by: 32) {
            var seed = k ^ (i >> 2)
            for x in flash[b+i..<min(b+i+32, flash.count)] {
                area.append(x ^ UInt8(seed & 255))
                seed = ((seed << 1) ^ ((seed & 0x8000) != 0 ? 0x1021 : 0)) & 65535
            }
        }
        let h = Array(area.prefix(32))
        try validRow(h)
        let size = OTA.le(h, 8, 4)
        guard OTA.asciiZ(Array(h[16..<32])) == "app_area_head", h[12] == 0x83,
              size >= 0x120, size <= area.count,
              FirmwarePackage.crc(Array(area[32..<size])) == OTA.le(h, 2, 2) else {
            throw FXError("Application area CRC or extent mismatch.")
        }
        var app: [UInt8]?, configSeen = false, ended = false
        var regions = rootRegions
        for at in stride(from: 32, to: 0x120, by: 32) {
            let e = Array(area[at..<at+32])
            try validRow(e)
            let name = OTA.asciiZ(Array(e[16..<32])), a = OTA.le(e, 4, 4), n = OTA.le(e, 8, 4)
            if name == "app.bin" || name == "cfg_tool.bin" {
                guard e[12] == 0x82, a >= 0x120, a <= size, n > 0, n <= size-a else {
                    throw FXError("Invalid application member extent.")
                }
                let data = Array(area[a..<a+n])
                guard FirmwarePackage.crc(data) == OTA.le(e, 2, 2) else {
                    throw FXError("Application member CRC mismatch.")
                }
                if name == "app.bin" {
                    guard app == nil else { throw FXError("Duplicate application.") }
                    app = data
                } else {
                    guard !configSeen else { throw FXError("Duplicate configuration.") }
                    configSeen = true
                }
                regions.append(Region(name: name, address: b+a, length: n))
            } else {
                regions.append(Region(name: name, address: a, length: n))
            }
            if OTA.le(e, 14, 2) != 0 { ended = true; break }
        }
        guard ended, configSeen, let executable = app else { throw FXError("Incomplete application directory.") }
        var tags: [String: Int] = [:]
        for tag in ["CAB", "AM2", "AM3", "AM4", "AM5", "NAM", "LMT"] {
            let needle = Array(tag.utf8) + [0]
            tags[tag] = (0...max(0, executable.count-needle.count)).reduce(0) { result, i in
                result + (executable.count >= needle.count && executable[i..<i+needle.count].elementsEqual(needle) ? 1 : 0)
            }
        }
        return Report(identity: package.product, sha: package.sha, packageBytes: raw.count,
                      flashBytes: flash.count, appBase: b, appBytes: executable.count,
                      entryPoint: OTA.le(h, 4, 4), regions: regions, modelTags: tags, uncheckedMembers: unchecked)
    }
    // Vendor editor resource bank, not a physical flash image. No write operation.
    static func inspectResource(_ bytes: [UInt8]) throws -> [ResourceSlot] {
        let slotSize = 8192
        guard bytes.count == 21 * slotSize else { throw FXError("Expected a 21-slot PDH/PD40 resource bank.") }
        return try (0..<21).map { i in
            let off = i * slotSize
            let block = bytes[off..<off+slotSize]
            if block.allSatisfy({ $0 == 0xff }) { return ResourceSlot(index: i, kind: "Empty", name: "") }
            let kind = OTA.asciiZ(Array(bytes[off..<off+4]))
            guard kind == "CAB" || kind == "AM2", bytes[off+3] == 0 else {
                throw FXError("Unknown resource slot format.")
            }
            return ResourceSlot(index: i, kind: kind, name: OTA.asciiZ(Array(bytes[off+4..<off+16])))
        }
    }
}


extension HushResearch {
    struct PresetRecord {
        let index: Int
        let words: [UInt16]
    }
    // This is the editor-bundled PDH/PD40 resource, not a live-device preset export.
    // Header and record size are observed; field meanings and trailer semantics unknown.
    static func inspectPresetBank(_ bytes: [UInt8]) throws -> [PresetRecord] {
        guard bytes.count == 506, bytes[0] == 0xa5, bytes[1] == 0x5a else {
            throw FXError("Expected a 506-byte PDH/PD40 preset resource with A5 5A header.")
        }
        return try (0..<18).map { i in
            let base = 2 + i * 28
            let words = (0..<14).map { UInt16(OTA.le(bytes, base+$0*2, 2)) }
            guard words.last == 99 else { throw FXError("Unrecognized preset resource record trailer.") }
            return PresetRecord(index: i, words: words)
        }
    }
}

 // GHR AMBIENT 0.11, GPL-3.0-only. Adapted from tankg_flash.cs by
 // GerbilHamster Records (2026), zentreq/ghr-ambient-tank-g e59e7adeaa8c939edfa4d2c41ab1b2439c78eaa0.
 // Tank-specific admission; do NOT add this model to OTA.allowed.
 enum TankGBackup {
    static let size = 0x100000
    static let areaStart = 0x4000
    static let areaLength = 0x77000
    // Experimental exact Tank v2 profiles; never infer v1 hardware compatibility.
    // Vendor FWSC TANK-B2_099 and detected product name TANK-Bv2 are documented aliases.
    static func bassV2(_ identity: String) -> Bool {
        identity == "TANK-Bv2_099" || identity == "TANK-B2_099"
    }
    static func supported(_ identity: String) -> Bool { identity == "TANK-Gv2_097" || bassV2(identity) }
    static func sameProfile(_ a:String,_ b:String)->Bool { supported(a) && supported(b) && (a==b || (bassV2(a) && bassV2(b))) }
    static func customIdentity(_ id:String)->Bool { id.range(of:"^GHR-AMBIENT-0\\.11 R[0-9A-Fa-f]{2}$",options:.regularExpression) != nil }
    static func original(_ identity: String) -> Bool {
        supported(identity) || (OTA.allowed(identity) && !identity.hasPrefix("ota-"))
    }
    static func crcStep(_ crc: UInt16, _ byte: UInt8) -> UInt16 {
        var c = crc ^ (UInt16(byte) << 8)
        for _ in 0..<8 { c = (c & 0x8000 != 0) ? (c << 1) ^ 0x1021 : c << 1 }
        return c
    }
    static func crc(_ bytes: ArraySlice<UInt8>) -> Int {
        Int(bytes.reduce(UInt16(0)) { crcStep($0,$1) })
    }
    static func chipKey(_ reply: [UInt8]) throws -> Int {
        guard reply.count == 14 else { throw FXError("Invalid Tank v2 chip-key response.") }
        var c = crcStep(crcStep(0xffff,0xff),0xff)
        c = crcStep(c,0xc3); let lo = reply[5] ^ UInt8(truncatingIfNeeded:c)
        c = crcStep(c,0xcf); let hi = reply[4] ^ UInt8(truncatingIfNeeded:c)
        return Int(lo) | (Int(hi) << 8)
    }
    static func sfc(_ bytes: ArraySlice<UInt8>, key: Int) -> [UInt8] {
        let input = Array(bytes)
        var out = input
        for offset in stride(from:0,to:input.count,by:32) {
            var k = UInt16(truncatingIfNeeded:key ^ (offset >> 2))
            for i in offset..<min(offset+32,input.count) {
                out[i] ^= UInt8(truncatingIfNeeded:k)
                k = k & 0x8000 != 0 ? (k << 1) ^ 0x1021 : k << 1
            }
        }
        return out
    }
    private static func entryOK(_ w:[UInt8], _ at:Int) -> Bool {
        at >= 0 && at <= w.count-32 && OTA.le(w,at,2) == crc(w[(at+2)..<(at+32)])
    }
    private static func name(_ w:[UInt8], _ at:Int) -> String {
        String(bytes:w[(at+16)..<(at+32)].prefix(while:{$0 != 0 && $0 != 0xff}),encoding:.ascii) ?? ""
    }
    // Recover the unique SFC directory key offline and verify against the live
    // loader key when supplied. Never print or persist the key.
    struct Layout {
        let key:Int, plain:[UInt8], app:Int, appSize:Int, cfg:Int, cfgSize:Int, end:Int, directorySize:Int, custom:Bool
        var used:Int {end+directorySize}
    }
    static func validate(_ flash: Data, liveKey: Int? = nil) throws {
        _=try layout(flash,liveKey:liveKey)
    }
    static func layout(_ flash:Data,liveKey:Int?=nil,allowCustom:Bool=false)throws->Layout {
        guard flash.count == size else { throw FXError("Tank v2 requires exactly 1 MiB physical flash.") }
        let bytes = Array(flash), head = bytes[areaStart..<(areaStart+32)]
        var keys = [Int]()
        for k in 0..<65536 {
            let w = sfc(head,key:k)
            if w[16] == 97 && w[28] == 100 && entryOK(w,0) && name(w,0) == "app_area_head" { keys.append(k) }
        }
        guard keys.count == 1, let key = keys.first, liveKey == nil || liveKey == key else {
            throw FXError("Tank v2 firmware directory key did not match uniquely.")
        }
        let w = sfc(bytes[areaStart..<(areaStart+areaLength)],key:key)
        guard (0..<8).allSatisfy({entryOK(w,$0*32)}),
              name(w,0) == "app_area_head", name(w,32) == "app.bin", name(w,64) == "cfg_tool.bin" else {
            throw FXError("Tank v2 directory CRC or names invalid.")
        }
        let end = OTA.le(w,8,4), app = OTA.le(w,36,4), n = OTA.le(w,40,4)
        let cfg = OTA.le(w,68,4), cn = OTA.le(w,72,4)
        guard OTA.le(w,4,4) == 0x02000120, app == 0x120, n >= 0x1000,
              cfg == app+n, cn > 0, end == cfg+cn, end <= w.count-32 else {
            throw FXError("Tank v2 application layout is not the expected v2 layout.")
        }
        guard OTA.le(w,2,2) == crc(w[32..<end]), OTA.le(w,34,2) == crc(w[app..<cfg]),
              OTA.le(w,66,2) == crc(w[cfg..<end]), entryOK(w,end),
              Array(w[(end+16)..<(end+19)]) == Array("cfg".utf8) else {
            throw FXError("Tank v2 application or configuration CRC failed.")
        }
        let dsize = OTA.le(w,end+8,4)
        guard dsize >= 32, dsize <= 0x7afe0-areaStart-end,
              OTA.le(w,end+2,2) == crc(w[(end+32)..<(end+dsize)]) else {
            throw FXError("Tank v2 nested configuration directory is invalid.")
        }
        let custom = Data(w[app..<cfg]).range(of:Data("GHR-".utf8)) != nil
        guard allowCustom || !custom else {throw FXError("GHR custom firmware is not a factory backup.")}
        return Layout(key:key,plain:w,app:app,appSize:n,cfg:cfg,cfgSize:cn,end:end,directorySize:dsize,custom:custom)
    }
 }

