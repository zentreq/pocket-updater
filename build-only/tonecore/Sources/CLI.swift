import Foundation

@main struct ToneCoreCLI {
    static func selfTest() throws {
        func expect(_ b: Bool, _ why: String) throws { if !b { throw ToneError.invalid("Self-test: "+why) } }
        try expect(crc32(Data("123456789".utf8)) == 0xcbf43926, "CRC32 vector")
        try expect(sha256(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "SHA-256 vector")
        var a = Data(repeating:0xff,count:nominalFlash); a[0]=0x42
        var b=a; b[100]=0x77
        try expect(BackupReport.compare(a,a,expected:nominalFlash,firmware:nil).matchingCapture,"matching captures")
        try expect(!BackupReport.compare(a,b,expected:nominalFlash,firmware:nil).matchingCapture,"mismatch")
        try expect(!BackupReport.compare(a,a,expected:nominalFlash/2,firmware:nil).matchingCapture,"wrong size")
        let blank=Data(repeating:0xff,count:nominalFlash)
        try expect(!BackupReport.compare(blank,blank,expected:nominalFlash,firmware:nil).matchingCapture,"blank")
        let p=Preflight(target:.velrix,candidate:nil,flash:1024,sram:512,backup:nil)
        try expect(!p.hardwareWriteEnabled && p.checks.contains(where:{$0.state=="BLOCK"}),"hardware write gate")
        let fixture=Data(#"{"description":"synthetic trace","control_count":5,"controls":[{"type":33,"request":1,"value":2,"index":0,"length":64},{"type":161,"request":3,"value":0,"index":0,"length":6,"response":[0,50,0,0,5,0]},{"type":33,"request":1,"value":3,"index":0,"length":0},{"type":161,"request":3,"value":0,"index":0,"length":6,"response":[1,0,0,0,10,0]},{"type":161,"request":3,"value":0,"index":0,"length":6,"response":[0]}]}"#.utf8)
        let trace=try DFUTraceReport.parse(fixture)
        try expect(trace.downloadDataBlocks==1 && trace.downloadDataBytes==64 && trace.zeroLengthDownloads==1 && trace.statusErrors==1 && trace.maximumReportedPollMilliseconds==50 && trace.shortStatusResponses==1,"DFU trace counters")
        try expect(observedHostPayloadLimit==487424 && dfuEntryOffsets(Data([0])+dfuEntryMarker)==["0x0800C001"],"host limit and entry marker")
        let data=Data("abcdef".utf8)
        func traceFor(_ values:[Int], _ hashes:[String?], _ indexes:[Int]) throws -> DFUTraceReport {
            let controls=values.enumerated().map { i,v -> [String:Any] in
                var c:[String:Any]=["type":33,"request":1,"value":v,"index":indexes[i],"length":3]
                if let h=hashes[i] { c["out_sha256"]=h }; return c
            }
            return try DFUTraceReport.parse(JSONSerialization.data(withJSONObject:["controls":controls]))
        }
        let h1=sha256(data.prefix(3)), h2=sha256(data.suffix(3))
        try expect(try traceFor([2,3],[h1,h2],[0,0]).compare(data,label:"test").exactDataPhase,"trace hash match")
        try expect(!(try traceFor([2,4],[h1,h2],[0,0]).compare(data,label:"test").exactDataPhase),"trace block gap")
        try expect(!(try traceFor([2,3],[h1,nil],[0,0]).compare(data,label:"test").exactDataPhase),"missing hash")
        try expect(!(try traceFor([2,3],[h1,h1],[0,0]).compare(data,label:"test").exactDataPhase),"wrong hash")
        try expect(!(try traceFor([2,3],[h1,h2],[0,1]).compare(data,label:"test").exactDataPhase),"mixed interface")
        try expect(!(try traceFor([2,3],[h1,h2],[0,0]).compare(data+Data([0]),label:"test").exactDataPhase),"incomplete data phase")
        try expect(PD200USBProfile.classify(vendor:0x2e3c,product:0x5755) == "VELRIX runtime candidate","runtime profile")
        try expect(PD200USBProfile.classify(vendor:0x2e3c,product:0x5758) == "ZENITH runtime candidate","runtime profile upper")
        try expect(PD200USBProfile.classify(vendor:0x3e3c,product:0x3731) != nil && PD200USBProfile.classify(vendor:0x33c3,product:0x5755) == nil,"DFU family distinction")
        let pdBytes=Data(repeating:0x5a,count:64)+Data([1,2,3])
        let first:[String:Any]=["type":33,"request":1,"value":0,"index":0,"length":64,"out_sha256":sha256(pdBytes.prefix(64))]
        let second:[String:Any]=["type":33,"request":1,"value":1,"index":0,"length":3,"out_sha256":sha256(pdBytes.suffix(3))]
        let end:[String:Any]=["type":33,"request":1,"value":2,"index":0,"length":0]
        let identity:[String:Any]=["type":192,"request":160,"value":0,"index":96,"length":8,"response":[1,0,9,9,9,9,9,9]]
        func pdTrace(_ controls:[[String:Any]],_ model:Pedal = .velrix) throws -> DFUTraceReport.Match {
            let t=try DFUTraceReport.parse(JSONSerialization.data(withJSONObject:["controls":controls]))
            return t.compare(pdBytes,label:"synthetic",pd200:true,model:model)
        }
        let pd=try pdTrace([identity,first,second,end])
        try expect(pd.exactDataPhase && pd.expectedTerminator == true && pd.reportedModelMatches == true,"PD200 profile")
        try expect(try pdTrace([identity,first,second,end],.corven).reportedModelMatches == false,"identity mismatch")
        try expect(try pdTrace([first,second,end]).reportedModelMatches == nil,"missing identity")
        try expect(try pdTrace([first,second]).expectedTerminator == false,"missing termination")
        try expect(try pdTrace([first,end,second]).expectedTerminator == false,"early termination")
        var wrong=first; wrong["length"]=63
        try expect(!(try pdTrace([wrong,second,end])).exactDataPhase,"wrong chunk size")
        var invalid=identity; invalid["response"]=[1]
        try expect(try pdTrace([invalid,first,second,end]).reportedModelMatches == false,"short identity")
        // A synthetic header-only capture, no vendor device or physical requests.
        let sample=Data([1,2,3,4,5])
        func rec(_ endpoint:Int,_ command:Int,_ status:Int,_ length:Int,_ value:Int,_ wire:Int,_ hash:String?=nil,_ padding:Bool?=nil)->[String:Any] {
            var h=Data("FDU1".utf8)
            h.append(contentsOf:[UInt8(command),UInt8(status),UInt8(length & 255),UInt8(length >> 8)])
            for shift in [0,8,16,24] { h.append(UInt8((value >> shift) & 255)) }
            var r:[String:Any]=["endpoint":endpoint,"wire_length":wire,"header_hex":h.map{String(format:"%02x",$0)}.joined()]
            if let hash=hash {r["payload_sha256"]=hash}
            if let padding=padding {r["padding_zero"]=padding}
            return r
        }
        let bulkRecords=[rec(1,4,0,0,0,12),rec(129,4,0,0,0,12),
            rec(1,1,0,0,5,12),rec(129,1,0,0,0,12),
            rec(1,2,0,4,0,16,sha256(sample.prefix(4))),rec(129,2,0,0,4,12),
            rec(1,2,0,1,4,16,sha256(sample.suffix(1)),true),rec(129,2,0,0,5,12),
            rec(1,3,0,0,5,12),rec(129,3,0,0,0,12)]
        func bulk(_ rs:[[String:Any]]) throws -> BulkTraceReport {
            try BulkTraceReport.parse(JSONSerialization.data(withJSONObject:["bulks":rs]))
        }
        let good=try bulk(bulkRecords)
        try expect(good.isolatedSessionConsistent && good.compare(sample,label:"synthetic").exactDataPhase,"bulk sequence and exact payload hashes")
        try expect(!good.matchesPinnedChunkSize,"small synthetic profile is not pinned host profile")
        let long=Data(repeating:0x42,count:2048)+Data([7])
        let pinned=[rec(1,1,0,0,2049,12),rec(129,1,0,0,0,12),
            rec(1,2,0,2048,0,2060,sha256(long.prefix(2048))),rec(129,2,0,0,2048,12),
            rec(1,2,0,1,2048,2060,sha256(long.suffix(1)),true),rec(129,2,0,0,2049,12),
            rec(1,3,0,0,2049,12),rec(129,3,0,0,0,12)]
        let observed=try bulk(pinned)
        try expect(observed.matchesPinnedChunkSize && observed.isolatedSessionConsistent && observed.compare(long,label:"synthetic").exactDataPhase,"pinned 2048-byte chunk profile")
        var badBulk=bulkRecords; badBulk[7]=rec(129,2,0,0,4,12)
        try expect(!(try bulk(badBulk)).isolatedSessionConsistent,"wrong cumulative ack")
        badBulk=bulkRecords; badBulk[6]=rec(1,2,0,1,4,16,sha256(sample.suffix(1)),false)
        try expect(!(try bulk(badBulk)).isolatedSessionConsistent,"nonzero padding")
        badBulk=bulkRecords; badBulk[6]=rec(1,2,0,1,3,16,sha256(sample.suffix(1)),true)
        try expect(!(try bulk(badBulk)).compare(sample,label:"synthetic").exactDataPhase,"noncontiguous offset")
        badBulk=bulkRecords; badBulk[6].removeValue(forKey:"payload_sha256")
        try expect(!(try bulk(badBulk)).compare(sample,label:"synthetic").exactDataPhase,"missing bulk hash")
        try expect(!(try bulk(Array(bulkRecords.dropLast()))).isolatedSessionConsistent,"missing finalize ack")
        badBulk=bulkRecords; badBulk[9]=rec(129,3,1,0,0,12)
        try expect(!(try bulk(badBulk)).isolatedSessionConsistent,"nonzero final status")
        badBulk=bulkRecords; badBulk[6].removeValue(forKey:"padding_zero")
        try expect(!(try bulk(badBulk)).isolatedSessionConsistent,"unverified padding")
        print("PASS: FDU1 bulk framing, cumulative acknowledgements, hashes and fault cases")
        print("PASS: PD200 profile, identity and termination checks")
        print("PASS: offline block-hash comparison and fault cases")
        #if TONECORE_TESTING
        try SyntheticTests.run()
        #endif
    }
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        do {
            if (args.count==2 || args.count==3) && args[0]=="bulk-trace" {
                let report=try BulkTraceReport.parse(url:URL(fileURLWithPath:args[1]))
                if args.count==3 {
                    let f=try Firmware.parse(url:URL(fileURLWithPath:args[2]))
                    print(String(decoding:try pretty([report.compare(f.signed,label:"Complete signed FMU"),report.compare(f.payload,label:"Decoded application")]),as:UTF8.self))
                } else { print(String(decoding:try pretty(report),as:UTF8.self)) }
                return
            }
            if (args.count==2 || args.count==3) && args[0]=="trace" {
                let report=try DFUTraceReport.parse(url:URL(fileURLWithPath:args[1]))
                if args.count==3 {
                    let f=try Firmware.parse(url:URL(fileURLWithPath:args[2]))
                    print(String(decoding:try pretty(report.compareFirmware(f)),as:UTF8.self))
                } else { print(String(decoding:try pretty(report),as:UTF8.self)) }
                return
            }
            if args == ["selftest"] { try selfTest(); print("PASS: core self-test"); return }
            guard args.count >= 2 && args[0] == "inspect" else {
                print("Usage: tonecore-cli inspect FILE.fmu [FILE.fmu ...] | trace CAPTURE.json [FILE.fmu] | bulk-trace CAPTURE.json [FILE.fmu] | selftest"); exit(2)
            }
            var reports: [FirmwareInfo] = []
            for path in args.dropFirst() { reports.append(try Firmware.parse(url:URL(fileURLWithPath:path)).info) }
            print(String(decoding:try pretty(reports),as:UTF8.self))
        } catch { FileHandle.standardError.write(Data((error.localizedDescription+"\n").utf8)); exit(1) }
    }
}
