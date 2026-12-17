import Foundation
func check(_ value:Bool,_ what:String){if !value{fatalError(what)}}
func reject(_ f:()throws->Void){do{try f();fatalError("Unexpected success")}catch{}}
check(StudioFirmwareProfile.tankPro(mode:"Lumen").supports(.rig),"Lumen rig capability")
check(!StudioFirmwareProfile.tankPro(mode:"TANK PRO_040").supports(.rig),"Stock does not advertise Lumen rig")
check(!StudioFirmwareProfile.tankPro(mode:"Lumen").supports(.nam),"No fabricated NAM transfer capability")
check(StudioFirmwareProfile.tankPro(mode:"WL83 ROM").supports(.prctInstall),"ROM install candidate")
check(try! Wire.checkedSlot([0,2,1,1,2,50,60],index:0).count==7,"Variable length slot")
check(try! Wire.checkedSlot([0,0,0,0,0],index:0).count==5,"Empty slot")
reject{_ = try Wire.checkedSlot([0,2,1,1,2,50],index:0)}
reject{_ = try Wire.checkedSlot([1,0,0,0,0],index:0)}
check(PRCTInstaller.hardwareWritesEnabled,"Standard build must offer guarded PRCT installation")
check(Wire.recovery==[0xf0,0x22,0x24,0x35,0x7d,0xf7],"Recovery vector")
let raw=Array(UInt8.min...UInt8.max)
check(Wire.pack(Wire.pack(raw,widthIn:8,widthOut:7),widthIn:7,widthOut:8)==raw,"7-bit encoding")
let p=[UInt8(0),0xff,0x10,0x88]
let wire=Wire.stock(0x23,p)
check(Wire.stockReply(wire,command:0x23)==p,"Stock roundtrip")
check(Wire.stockReply(wire,command:0x11)==nil,"Wrong stock command")
var corrupt=wire;corrupt[corrupt.count-3] ^= 1
check(Wire.stockReply(corrupt,command:0x23)==nil,"Corrupt reply")
check(try! Wire.lumen(0,id:1)==[0xf0,0x7d,0x4f,0x58,0x38,1,1,0,0xf7],"HELLO vector")
let reply:[UInt8]=[0xf0,0x7d,0x4f,0x58,0x78,1,1,0,0,3,14,0xf7]
check(try! Wire.lumenReply(reply,op:0,id:1)==[3,14],"Reply matching")
check(try! Wire.lumenReply(reply,op:0,id:2)==nil,"Wrong request ID")
var error=reply;error[8]=5;reject{_ = try Wire.lumenReply(error,op:0,id:1)}
var s=Splitter();check(s.receive([0xf0,1,2]).isEmpty,"Split prefix");check(s.receive([0xf8,3,0xf7])==[[0xf0,1,2,3,0xf7]],"Split suffix")
check(PRCT.crc(Array("123456789".utf8)[...])==0x31c3,"CRC vector")
var plain=[UInt8](repeating:0xff,count:PRCT.size-PRCT.appStart)
func set(_ at:Int,_ n:Int,_ count:Int){plain.replaceSubrange(at..<at+count,with:Wire.le(n,count))}
func name(_ at:Int,_ s:String){let b=Array(s.utf8)+[0];plain.replaceSubrange(at..<at+b.count,with:b)}
let area=0x200,app=0x120,cfg=0x180
for i in app..<cfg {plain[i]=UInt8(truncatingIfNeeded:i)}
for i in cfg..<area {plain[i]=0x42}
set(4,0x18000120,4);set(8,area,4);name(16,"app_area_head")
set(36,app,4);set(40,cfg-app,4);name(48,"app.bin");set(34,PRCT.crc(plain[app..<cfg]),2);set(32,PRCT.crc(plain[34..<64]),2)
set(68,cfg,4);set(72,area-cfg,4);name(80,"cfg_tool.bin");set(66,PRCT.crc(plain[cfg..<area]),2);set(64,PRCT.crc(plain[66..<96]),2)
set(2,PRCT.crc(plain[32..<area]),2);set(0,PRCT.crc(plain[2..<32]),2)
let b=Data([UInt8](repeating:0xff,count:PRCT.appStart)+PRCT.plain(plain))
let r=try PRCT.inspect(b,reference:b)
check(r.appSize==cfg-app && r.stockCompatible && r.changedSectors==0,"PRCT fixture")
var broken=b;broken[PRCT.appStart+app] ^= 1;reject{_ = try PRCT.inspect(broken,reference:b)}
reject{_ = try PRCT.inspect(Data(),reference:nil)}
if CommandLine.arguments.count==3 {
 let img=try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
 let stock=try TankProPhysical.stock(Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2])))
 let report=try PRCT.inspect(img,reference:stock.primary)
 check(report.sha==PRCT.sampleSHA && report.appSize==1161680 && report.changedSectors==284 && report.stockCompatible,"Uploaded image fixture")
 print(report.description)
}
print("Studio offline tests passed")
