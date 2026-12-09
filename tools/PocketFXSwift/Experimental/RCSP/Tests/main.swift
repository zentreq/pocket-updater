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
// Public SDK sequence: eligibility starts loader data directly, E6=0x80 routes,
 // reconnect must be same peer + mandatory loader, then E3 and final verification.
func prepareSingle(_ loader: UInt8, mac:[UInt8]? = nil) throws -> (RCSPInstallSession,[PadRCSPPacket]) {
    var a=try RCSPInstallSession(ufw:image,profile:.bleSingleBank)
    let f=try a.begin()
    var attrs:[UInt8]=[3,8,0,loader,2,9,0]
    if let mac=mac {attrs += [8,17,1] + mac}
    let info=try a.receive(.response(f,attrs))
    must(info.count == 1 && info[0].opcode == 0xe1,"single-bank file info")
    let eligible=try a.receive(.response(info[0],[0,0,0,0,0,0]))
    must(eligible.count == 1 && eligible[0].opcode == 0xe2 && eligible[0].payload == [0],"BLE eligibility")
    let after=try a.receive(.response(eligible[0],[0]))
    return (a,after)
}
var (sb,first)=try prepareSingle(1)
must(first.isEmpty && sb.stage == .transfer,"loader pull without E3")
let block=try sb.receive(req(8,16))
must(block == [.response(req(8,16),Array(image[8..<24]))],"loader bytes exact")
let lEnd=try sb.receive(req(0,0))
let route=try sb.receive(.response(lEnd[1],[128]))
must(route.count == 1 && route[0].opcode == 0x0b && route[0].payload == [0,0],"BLE route after loader")
let ack=try sb.receive(.response(route[0],[0]))
must(ack.isEmpty && sb.stage == .awaitingReconnect,"wait for reconnect; no data")
var foreign=sb
reject {_=try foreign.resumeAfterReconnect(samePeer:false)}
var ordinary=sb
let ordinaryQuery=try ordinary.resumeAfterReconnect(samePeer:true)
reject {_=try ordinary.receive(.response(ordinaryQuery,[3,8,0,0,2,9,0]))}
let fresh=try sb.resumeAfterReconnect(samePeer:true)
must(fresh.opcode == 0x03,"fresh topology query")
let enter=try sb.receive(.response(fresh,[3,8,0,0,2,9,1]))
must(enter.count == 1 && enter[0].opcode == 0xe3,"mandatory loader enters")
_=try sb.receive(.response(enter[0],[0]))
_=try sb.receive(req(0,image.count))
let fEnd=try sb.receive(req(0,0))
_=try sb.receive(.response(fEnd[1],[0]))
must(sb.stage == .verified,"second stage firmware verified")
let reboot=try sb.reboot()
must(reboot.opcode == 0xe7,"final reboot")
var (direct,directRoute)=try prepareSingle(0)
must(directRoute.count == 1 && directRoute[0].opcode == 0x0b,"existing loader route")
reject {_=try direct.receive(.response(directRoute[0],[1]))}
let mac:[UInt8]=[1,2,3,4,5,6]
let marker:[UInt8]=[0x41,0x54,0x4f,0x4c,0x4a]
let adv:[UInt8]=[0x34,0x12]+marker+[0x77]+Array(mac.reversed())
must(RCSPInstallSession.loaderAddress(adv) == mac,"vendor ATOLJ address reversal")
must(RCSPInstallSession.loaderAddress(Array(adv.dropLast())) == nil,"truncated address rejected")
must(RCSPInstallSession.loaderAddress(adv+adv) == nil,"ambiguous marker rejected")
var (byMac,macRoute)=try prepareSingle(0,mac:mac)
must(macRoute[0].payload == [0,1],"vendor new-route flag with original MAC")
_=try byMac.receive(.response(macRoute[0],[1]))
must(byMac.stage == .awaitingReconnect && byMac.reconnectAddress == mac,"address-bound handoff")
let macQuery=try byMac.resumeAfterReconnect(samePeer:true)
reject {_=try byMac.receive(.response(macQuery,[3,8,0,0,2,9,1,8,17,1,6,5,4,3,2,1]))}
var (premature,_)=try prepareSingle(1)
_=try premature.receive(req(0,1))
let pEnd=try premature.receive(req(0,0))
reject {_=try premature.receive(.response(pEnd[1],[0]))}
var (refused,refusedRoute)=try prepareSingle(0)
reject {_=try refused.receive(.response(refusedRoute[0],[2]))}
print("PASS: single-bank loader, route, same-peer gate, mandatory topology, final transfer and refusal tests")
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
