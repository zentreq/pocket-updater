import Foundation
func must(_ b: Bool,_ text: String) { if !b { fatalError(text) } }
func reject(_ f: () throws -> Void) { do { try f(); fatalError("bad input accepted") } catch {} }
func req(_ off:Int,_ n:Int,_ sn:UInt8=7)->PadRCSPPacket {
    .cmd(0xe5,sn,[UInt8(truncatingIfNeeded:off>>24),UInt8(truncatingIfNeeded:off>>16),UInt8(truncatingIfNeeded:off>>8),UInt8(truncatingIfNeeded:off),UInt8(truncatingIfNeeded:n>>8),UInt8(truncatingIfNeeded:n)])
}
let image=(0..<4096).map {UInt8(truncatingIfNeeded:$0)}
let q=req(128,256)
let wire=try q.encode()
must(wire == [0xfe,0xdc,0xba,0xc0,0xe5,0,7,7,0,0,0,128,1,0,0xef],"documented command framing")
let response = PadRCSPPacket.response(q,[1,2,3]);let bytes=try response.encode()
must(bytes == [0xfe,0xdc,0xba,0,0xe5,0,5,0,7,1,2,3,0xef],"documented response framing")
for i in 0...wire.count { var d=PadRCSPDecoder();let a=try d.append(Array(wire.prefix(i)));let b=try d.append(Array(wire.dropFirst(i))+bytes);must(a+b == [q,response],"split notification") }
for i in [0,3,5,6,wire.count-1] { var bad=wire;bad[i]^=1;reject { _=try PadRCSPPacket.decode(bad) } }
var t=try PadRCSPTransfer(ufw:image,nextSequence:254)
let r=try t.receive(q);must(r==[.response(q,Array(image[128..<384]))],"device pull block")
_=try t.receive(q);must(t.uniqueBytes==256 && t.requestedBytes==512,"retry progress")
_=try t.receive(req(256,512));must(t.uniqueBytes==640,"overlap progress")
let end=try t.receive(req(0,0));must(end==[.response(req(0,0)),.cmd(0xe6,254)],"verify command")
_=try t.receive(.response(end[1],[128]));must(t.phase == .loaderFinished,"loader is not install complete")
reject { _=try t.receive(q) }
var t2=try PadRCSPTransfer(ufw:image)
_=try t2.receive(req(0,4096));let last=try t2.receive(req(0,0));_=try t2.receive(.response(last[1],[0]));must(t2.phase == .firmwareVerified,"device verified status")
for bad in [req(4095,2),req(1,0),req(0,4097),req(0,0),.cmd(0xe7,1)] { var x=try PadRCSPTransfer(ufw:image);reject { _=try x.receive(bad) };must(x.phase == .failed,"failure latched") }
var x=try PadRCSPTransfer(ufw:image);_=try x.receive(req(0,1));let status=try x.receive(req(0,0));reject { _=try x.receive(.response(status[1],[3])) }
// Topology query must terminate without E1/E2/E3 or firmware transfer.
for attrs: [UInt8] in [[3,8,1,0,2,9,0],[3,8,0,0,2,9,1],[2,8,7]] {
    var probe=try RCSPInstallSession(ufw:[],profile:.bleProbe)
    let query=try probe.begin()
    must(query.opcode == 0x03,"read-only target query")
    let replies=try probe.receive(.response(query,attrs))
    must(replies.isEmpty && probe.stage == .topologyRead,"probe must not emit update commands")
}
var single=try RCSPInstallSession(ufw:image)
let feature=try single.begin()
reject { _=try single.receive(.response(feature,[3,8,0,0,2,9,1])) }
must(single.stage == .failed,"single-bank write remains blocked")
let loader=WirelessPackageInfo.Member(name:"ota.bin",type:100,offset:0,length:1,storedCRCMatches:true)
func fake(_ id:String)->WirelessPackageInfo {
    WirelessPackageInfo(identity:id,chip:"AC636N",ufw:[1],members:Array(repeating:loader,count:9),wrapperCount:20)
}
let donor=fake("STARRYPAD MINI_010")
let donorSHA=PadWriteAdmission.official.first(where:{$0.value == donor.identity})!.key
reject {try PadWriteAdmission.check(donor,sha:donorSHA,live:"SMC-PAD Pocket_004",experimentalConfirmed:true)}
try PadWriteAdmission.check(donor,sha:donorSHA,live:"SMC-PAD Pocket_004",experimentalConfirmed:true,crossModelConfirmed:true)
reject {try PadWriteAdmission.check(donor,sha:donorSHA,live:"SMC-PAD Pocket_004",experimentalConfirmed:false,crossModelConfirmed:true)}
reject {try PadWriteAdmission.check(donor,sha:"unknown",live:"SMC-PAD Pocket_004",experimentalConfirmed:true,crossModelConfirmed:true)}
let v100=fake("SMC-PAD Pocket_100")
let v100SHA=PadWriteAdmission.official.first(where:{$0.value == v100.identity})!.key
reject {try PadWriteAdmission.check(v100,sha:v100SHA,live:"STARRYPAD MINI_008",experimentalConfirmed:true,crossModelConfirmed:true)}
try PadWriteAdmission.check(donor,sha:donorSHA,live:"STARRYPAD MINI_008",experimentalConfirmed:false)
print("PASS: topology-only query, unsupported bank rejection, default model restriction, explicit pinned cross-model admission")
print("PASS: RCSP codec, split/coalesced notification, pull transfer, duplicate/overlap accounting, loader vs firmware status, invalid frames, out-of-bounds, premature end, rejection")
if CommandLine.arguments.count > 1 {
    let root=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
    for filename in ["STARRYPAD MINI_010.fwsc","SMC-PAD Pocket_100.fwsc"] {
        let raw=Array(try Data(contentsOf:root.appendingPathComponent(filename)))
        let pkg=try WirelessPackageInfo.parse(raw)
        must(pkg.hasLoader,"official package loader")
        var phase=try PadRCSPTransfer(ufw:pkg.ufw)
        var received=[UInt8]()
        for offset in stride(from:0,to:pkg.ufw.count,by:512) {
            let n=min(512,pkg.ufw.count-offset)
            let packet=req(offset,n,UInt8(truncatingIfNeeded:offset/512))
            let replies=try phase.receive(packet)
            must(replies.count==1 && replies[0].sequence==packet.sequence,"matching sequence")
            let decoded=try PadRCSPPacket.decode(replies[0].encode())
            received += decoded.payload
        }
        must(received==pkg.ufw && phase.uniqueBytes==pkg.ufw.count,"full package transfer exact")
        let done=try phase.receive(req(0,0));_=try phase.receive(.response(done[1],[0]))
        must(phase.phase == .firmwareVerified,"synthetic verified status")
        print("PASS: simulated full UFW transfer \(pkg.identity), \(received.count) bytes")
    }
}
