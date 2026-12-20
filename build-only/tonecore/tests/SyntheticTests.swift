#if TONECORE_TESTING
import Foundation
import CryptoKit

// Fresh, synthetic test-only signing key; unavailable to production app or CLI.
enum SyntheticTests {
    static func append<T: FixedWidthInteger>(_ x:T,to data:inout Data) {
        var le=x.littleEndian
        withUnsafeBytes(of:&le){ data.append(contentsOf:$0) }
    }
    static func make(model:Pedal, signer:Curve25519.Signing.PrivateKey) throws -> (Data,Data) {
        var plain=Data(); append(UInt32(0x2005E000),to:&plain); append(UInt32(0x0800C009),to:&plain)
        plain.append(contentsOf:(8..<77).map{UInt8($0)})
        let version=Data("TEST".utf8), nonce=Data((0..<16).map{UInt8($0)})
        var body=Data("LUM0".utf8)
        body.append(2); body.append(1)
        append(model.rawValue,to:&body); append(appBase,to:&body)
        append(UInt32(plain.count),to:&body); append(UInt32(1),to:&body)
        body.append(nonce); body.append(UInt8(version.count)); body.append(version)
        for offset in stride(from:0,to:plain.count,by:32) {
            var seed=Firmware.streamKey;seed.append(nonce);append(UInt64(offset/32),to:&seed)
            let stream=Array(SHA256.hash(data:seed))
            for j in 0..<min(32,plain.count-offset) { body.append(plain[offset+j]^stream[j]) }
        }
        append(crc32(plain),to:&body)
        let signature=try signer.signature(for:body)
        body.append(signature)
        return (body,plain)
    }
    static func run() throws {
        func expect(_ b:Bool,_ message:String) throws { if !b { throw ToneError.invalid("Synthetic test: "+message) } }
        let key=Curve25519.Signing.PrivateKey()
        for model in Pedal.allCases {
            let (body,plain)=try make(model:model,signer:key)
            let f=try Firmware.parseSynthetic(body,verificationKey:key.publicKey.rawRepresentation)
            try expect(f.pedal==model && f.payload==plain && f.info.stackMinimumKiB==384,"exact synthetic decode")
            try expect((try? Firmware.parse(body,filename:"test.fmu"))==nil,"production verifier rejects synthetic signature")
            for offset in [0,4,5,6,8,12,16,20,36,37,41,body.count-65,body.count-1] {
                var bad=body; bad[offset]^=1
                try expect((try? Firmware.parseSynthetic(bad,verificationKey:key.publicKey.rawRepresentation))==nil,"tampering rejected")
            }
            try expect((try? Firmware.parseSynthetic(Data(body.dropLast()),verificationKey:key.publicKey.rawRepresentation))==nil,"truncation rejected")
            var trailing=body; trailing.append(0)
            try expect((try? Firmware.parseSynthetic(trailing,verificationKey:key.publicKey.rawRepresentation))==nil,"trailing byte rejected")
            let other:Pedal = model == .velrix ? .aether : .velrix
            let plan=Preflight(target:other,candidate:f,flash:1024,sram:128,backup:nil)
            try expect(!plan.hardwareWriteEnabled && plan.checks.contains(where:{$0.title=="Model match" && $0.state=="BLOCK"}) && plan.checks.contains(where:{$0.title=="SRAM lower bound" && $0.state=="BLOCK"}),"cross-model/SRAM admission gates")
        }
        print("PASS: synthetic signed packages for all four targets, mutation rejection, production-key isolation")
    }
}
#endif
