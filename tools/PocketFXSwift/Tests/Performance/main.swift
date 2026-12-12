import Foundation
func require(_ v:Bool,_ m:String){if !v{fatalError(m)}}
func msg(_ b:[UInt8])->ProbeMessage{.init(time:0,bytes:b,sysexBytes:nil)}
let map=try PerformanceMap(channel:10,notes:(36...51).map{String($0)}.joined(separator:","),velocity:5)
require(map.message(0,on:true)==[0x99,36,5] && map.message(15,on:false)==[0x99,51,0],"mapped LED")
require(map.index([0x99,51,100])==15 && map.index([0x90,51,100])==nil,"channel mapping")
do{_=try PerformanceMap(channel:10,notes:Array(repeating:"36",count:16).joined(separator:","),velocity:5);fatalError("duplicate notes accepted")}catch{}
for i in 0..<32 {let f=PerformancePattern.chase.frame(step:i,panels:2);require(f.count==2 && f.flatMap{$0}.filter{$0}.count==1,"one chase light")}
require(PerformancePattern.chase.frame(step:4,panels:2)[1][0],"cross-panel chase")
for i in 0..<14 {require(PerformancePattern.scanner.frame(step:i,panels:2).flatMap{$0}.filter{$0}.count==4,"scanner one column")}
var merge=PerformanceMerge()
require(merge.process(msg([0x99,36,100]),source:0,clockSource:nil)==[[0x99,36,100]],"first note")
require(merge.process(msg([0x99,36,90]),source:1,clockSource:nil).isEmpty,"second owner")
require(merge.process(msg([0x89,36,0]),source:0,clockSource:nil).isEmpty,"first release")
require(merge.process(msg([0x99,36,0]),source:1,clockSource:nil)==[[0x89,36,0]],"final release")
require(merge.process(msg([0xf8]),source:1,clockSource:0).isEmpty,"duplicate clock")
require(merge.process(msg([0xf8]),source:0,clockSource:0)==[[0xf8]],"selected clock")
require(merge.process(msg([0xb9,64,127]),source:0,clockSource:nil).isEmpty,"sustain gated")
require(merge.process(msg([0xb9,123,0]),source:0,clockSource:nil).isEmpty,"channel mode gated")
_=merge.process(msg([0x99,37,100]),source:0,clockSource:nil)
require(merge.release()==[[0x89,37,0]] && merge.release().isEmpty,"targeted cleanup")
print("PASS: performance note mapping, dual-panel patterns, merged note ownership, clock filter and targeted cleanup")
