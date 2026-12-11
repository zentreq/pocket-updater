// SPDX-License-Identifier: GPL-3.0-only
// Mini-pad settings layouts established from CPU-view captures and .spm export.
// SINCO logical region 5 access is evidenced on full-size SMC-PAD, not yet live
// validated on either mini. Never write region 0 or use erase/upgrade commands.
import Foundation

enum PadPresetLayout: String, CaseIterable {
    case donner = "STARRYPAD MINI 008/010"
    case pocket = "SMC-PAD Pocket (V004 / V100 preset files)"
    var stride: Int { self == .donner ? 42 : 26 }
    var profileSize: Int { stride * 112 + 19 }
    var total: Int { profileSize * 4 }
    var flashBase: Int { self == .donner ? 0x79000 : 0x7b000 }
    var fileExtension: String { self == .donner ? "spm" : "spp" }
    static func forIdentity(_ identity: String) -> Self? {
        switch identity {
        case "STARRYPAD MINI_008", "STARRYPAD MINI_010": return .donner
        case "SMC-PAD Pocket_004": return .pocket
        default: return nil
        }
    }
    static func forReadIdentity(_ identity:String)->Self? {
        identity=="SMC-PAD Pocket_100" ? .pocket : forIdentity(identity)
    }
    func rgbAddress(profile: Int, record: Int) throws -> Int {
        guard (0..<4).contains(profile), (0..<112).contains(record) else { throw FXError("Preset or record index outside supported layout") }
        return profile * profileSize + record * stride + 5
    }
}
struct PadSettingsDocument {
    let layout: PadPresetLayout
    private(set) var bytes: [UInt8]
    var count: Int { bytes.count / layout.profileSize }
    init(layout: PadPresetLayout, bytes: [UInt8]) throws {
        guard bytes.count == layout.profileSize || bytes.count == layout.total else { throw FXError("Unexpected mini-pad preset length") }
        // Only reviewed note-mode records. Unknown/erased/other message modes
        // are intentionally not writable by this initial editor.
        for p in 0..<(bytes.count/layout.profileSize) {
            for i in 0..<112 {
                let a=p*layout.profileSize+i*layout.stride
                guard bytes[a]<16, bytes[a+1]==9, bytes[a+2]<128, bytes[a+3]<128, bytes[a+4]<128, bytes[a+8]==255 else {
                    throw FXError("Unrecognized preset record \(i+1), profile \(p+1); no settings admitted")
                }
            }
        }
        self.layout=layout;self.bytes=bytes
    }
    static func open(_ data: Data) throws -> Self {
        guard let l=PadPresetLayout.allCases.first(where: {data.count == $0.profileSize || data.count == $0.total}) else { throw FXError("Not a recognized 4723/2931-byte mini-pad profile or four-profile bank") }
        return try Self(layout:l,bytes:Array(data))
    }
    func rgb(profile: Int, record: Int) -> [UInt8] {
        guard profile<count, let a=try? layout.rgbAddress(profile:profile,record:record) else {return [0,0,0]}
        return Array(bytes[a..<a+3])
    }
    func note(profile: Int, record: Int) -> Int {
        guard profile<count, let a=try? layout.rgbAddress(profile:profile,record:record) else{return 0}
        return Int(bytes[a-3])
    }
    mutating func setRGB(_ rgb:[UInt8], profile:Int, record:Int) throws {
        guard rgb.count==3, (0..<count).contains(profile) else {throw FXError("Invalid RGB or profile")}
        let a=try layout.rgbAddress(profile:profile,record:record)
        bytes.replaceSubrange(a..<a+3,with:rgb)
    }
    mutating func setProfileRGB(_ rgb:[UInt8], profile:Int) throws {
        guard rgb.count==3,(0..<count).contains(profile) else {throw FXError("Invalid RGB or profile")}
        for i in 0..<112 {try setRGB(rgb,profile:profile,record:i)}
    }
    mutating func setAllRGB(_ rgb:[UInt8]) throws {
        guard rgb.count==3 else {throw FXError("Invalid RGB")}
        for p in 0..<count {try setProfileRGB(rgb,profile:p)}
    }
    func profile(_ p:Int) throws -> Data {
        guard (0..<count).contains(p) else{throw FXError("Invalid profile")}
        return Data(bytes[p*layout.profileSize..<(p+1)*layout.profileSize])
    }
    mutating func importColors(_ other:Self, profile:Int) throws {
        guard other.layout == layout, other.count==1, (0..<count).contains(profile) else{throw FXError("Import one profile of the same layout")}
        for i in 0..<112 {try setRGB(other.rgb(profile:0,record:i),profile:profile,record:i)}
    }
    func changes(from original:Self) throws -> [(Int,[UInt8])] {
        guard layout==original.layout, count==4, original.count==4 else {throw FXError("Live write requires four matching profiles")}
        var expected=original;var result=[(Int,[UInt8])]()
        for p in 0..<4 {for i in 0..<112 {
            let rgb=self.rgb(profile:p,record:i)
            if rgb != original.rgb(profile:p,record:i) {
                result.append((try layout.rgbAddress(profile:p,record:i),rgb))
                try expected.setRGB(rgb,profile:p,record:i)
            }
        }}
        guard bytes==expected.bytes else{throw FXError("Non-RGB bytes changed; refusing live write")}
        return result
    }
}

