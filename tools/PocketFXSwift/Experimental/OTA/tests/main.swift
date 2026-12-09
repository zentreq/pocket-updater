import Foundation
func must(_ condition: Bool, _ why: String) { if !condition { fatalError(why) } }
func reject(_ b: [UInt8]) { do { _ = try WirelessPackageInfo.parse(b); fatalError("bad package accepted") } catch {} }
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory:true)
let files = [("STARRYPAD MINI_010.fwsc","STARRYPAD MINI_010",9,true),("SMC-PAD Pocket_100.fwsc","SMC-PAD Pocket_100",9,true),("STARRYPAD-MINI_008-ARCHIVE-NOT-FLASHABLE.fwsc","STARRYPAD MINI_008",2,false),("SMC-PAD-Pocket_004-ARCHIVE-NOT-FLASHABLE.fwsc","SMC-PAD Pocket_004",2,false)]
for (file, id, n, loader) in files {
    let b = Array(try Data(contentsOf:root.appendingPathComponent(file)))
    let p = try WirelessPackageInfo.parse(b)
    must(p.identity == id && p.chip == "AC636N" && p.members.count == n && p.hasLoader == loader, "wrong package classification \(file)")
    var bad = b; bad[2] ^= 1; reject(bad)
    bad = b; bad[1050] ^= 1; reject(bad)
    reject(Array(b.dropLast()))
    print("PASS: \(id), \(n) members, loader \(loader), corruption rejected")
}
for f in ["STARRYPAD MINI_008_user.fwsc.bin","SMC-PAD Pocket_004_user.fwsc.bin"] { reject(Array(try Data(contentsOf:root.appendingPathComponent(f)))) }
let payload = Array("SMC-PAD Pocket_004".utf8)+[UInt8](repeating:0,count:9)
let frame = [UInt8(0),0x59,0x11,UInt8(payload.count),0,0]+payload+[UInt8(truncatingIfNeeded:~payload.reduce(0){$0+Int($1)})]
for i in 0..<frame.count { let x = try WirelessIdentityProbe.parse(Array(frame.prefix(i))); must(x == nil,"accepted truncated reply") }
let x = try WirelessIdentityProbe.parse(frame); must(x == "SMC-PAD Pocket_004","identity mismatch")
for i in [0,2,frame.count-1] { var bad=frame; bad[i] ^= 1; do { _ = try WirelessIdentityProbe.parse(bad); fatalError("bad identity accepted") } catch {} }
print("PASS: two raw dumps refused; SINCO query, partial frames, checksum, identity tests")
