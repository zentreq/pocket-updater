import Foundation
func require(_ v:Bool,_ m:String){if !v{fatalError(m)}}
var p=ProbeMIDIParser(),out=[ProbeMessage]()
p.feed([0x99,36,0xf8,1,37,127,38],time:0){out.append($0)}
p.feed([0,0xa9,36,44,0xd9,88,0xe9,0,64,0xc9,3,4],time:1){out.append($0)}
require(out.map{$0.kind}==["Clock","Note on","Note on","Note on zero","Poly pressure","Channel pressure","Pitch bend","Program","Program"],"running status and realtime")
require(out[1].bytes==[0x99,36,1] && out[1].channel==10,"channel")
p.feed([0xf0,0,89,0xf8,1],time:2){out.append($0)}
p.feed([2,0xf7,36,100,0x89,36,64],time:3){out.append($0)}
require(out.suffix(3).map{$0.kind}==["Clock","SysEx (length only)","Note off"],"SysEx and running status reset")
require(out[out.count-2].sysexBytes==6,"SysEx length")
p.feed([0x90,1,0xf2,1,2,3,4],time:4){out.append($0)}
require(out.last?.bytes==[0xf2,1,2],"system common cancels running status")
let n=try ProbeNote(channel:10,note:36,velocity:5)
require(n.on==[0x99,36,5] && n.off(real:false)==[0x99,36,0] && n.off(real:true)==[0x89,36,0],"targeted feedback")
do{_=try ProbeNote(channel:17,note:36,velocity:5);fatalError("invalid accepted")}catch{}
var stats=ProbeStatistics()
stats.add(.init(time:0,bytes:[0x99,36,1],sysexBytes:nil));stats.add(.init(time:1,bytes:[0x99,36,127],sysexBytes:nil));stats.add(.init(time:2,bytes:[0x99,36,0],sysexBytes:nil))
require(stats.noteRanges["Ch 10 · Note 36"]?.min==1 && stats.noteRanges["Ch 10 · Note 36"]?.max==127 && stats.noteRanges["Ch 10 · Note 36"]?.count==2,"velocity range excludes release")
print("PASS: probe running status, realtime, pressure, SysEx omission, targeted note and velocity statistics")
