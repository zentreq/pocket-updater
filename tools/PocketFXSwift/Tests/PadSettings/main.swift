import Foundation
func require(_ b:Bool,_ s:String){if !b{fatalError(s)}}
func reject(_ f:()throws->Void){do{try f();fatalError("Unexpected acceptance")}catch{}}
for layout in PadPresetLayout.allCases{
    var data=[UInt8](repeating:0,count:layout.total)
    for p in 0..<4{for i in 0..<112{
        let a=p*layout.profileSize+i*layout.stride
        data[a+1]=9;data[a+2]=UInt8(i+4);data[a+4]=127;data[a+8]=255
    }}
    let original=try PadSettingsDocument(layout:layout,bytes:data)
    var edit=original
    try edit.setRGB([255,255,255],profile:0,record:32)
    let diff=try edit.changes(from:original)
    require(diff.count==1 && diff[0].0==32*layout.stride+5 && diff[0].1==[255,255,255],"RGB location")
    let wire=try PadSettingsUSB.rgbRequest(layout:layout,address:diff[0].0,rgb:diff[0].1)
    let decoded=OTA.parse(wire)!
    require(decoded.command==0x22 && decoded.payload[0]==5 && OTA.le(decoded.payload,1,4)==diff[0].0 && Array(decoded.payload.suffix(3))==[255,255,255],"logical region 5 write")
    reject{_=try PadSettingsUSB.rgbRequest(layout:layout,address:0,rgb:[1,2,3])}
    reject{_=try PadSettingsUSB.rgbRequest(layout:layout,address:layout.profileSize-3,rgb:[1,2,3])}
    reject{_=try PadSettingsUSB.readRequest(region:0,address:0,length:3)}
    var changed=data;changed[2]=77
    let bad=try PadSettingsDocument(layout:layout,bytes:changed)
    reject{_=try bad.changes(from:original)}
    reject{_=try PadSettingsDocument(layout:layout,bytes:[UInt8](repeating:255,count:layout.total))}
    let single=try PadSettingsDocument.open(edit.profile(0))
    require(single.count==1 && single.rgb(profile:0,record:32)==[255,255,255],"export/import")
    var dst=original;try dst.importColors(single,profile:1)
    require(dst.rgb(profile:1,record:32)==[255,255,255] && dst.note(profile:1,record:32)==36,"color-only import")
    var all=original
    try all.setProfileRGB([255,255,255],profile:2)
    require(try all.changes(from:original).count==112,"all RGB fields in selected profile only")
    for p in 0..<4 {for i in 0..<112 {
        require(all.rgb(profile:p,record:i)==(p==2 ? [255,255,255] : [0,0,0]),"profile isolation")
    }}
    var entire=original
    try entire.setAllRGB([19,83,207])
    let allDiff=try entire.changes(from:original)
    require(allDiff.count==448 && allDiff.allSatisfy{$0.1 == [19,83,207]},"arbitrary colour all four presets")
    var singleBulk=try PadSettingsDocument.open(original.profile(0))
    try singleBulk.setAllRGB([19,83,207])
    require(singleBulk.count==1 && singleBulk.rgb(profile:0,record:111)==[19,83,207],"single file bulk")
    reject{try entire.setAllRGB([1,2])}
    require(PadPresetLayout.pocket.fileExtension=="spp","Pocket export extension")
    require(original.bytes==data,"original preserved")
}
for pattern in PadLEDPattern.allCases {
    let frames=try pattern.rgbFrames(color:[255,255,255])
    require(frames.count==pattern.frameCount && frames.allSatisfy{$0.count==16},"animation frame dimensions")
    require(pattern.levels(frame:0)==pattern.levels(frame:pattern.frameCount),"animation loop")
    require(pattern.levels(frame:-1)==pattern.levels(frame:pattern.frameCount-1),"negative frame normalization")
    require(frames.allSatisfy{$0.allSatisfy{$0.count==3 && $0[0]==$0[1] && $0[1]==$0[2]}},"white remains monochrome")
    let tinted=try pattern.rgbFrames(color:[0,100,255])
    require(tinted.allSatisfy{$0.allSatisfy{$0[0]==0 && $0[1]<=100}},"colour intensity bounds")
    reject{_=try pattern.rgbFrames(color:[1,2])}
}
require(PadPresetLayout.forIdentity("SMC-PAD Pocket_100")==nil,"legacy V100 write admission unchanged")
require(PadPresetLayout.forReadIdentity("SMC-PAD Pocket_100") == .pocket,"explicit V100 read layout")
do {
    let layout=PadPresetLayout.pocket
    var bytes=[UInt8](repeating:0,count:layout.total)
    for p in 0..<4 {for i in 0..<112 {
        let a=p*layout.profileSize+i*layout.stride
        bytes[a+1]=9;bytes[a+2]=UInt8(i+4);bytes[a+4]=127;bytes[a+8]=255
    }}
    let original=try PadSettingsDocument(layout:layout,bytes:bytes)
    let reference=try PadSettingsDocument.open(original.profile(0))
    let selected=Detected(port:DevicePort(source:1,destination:2,name:"Pad Private · SMC-PAD Pocket"),identity:"SMC-PAD Pocket_100")
    var single=original;try single.setRGB([255,255,255],profile:0,record:32)
    reject{_=try PadSettingsUSB.validateRGBAdmission(selected,original:original,edited:single)}
    require(try PadSettingsUSB.validateRGBAdmission(selected,original:original,edited:single,vendorReference:reference).count==1,"one V100 field admitted with exact reference")
    var multi=single;try multi.setRGB([10,20,30],profile:0,record:33)
    reject{_=try PadSettingsUSB.validateRGBAdmission(selected,original:original,edited:multi,vendorReference:reference)}
    var wrong=reference;try wrong.setRGB([1,2,3],profile:0,record:0)
    reject{_=try PadSettingsUSB.validateRGBAdmission(selected,original:original,edited:single,vendorReference:wrong)}
}
print("PASS: mini-pad layout, RGB address/packet, same-layout export/import, refusal of non-RGB writes and unknown format")
