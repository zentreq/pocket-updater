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
        #if TONECORE_TESTING
        try SyntheticTests.run()
        #endif
    }
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        do {
            if args.count==2 && args[0]=="trace" {
                print(String(decoding:try pretty(DFUTraceReport.parse(url:URL(fileURLWithPath:args[1]))),as:UTF8.self)); return
            }
            if args == ["selftest"] { try selfTest(); print("PASS: core self-test"); return }
            guard args.count >= 2 && args[0] == "inspect" else {
                print("Usage: tonecore-cli inspect FILE.fmu [FILE.fmu ...] | trace CAPTURE.json | selftest"); exit(2)
            }
            var reports: [FirmwareInfo] = []
            for path in args.dropFirst() { reports.append(try Firmware.parse(url:URL(fileURLWithPath:path)).info) }
            print(String(decoding:try pretty(reports),as:UTF8.self))
        } catch { FileHandle.standardError.write(Data((error.localizedDescription+"\n").utf8)); exit(1) }
    }
}