// Host-only visual patterns, deliberately independent of the device VM and wire protocol.
// Index 0 is physical PAD1, bottom left; index 15 is PAD16, top right.
enum PadLEDPattern: String, CaseIterable {
    case wave = "Diagonal wave"
    case orbit = "Orbit"
    case ripple = "Centre ripple"
    case scanner = "Scanner"
    case rain = "Digital rain"
    case sparkle = "Constellation"
    var frameCount:Int {
        switch self {
        case .wave:return 8
        case .orbit:return 12
        case .ripple:return 6
        case .scanner:return 6
        case .rain:return 8
        case .sparkle:return 16
        }
    }
    func levels(frame:Int)->[UInt8] {
        let t=((frame % frameCount)+frameCount)%frameCount
        let perimeter=[0,1,2,3,7,11,15,14,13,12,8,4]
        let stars=[0,10,5,15,2,12,7,9,3,13,4,11,1,14,6,8]
        return (0..<16).map { i in
            let x=i%4,y=i/4
            switch self {
            case .wave:
                let d=(t-x-y+16)%8
                return d==0 ? 255 : d==1 ? 120 : d==2 ? 40 : 0
            case .orbit:
                guard let j=perimeter.firstIndex(of:i) else{return 0}
                let d=(t-j+12)%12
                return d==0 ? 255 : d==1 ? 128 : d==2 ? 48 : 0
            case .ripple:
                let ring=abs(2*x-3)+abs(2*y-3)
                let stage=(ring-2)/2
                let d=(t-stage+6)%6
                return d==0 ? 255 : d==1 ? 100 : d==2 ? 32 : 0
            case .scanner:
                let col=t<=3 ? t : 6-t
                let d=abs(x-col)
                return d==0 ? 255 : d==1 ? 70 : 0
            case .rain:
                let d=(t+x*2+y+8)%8
                return d==0 ? 255 : d==1 ? 110 : d==2 ? 36 : 0
            case .sparkle:
                let j=stars.firstIndex(of:i) ?? 0
                let d=(t-j+16)%16
                return d==0 ? 255 : d==1 ? 170 : d==2 ? 80 : d==3 ? 32 : 0
            }
        }
    }
    func rgbFrames(color:[UInt8])throws->[[[UInt8]]] {
        guard color.count==3 else {throw FXError("Invalid animation colour")}
        return (0..<frameCount).map { frame in
            levels(frame:frame).map { level in color.map { UInt8((Int($0)*Int(level)+127)/255) } }
        }
    }
}
// In-memory evidence of a complete successful experimental write/readback.
struct PadV100RGBTrial {
    let device:Detected
    let snapshot:PadSettingsDocument
    fileprivate init(device:Detected,snapshot:PadSettingsDocument){self.device=device;self.snapshot=snapshot}
    func matches(_ device:Detected,_ original:PadSettingsDocument)->Bool {
        self.device==device && snapshot.layout==original.layout && snapshot.bytes==original.bytes
    }
}
enum PadSettingsUSB {
    private static func le(_ n:Int,_ width:Int)->[UInt8] {
        (0..<width).map {UInt8(truncatingIfNeeded:n >> (8*$0))}
    }
    static func readRequest(region:UInt8,address:Int,length:Int) throws -> [UInt8] {
        guard [UInt8(4),5].contains(region),address>=0,address<=18892,length>0,length<=256,
              (region==4 ? address==0 && length==12 : address+length<=18892) else {throw FXError("Settings read bounds")}
        return OTA.frame(0x23,[region]+le(address,4)+le(length,3))
    }
    static func readReply(_ f:OTAFrame,region:UInt8,address:Int,length:Int)throws->[UInt8] {
        guard f.command==0x23,f.payload.count==8+length,f.payload[0]==region,
              OTA.le(f.payload,1,4)==address,OTA.le(f.payload,5,3)==length else {throw FXError("Settings read reply does not match request")}
        return Array(f.payload.dropFirst(8))
    }
    static func rgbRequest(layout:PadPresetLayout,address:Int,rgb:[UInt8])throws->[UInt8] {
        guard rgb.count==3,address>=0,address+3<=layout.total else{throw FXError("Settings write bounds")}
        let off=address % layout.profileSize
        guard off>=5,(off-5)%layout.stride==0,(off-5)/layout.stride<112 else{throw FXError("Not a reviewed RGB field")}
        return OTA.frame(0x22,[5]+le(address,4)+le(3,3)+rgb)
    }
    private static func read(_ link:DeviceLink,region:UInt8,address:Int,length:Int)throws->[UInt8] {
        link.clear();try link.send(try readRequest(region:region,address:address,length:length))
        guard let f=try link.read(1.5) else{throw FXError("Settings region \(region) timed out at \(address); no writes sent by this read")}
        return try readReply(f,region:region,address:address,length:length)
    }
    private static func snapshot(_ link:DeviceLink,_ layout:PadPresetLayout)throws->PadSettingsDocument {
        _=try read(link,region:4,address:0,length:12)
        var bytes=[UInt8]()
        for a in stride(from:0,to:layout.total,by:256) {
            bytes += try read(link,region:5,address:a,length:min(256,layout.total-a))
        }
        return try PadSettingsDocument(layout:layout,bytes:bytes)
    }
    private static func compareFlash(_ link:DeviceLink,_ doc:PadSettingsDocument)throws->Bool {
        var raw=[UInt8]()
        for a in stride(from:0,to:doc.layout.total,by:256) {
            link.clear();try link.send(try PadStockRead.request(doc.layout.flashBase+a))
            guard let f=try link.read(1.5) else{throw FXError("CPU-view settings cross-check timed out")}
            raw += try PadStockRead.block(f,doc.layout.flashBase+a)
        }
        return Array(raw.prefix(doc.layout.total))==doc.bytes
    }
    static func readConnected(_ transport:DeviceTransport,_ device:Detected)throws->(PadSettingsDocument,Bool) {
        guard let layout=PadPresetLayout.forReadIdentity(device.identity),PadStockRead.eligible(transport.ports(),device) else{throw FXError("Select exactly one identified supported mini-pad private MIDI endpoint")}
        let link=try transport.open(device.port);defer{link.close()}
        let updater=Updater(transport,log:{_ in},progress:{_,_ in})
        guard try updater.identity(link)==device.identity else{throw FXError("Identity changed")}
        let doc=try snapshot(link,layout)
        let equal=try compareFlash(link,doc)
        if device.identity=="SMC-PAD Pocket_100" {
            guard try snapshot(link,layout).bytes==doc.bytes else{throw FXError("V100 logical settings changed between reads")}
        }
        guard try updater.identity(link)==device.identity else{throw FXError("Identity changed after read")}
        return (doc,equal)
    }
    static func validateRGBAdmission(_ device:Detected,original:PadSettingsDocument,edited:PadSettingsDocument,
                                      vendorReference:PadSettingsDocument?=nil,trial:PadV100RGBTrial?=nil)throws->[(Int,[UInt8])] {
        let changes=try edited.changes(from:original)
        if device.identity=="SMC-PAD Pocket_100" {
            guard original.layout == .pocket else{throw FXError("V100 requires Pocket layout")}
            if let trial=trial,trial.matches(device,original){return changes}
            guard changes.count==1,let reference=vendorReference,reference.layout == .pocket,reference.count==1 else {
                throw FXError("V100 initial trial requires one changed RGB field and an exact matching vendor .spp export.")
            }
            // The first field must be in the actual matched vendor profile.
            let profile=changes[0].0/original.layout.profileSize
            guard try original.profile(profile)==reference.profile(0) else{throw FXError("Vendor export does not exactly match the edited read profile. No writes sent.")}
        } else {
            guard PadPresetLayout.forIdentity(device.identity)==original.layout else{throw FXError("Unreviewed settings identity")}
        }
        return changes
    }
    static func apply(_ transport:DeviceTransport,_ device:Detected,original:PadSettingsDocument,edited:PadSettingsDocument,
                      vendorReference:PadSettingsDocument?=nil,trial:PadV100RGBTrial?=nil,
                      progress:(Double)->Void)throws->PadSettingsDocument {
        guard PadStockRead.eligible(transport.ports(),device),
              transport.ports().allSatisfy({PadStockRead.padName($0.name)}) else{throw FXError("Disconnect other hardware and identify the same pad")}
        let changes=try validateRGBAdmission(device,original:original,edited:edited,vendorReference:vendorReference,trial:trial)
        guard !changes.isEmpty else{return original}
        let link=try transport.open(device.port);defer{link.close()}
        let updater=Updater(transport,log:{_ in},progress:{_,_ in})
        guard try updater.identity(link)==device.identity else{throw FXError("Identity changed")}
        let current=try snapshot(link,original.layout)
        guard current.bytes==original.bytes,try compareFlash(link,current) else{throw FXError("Logical settings do not exactly match the saved snapshot and CPU-view partition. No writes sent. Initialize settings in the vendor editor and read again.")}
        // Repeat logical settings load immediately before writes (vendor session pattern).
        guard try snapshot(link,original.layout).bytes==original.bytes else{throw FXError("Settings changed; no writes sent")}
        for _ in 0..<10 { _=try read(link,region:4,address:0,length:12);Thread.sleep(forTimeInterval:0.05) }
        for (i,c) in changes.enumerated() {
            guard PadStockRead.eligible(transport.ports(),device) else{throw FXError("Connection changed; some colors may already have changed")}
            _=try read(link,region:4,address:0,length:12)
            link.clear();try link.send(try rgbRequest(layout:original.layout,address:c.0,rgb:c.1))
            guard let ack=try link.read(1.5),ack.command==0,ack.payload==[0] else{throw FXError("RGB write not acknowledged; stopped without retry. Read settings before continuing.")}
            guard try read(link,region:5,address:c.0,length:3)==c.1 else{throw FXError("RGB readback mismatch; stopped without retry")}
            progress(Double(i+1)/Double(changes.count))
        }
        let result=try snapshot(link,original.layout)
        guard result.bytes==edited.bytes,try compareFlash(link,result),try updater.identity(link)==device.identity else{throw FXError("Final logical/CPU-view readback differs; inspect before further writes")}
        return result
    }
    static func applyV100(_ transport:DeviceTransport,_ device:Detected,original:PadSettingsDocument,edited:PadSettingsDocument,
                          vendorReference:PadSettingsDocument?,trial:PadV100RGBTrial?,
                          progress:(Double)->Void)throws->(PadSettingsDocument,PadV100RGBTrial) {
        guard device.identity=="SMC-PAD Pocket_100", !(try edited.changes(from:original)).isEmpty else{throw FXError("V100 requires an actual RGB change")}
        let result=try apply(transport,device,original:original,edited:edited,vendorReference:vendorReference,trial:trial,progress:progress)
        return (result,PadV100RGBTrial(device:device,snapshot:result))
    }
}
