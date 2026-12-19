// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct StereoPedalManifest: Codable, Equatable {
    let schema:Int, kind:String, original_identity:String, flash_size:Int, sha256:String
    let files:[String], reads_match:Bool, flash_id:String, chip_key:String, loader_git_blob:String
    let usb_serial_sha256:String, usb_location:UInt32
}

// Native captures store both independent reads, a raw export and a local
// hash of the normal-mode USB serial. The serial is descriptor evidence,
// not cryptographic or independent ROM unit attestation.
struct GalaxiaBackupEvidence: Equatable {
    static let size=1048576, flashID=0x856014, key=0x980f
    static let loaderBlob="3b47cffaf7bd87f27163ca7bf0c7deb0c783ac87"
    let url:URL
    let identity:String
    let sha256:String
    let byteCount:Int
    var nativeManifest:StereoPedalManifest?=nil
    static let stockApps: [String:String] = [
        "83431fe7bec6683e9b7065323d1182ea4f7ff8054baaee3995d7a6155448196b":"Galaxia_004",
        "ba82bab885139cab157b59b5f57b3c897dadc02615b218ef7145ab19c8f14107":"ELEMENTAL PRO_004"
    ]
    static func validateStock(_ data:Data,identity:String,hash:(Data)->String)throws {
        guard data.count==size,let first=data.first,data.contains(where:{$0 != first}),OTA.galaxiaStock(identity) else {
            throw FXError("Expected complete original 1 MiB stock capture.")
        }
        let area=try FirmwarePackage.galaxiaApp(Array(data),hash:{hash(Data($0))})
        guard area.cfgHash==FirmwarePackage.galaxiaCfgSHA,area.identity==nil,
              area.stockIdentity==identity else{throw FXError("Stock app identity or configuration readback differs. Raw files retained but not qualified.")}
        if identity.hasSuffix("_004") {
            guard stockApps[area.appHash]==identity else{throw FXError("Stock V04 app fingerprint differs. No verified backup accepted.")}
        }
    }
    static func validateManifest(_ m:StereoPedalManifest)throws {
        guard m.schema==1,m.kind=="pocketfx-stereo-original",m.flash_size==size,
              m.files==["flash-1.bin","flash-2.bin"],m.reads_match,m.flash_id=="856014",m.chip_key=="980f",
              m.loader_git_blob==loaderBlob,OTA.galaxiaStock(m.original_identity),m.usb_location != 0,
              [m.sha256,m.usb_serial_sha256].allSatisfy({$0.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil}) else {
            throw FXError("Stereo pedal native-backup manifest is incomplete or invalid.")
        }
    }
    static func verify(_ url:URL,hash:(Data)->String)throws->GalaxiaBackupEvidence {
        let v=try url.resourceValues(forKeys:[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey])
        if v.isDirectory==true {
            guard v.isSymbolicLink != true else{throw FXError("Select the original backup folder, not a symlink.")}
            let m=try JSONDecoder().decode(StereoPedalManifest.self,from:FirmwareInput.bounded(url.appendingPathComponent("manifest.json"),maximum:65536))
            try validateManifest(m)
            let a=try FirmwareInput.bounded(url.appendingPathComponent("flash-1.bin"),maximum:size)
            let b=try FirmwareInput.bounded(url.appendingPathComponent("flash-2.bin"),maximum:size)
            let raw=try FirmwareInput.bounded(url.appendingPathComponent("flash_full_1MiB.bin"),maximum:size)
            guard a==b,a==raw,hash(a)==m.sha256 else{throw FXError("Native capture copies or digest disagree.")}
            try validateStock(a,identity:m.original_identity,hash:hash)
            return GalaxiaBackupEvidence(url:url,identity:m.original_identity,sha256:m.sha256,byteCount:a.count,nativeManifest:m)
        }
        let data=try FirmwareInput.bounded(url,maximum:size)
        guard data.count==size else {throw FXError("Select an original 1 MiB raw backup or native backup folder, not a FWSC.")}
        let area=try FirmwarePackage.galaxiaApp(Array(data),hash:{hash(Data($0))})
        guard let id=stockApps[area.appHash] else{throw FXError("External backup is not a reviewed V04 stock app. Use native backup for other revisions.")}
        try validateStock(data,identity:id,hash:hash)
        return GalaxiaBackupEvidence(url:url,identity:id,sha256:hash(data),byteCount:data.count)
    }
    // Normal stock-to-stock OTA is deliberately not the conversion path.
    // An SDK pivot can take either pinned stock image; an opposite-stock
    // conversion must have local native backup evidence and explicit consent.
    func permits(_ p:FirmwarePackage,device:String,crossflash:Bool=false)->Bool {
        guard byteCount==Self.size,p.isGalaxia,p.permits(device),OTA.galaxiaStock(identity) else{return false}
        if OTA.galaxiaStock(device),OTA.family(device) != OTA.family(identity) {
            guard nativeManifest != nil,crossflash,OTA.galaxiaSDK(p.product) else{return false}
        }
        if OTA.galaxiaStock(p.product),OTA.family(p.product) != OTA.family(identity) {
            guard nativeManifest != nil,crossflash,OTA.galaxiaSDK(device) else{return false}
        }
        return true
    }
    func needsCrossflashConsent(_ p:FirmwarePackage,device:String)->Bool {
        (OTA.galaxiaStock(device) && OTA.family(device) != OTA.family(identity)) ||
        (OTA.galaxiaStock(p.product) && OTA.family(p.product) != OTA.family(identity))
    }
}
struct StereoBackupArguments {
    let output:URL, identity:String, location:UInt32, serialSHA:String
    init(_ args:[String])throws {
        guard args.count==9,["--gx-dump","--gx-check-output"].contains(args[0]),args[1]=="--output",args[2].hasPrefix("/"),
              args[3]=="--identity",OTA.galaxiaStock(args[4]),args[5]=="--location",
              let loc=UInt32(args[6]),loc != 0,args[7]=="--serial-sha256",
              args[8].range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
              args.allSatisfy({!$0.utf8.contains(0)}) else{throw FXError("Invalid stereo-pedal read-only backup authorization.")}
        output=URL(fileURLWithPath:args[2],isDirectory:true);identity=args[4];location=loc;serialSHA=args[8]
    }
}
