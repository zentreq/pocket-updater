// SPDX-License-Identifier: GPL-3.0-only
import Foundation

func check(_ value:Bool,_ reason:String) {if !value {fatalError(reason)}}
let ghr=JieliROMRoute.profile("GHR-AMBIENT-0.11 R01")!
let pro=JieliROMRoute.profile("TANK PRO_040")!
check(ghr.rom==JieliROMRoute.wl82 && ghr.normal==[JieliROMRoute.customUSB],"GHR route")
check(pro.rom==JieliROMRoute.wl83 && pro.needsTankProInputs,"Pro route")
check(JieliROMRoute.profile("TANK-Bv2_099")?.rom==JieliROMRoute.wl82,"B v2")
check(JieliROMRoute.profile("TANK-B2_099")?.rom==JieliROMRoute.wl82,"B v2 alias")
check(JieliROMRoute.profile("FM-1_015")?.normal==Set([JieliROMRoute.fm1USB]),"FM1")
for id in ["GHR-AMBIENT-0.12 R01","GHR-AMBIENT-0.11 RZ1","TANK PRO_038","TANK-Gv2_100","ota-FM-1_900","SMC-PAD Pocket_100","STARRYPAD MINI_008","Pocket AMP_817","WL82UBOOT1.00","Unknown"] {
    check(JieliROMRoute.profile(id)==nil,"Unexpected software entry for "+id)
}
check(JieliROMRoute.softKey==[0xf0,0x22,0x24,0x35,0x7d,0xf7],"Exact recovery key")
let normal=JieliUSBDevice(id:JieliROMRoute.customUSB,location:9)
let rom=JieliUSBDevice(id:JieliROMRoute.wl82,location:9)
let other=JieliUSBDevice(id:JieliROMRoute.wl82,location:10)
let wrong=JieliUSBDevice(id:JieliROMRoute.wl83,location:9)
let unknown=JieliUSBDevice(id:JieliUSBID(vendor:0x4c4a,product:0xabcd),location:9)
check(ghr.preflight([normal])==9,"Unique preflight")
check(ghr.preflight([])==nil && ghr.preflight([rom,normal])==nil && ghr.preflight([normal,normal])==nil,"Ambiguous or existing ROM preflight")
check(ghr.preflight([JieliUSBDevice(id:normal.id,location:0)])==nil,"Missing location")
check(ghr.inspect([normal],at:9,midiCount:1) == .waiting,"Normal still running")
check(ghr.inspect([],at:9,midiCount:0) == .waiting,"Disconnected")
check(ghr.inspect([rom],at:9,midiCount:1) == .waiting,"Stale MIDI")
check(ghr.inspect([normal,rom],at:9,midiCount:0) == .waiting,"Stale normal descriptor")
check(ghr.inspect([rom],at:9,midiCount:0) == .arrived,"Expected ROM same location")
check(ghr.inspect([other],at:9,midiCount:0) == .conflict,"Wrong port")
check(ghr.inspect([wrong],at:9,midiCount:0) == .conflict,"Wrong family")
check(ghr.inspect([rom,other],at:9,midiCount:0) == .conflict,"Two ROMs")
check(ghr.inspect([unknown],at:9,midiCount:0) == .conflict,"Unknown PID")
check(JieliROMRoute.describe([other,rom]).contains("2 · ROM VID/PID candidate"),"Inventory counts")
check(ghr.inspect([rom],at:9,midiCount:2) == .conflict,"Unexpected MIDI pair")
check(ghr.inspect([rom,JieliUSBDevice(id:normal.id,location:10)],at:9,midiCount:0) == .conflict,"Unexpected normal USB location")
print("JieLi ROM entry policy tests passed; simulated USB inventory only.")


for id in ["Galaxia_002","Galaxia_004","ELEMENTAL PRO_001","ELEMENTAL PRO_004"] {
    guard let route=JieliROMRoute.profile(id) else {fatalError("Missing stereo pedal ROM route")}
    check(route.rom==JieliROMRoute.wl82 && route.normal==[JieliROMRoute.fm1USB],"Stereo pedal WL82 route")
    let usb=JieliUSBDevice(id:JieliROMRoute.fm1USB,location:9)
    check(route.preflight([usb])==9 && route.preflight([usb,usb])==nil,"Shared VID/PID must be unique")
}
check(JieliROMRoute.profile("SDK-Galaxia_900")?.normal==[JieliROMRoute.galaxiaSDKUSB],"SDK test ID route")
check(JieliROMRoute.profile("USB Composite Device")==nil && JieliROMRoute.profile("ota-SDK-Galaxia_900")==nil,"USB label and loader not model evidence")

check(JieliROMRoute.describe([JieliUSBDevice(id:JieliROMRoute.galaxiaSDKUSB,location:1)]).contains("Galaxia SDK application or update loader"),"SDK USB shown in diagnostics")

// HUSH-I Pro uses the shared normal-mode USB ID; never infer its model from USB alone.
let hush=JieliROMRoute.profile("HUSH-I-PRO_056")!
check(hush.rom==JieliROMRoute.wl82 && hush.normal==[JieliROMRoute.fm1USB],"HUSH experimental WL82 route")
let hushUSB=JieliUSBDevice(id:JieliROMRoute.fm1USB,location:17)
check(hush.preflight([hushUSB])==17,"HUSH single USB preflight")
check(hush.preflight([hushUSB,hushUSB])==nil,"HUSH ambiguous USB blocked")
check(hush.inspect([JieliUSBDevice(id:JieliROMRoute.wl82,location:17)],at:17,midiCount:0) == .arrived,"HUSH ROM at bound location")
check(hush.inspect([JieliUSBDevice(id:JieliROMRoute.wl82,location:18)],at:17,midiCount:0) == .conflict,"HUSH ROM at wrong location blocked")
check(JieliROMRoute.profile("HUSH-I-PRO_057")==nil,"Unreviewed HUSH version blocked")
