import Foundation
func require(_ v:Bool,_ m:String){if !v{fatalError(m)}}
func hex(_ s:String)->Data {Data(s.split(separator:" ").map{UInt8($0,radix:16)!})}
func reject(_ f:()throws->Void){do{try f();fatalError("Unexpected acceptance")}catch{}}
let info=hex("00 59 23 48 00 00 07 00 00 00 00 40 00 00 53 50 59 44 01 04 ff 00 a5 03 00 00 e0 1f 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 ff 00 00 00 00 00 00 00 01 00 00 00 00 00 00 00 08 00 00 00 03 00 00 00 c2")
let host=hex("00 59 23 30 00 00 07 00 06 00 00 28 00 00 42 48 43 46 01 00 00 82 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 34")
let centralWrite=hex("00 59 22 30 00 00 07 00 06 00 00 28 00 00 42 48 43 46 01 00 00 81 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 35")
let centralRead=hex("00 59 23 30 00 00 07 00 06 00 00 28 00 00 42 48 43 46 01 00 00 81 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 35")
let ack=hex("00 59 00 01 00 00 00 ff")
let peer=hex("00 59 23 49 00 00 07 40 06 00 00 41 00 00 42 48 50 52 01 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 44")
var c=V100ManagementSession(.role(.central))
require(c.request==hex("00 59 23 08 00 00 07 00 00 00 00 40 00 00 b8"),"INFO request")
try c.accept(info)
require(c.snapshot.capacity==8160 && c.snapshot.capabilities==933,"INFO observed fields")
try c.accept(host)
require(c.request==centralWrite,"captured Central request")
try c.accept(ack);try c.accept(centralRead);try c.accept(peer)
require(c.complete && c.snapshot.role == .central,"Central readback")
var original=V100ManagementSession(.original);try original.accept(info)
require(original.request==hex("00 59 22 1c 00 00 07 00 00 00 00 14 00 00 53 50 59 43 01 03 ff 00 00 00 00 00 00 00 00 00 00 00 00 00 a2"),"captured original command")
try original.accept(ack);try original.accept(info);require(original.complete,"original readback")
var unsupported=V100ManagementSession(.role(.peripheral));reject{try unsupported.accept(info)}
var bad=V100ManagementSession(.refresh)
var corrupted=info;corrupted[corrupted.count-1] ^= 1;reject{try bad.accept(corrupted)}
reject{try bad.accept(host)}
var nonblank=V100ManagementSession(.role(.auto));try nonblank.accept(info)
var named=host;named[22]=65;named[named.count-1]=UInt8(truncatingIfNeeded:Int(named[named.count-1])-65)
reject{try nonblank.accept(named)}
print("PASS: capture-derived management INFO, Central and original commands, readback and admission")
