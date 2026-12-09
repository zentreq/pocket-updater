// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CryptoKit

func check(_ condition:Bool,_ message:String) {if !condition {fatalError(message)}}
func reject(_ message:String,_ action:()throws->Void) {
    do {try action();fatalError("Expected rejection: "+message)} catch {}
}
func sha(_ data:Data)->String {SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
func package(_ input:FirmwareInput,_ expected:String = "") throws -> FirmwarePackage {
    try input.verified(expectedSHA:expected,hash:{sha(Data($0))})
}
let digest="8821af5045646b35e671ae328d8e94dfa6f4ffa885c8e392a03532de47e32852"
let filename="fomajam-bt-0.1.12.fwsc"
let link="https://github.com/konsumer/fomajam/releases/download/v0.1.12/"+filename
let source=try GitHubFirmwareSource.parse(link)
check(source.owner=="konsumer" && source.repository=="fomajam" && source.tag=="v0.1.12" && source.assetName==filename,"asset URL")
check(source.apiURL.absoluteString=="https://api.github.com/repos/konsumer/fomajam/releases/tags/v0.1.12","tag API URL")
for path in ["latest","latest/download/"+filename] {
    let s=try GitHubFirmwareSource.parse("https://github.com/konsumer/fomajam/releases/"+path)
    check(s.tag==nil && s.apiURL.path.hasSuffix("/releases/latest"),"latest route")
}
let page=try GitHubFirmwareSource.parse("https://github.com/konsumer/fomajam/releases/tag/v0.1.12?utm_source=chatgpt.com#assets")
check(page.assetName==nil && page.tag==source.tag,"release page with tracking/fragment")
let slash=try GitHubFirmwareSource.parse("https://github.com/o/r/releases/tag/release%2Fv1")
check(slash.tag=="release/v1" && slash.apiURL.absoluteString.hasSuffix("release%2Fv1"),"encoded tag")
for url in ["http://github.com/konsumer/fomajam/releases/latest","https://github.com.evil.test/o/r/releases/latest","https://user@github.com/o/r/releases/latest","https://github.com:444/o/r/releases/latest","https://github.com/o/r/blob/main/a.fwsc"] {
    reject("unsupported URL") {_=try GitHubFirmwareSource.parse(url)}
}
for text in [digest,digest.uppercased(),"sha256:"+digest," SHA256: "+digest.uppercased()+"\n"] {
    check(try FirmwareInput.pastedDigest(text)==digest,"GitHub/bare uppercase SHA")
}
for text in ["bf21d39","sha256:"+String(digest.prefix(20))+"…",digest+"\n"+digest,"sha512:"+digest] {
    reject("malformed/truncated SHA") {_=try FirmwareInput.pastedDigest(text)}
}
guard let fixture=ProcessInfo.processInfo.environment["POCKET_FOMAJAM_FIXTURE"] else {fatalError("FOMAJAM release fixture required")}
let raw=try Data(contentsOf:URL(fileURLWithPath:fixture))
check(raw.count==610132 && sha(raw)==digest,"real official FOMAJAM BT release")
let input=FirmwareInput(name:filename,bytes:raw,checksums:[])
reject("unknown file requires external SHA") {_=try package(input)}
let approved=try package(input,"sha256:"+digest.uppercased())
check(approved.product=="FM-1_961" && approved.fm1Candidate && approved.fm1Approved && approved.trusted,"actual FOMAJAM profile")
check(approved.loaderHash==FirmwarePackage.fomajamLoaderSHA,"actual reviewed FOMAJAM loader")
check(approved.permits("FM-1_926") && approved.permits("FM-1_97010301") && approved.permits("ota-FM-1_900"),"KARMA/PlayLoop/own-loader targets")
check(!approved.permits("Pocket AMP_105") && !approved.permits("SMK-37_961") && !approved.permits("STARRYPAD MINI_010"),"family isolation")
reject("wrong manual SHA") {_=try package(input,String(repeating:"0",count:64))}
let conflicting=FirmwareInput(name:filename,bytes:raw,checksums:[String(repeating:"0",count:64)])
reject("manual SHA cannot override manifest mismatch") {_=try package(conflicting,digest)}

// Recompute all container CRCs after editing a payload: this must still fail the
// loader/layout allowlist even when the pasted full-file hash is correct.
func changedEntry(_ raw:Data,type:Int,edit:(inout [UInt8])->Void)->Data {
    var logical=[UInt8]()
    for i in 0..<20 {logical+=raw[i*48..<i*48+47]};logical+=raw[960...]
    var header=FirmwarePackage.decode(Array(logical[0..<64]))
    let count=OTA.le(header,8,2)
    for i in 0..<count {
        let at=64+i*80;var entry=FirmwarePackage.decode(Array(logical[at..<at+80]))
        if OTA.le(entry,0,2) != type {continue}
        let offset=OTA.le(entry,8,4),size=OTA.le(entry,12,4)
        var data=Array(logical[offset..<offset+size]);edit(&data)
        logical.replaceSubrange(offset..<offset+size,with:data)
        let crc=FirmwarePackage.crc(data);entry[4]=UInt8(crc&255);entry[5]=UInt8(crc>>8)
        logical.replaceSubrange(at..<at+80,with:FirmwarePackage.decode(entry))
    }
    let tableCRC=FirmwarePackage.crc(Array(logical[64..<64+count*80]));header[2]=UInt8(tableCRC&255);header[3]=UInt8(tableCRC>>8)
    let headerCRC=FirmwarePackage.crc(Array(header.dropFirst(2)));header[0]=UInt8(headerCRC&255);header[1]=UInt8(headerCRC>>8)
    logical.replaceSubrange(0..<64,with:FirmwarePackage.decode(header))
    var result=Array(raw)
    for i in 0..<20 {result.replaceSubrange(i*48..<i*48+47,with:logical[i*47..<i*47+47])}
    result.replaceSubrange(960..<result.count,with:logical[940...]);return Data(result)
}
let badLoader=changedEntry(raw,type:100){$0[100]^=1}
reject("unreviewed loader with matching full-file checksum") {_=try package(FirmwareInput(name:filename,bytes:badLoader,checksums:[]),sha(badLoader))}
let badLayout=changedEntry(raw,type:0){$0[0x4000+128]^=1}
reject("invalid protected geometry with matching full-file checksum") {_=try package(FirmwareInput(name:filename,bytes:badLayout,checksums:[]),sha(badLayout))}
var keyboard=Array(raw);let keyboardID=Array("SMK-37_961".utf8)
for i in 0..<20 {keyboard[i*48+47]=i<keyboardID.count ? keyboardID[i]+UInt8(i+1) : 125}
let keyboardData=Data(keyboard)
reject("keyboard firmware cannot be checksum-approved as FM-1") {_=try package(FirmwareInput(name:"keyboard.fwsc",bytes:keyboardData,checksums:[]),sha(keyboardData))}

let temp=FileManager.default.temporaryDirectory.appendingPathComponent("Pocket-import-"+UUID().uuidString)
try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:false)
defer {try? FileManager.default.removeItem(at:temp)}
let fw=temp.appendingPathComponent(filename);try raw.write(to:fw)
let fileInput=try FirmwareInput.open(fw)
check(try package(fileInput,digest).product=="FM-1_961","standalone file plus pasted SHA")
try Data((digest+"  "+filename+"\n").utf8).write(to:temp.appendingPathComponent("SHA256SUMS"))
let zip=temp.appendingPathComponent("fomajam.zip"),process=Process()
process.executableURL=URL(fileURLWithPath:"/usr/bin/zip");process.currentDirectoryURL=temp;process.arguments=["-q",zip.path,filename,"SHA256SUMS"]
try process.run();process.waitUntilExit();check(process.terminationStatus==0,"create checksum ZIP")
check(try package(FirmwareInput.open(zip)).product=="FM-1_961","real FOMAJAM checksum ZIP import")
try FileManager.default.removeItem(at:temp.appendingPathComponent("SHA256SUMS"))
let bareZip=temp.appendingPathComponent("bare.zip"),bareProcess=Process()
bareProcess.executableURL=URL(fileURLWithPath:"/usr/bin/zip");bareProcess.currentDirectoryURL=temp;bareProcess.arguments=["-q",bareZip.path,filename]
try bareProcess.run();bareProcess.waitUntilExit()
let bare=try FirmwareInput.open(bareZip)
reject("bare ZIP still requires external checksum") {_=try package(bare)}
check(try package(bare,digest).fm1Approved,"bare ZIP plus manual firmware SHA")

func metadata(_ digestValue:Any = "sha256:"+digest,url:String = link,assetName:String = filename,second:Bool = false)->Data {
    let item:[String:Any]=["id":123,"name":assetName,"size":raw.count,"digest":digestValue,"state":"uploaded","browser_download_url":url]
    let list=second ? [item,item] : [item]
    return try! JSONSerialization.data(withJSONObject:["tag_name":"v0.1.12","draft":false,"assets":list])
}
let catalog=try GitHubFirmwareCatalog.load(source,fetch:{url,max in check(url==source.apiURL && max==1024*1024,"metadata route/limit");return metadata()})
let download=try catalog.download(catalog.assets[0],fetch:{url,max in check(url.absoluteString==link && max==raw.count,"asset route/limit");return raw})
check(try package(download).fm1Approved && download.checksums==[digest],"GitHub API digest authorizes exact downloaded firmware")
let missing=try GitHubFirmwareCatalog.parse(metadata(NSNull()),source:source)
let noDigest=try missing.download(missing.assets[0],fetch:{_,_ in raw})
reject("missing GitHub digest requires pasted SHA") {_=try package(noDigest)}
check(try package(noDigest,digest).fm1Approved,"manual fallback when GitHub has no digest")
reject("duplicate assets") {_=try GitHubFirmwareCatalog.parse(metadata(second:true),source:source)}
reject("foreign repository download URL") {_=try GitHubFirmwareCatalog.parse(metadata(url:link.replacingOccurrences(of:"konsumer",with:"other")),source:source)}
reject("wrong tag") {_=try GitHubFirmwareCatalog.parse(metadata(url:link.replacingOccurrences(of:"v0.1.12",with:"v0.1.11")),source:source)}
reject("malformed API checksum") {_=try GitHubFirmwareCatalog.parse(metadata("sha256:abc"),source:source)}
reject("download size mismatch") {_=try catalog.download(catalog.assets[0],fetch:{_,_ in Data([1])})}
let mismatched=try GitHubFirmwareCatalog.parse(metadata(String(repeating:"0",count:64)),source:source)
let mismatchedInput=try mismatched.download(mismatched.assets[0],fetch:{_,_ in raw})
reject("API digest mismatch") {_=try package(mismatchedInput)}

final class MockHTTP:URLProtocol {
    static var status=200,body=Data(),declaredSize:Int?
    override class func canInit(with request:URLRequest)->Bool {true}
    override class func canonicalRequest(for request:URLRequest)->URLRequest {request}
    override func startLoading() {
        let headers=Self.declaredSize.map{["Content-Length":String($0)]} ?? [:]
        let response=HTTPURLResponse(url:request.url!,statusCode:Self.status,httpVersion:"HTTP/1.1",headerFields:headers)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
func network(_ maximum:Int) throws -> Data {
    let configuration=URLSessionConfiguration.ephemeral;configuration.protocolClasses=[MockHTTP.self]
    return try GitHubFirmwareHTTP.fetch(source.apiURL,maximum,configuration:configuration)
}
MockHTTP.body=Data([1,2,3]);MockHTTP.declaredSize=3
check(try network(3)==MockHTTP.body,"bounded HTTP success")
MockHTTP.declaredSize=4;reject("oversized HTTP content length") {_=try network(3)}
MockHTTP.declaredSize=nil;MockHTTP.body=Data(repeating:1,count:4);reject("oversized chunked response") {_=try network(3)}
MockHTTP.status=403;reject("rate-limited API") {_=try network(3)}
MockHTTP.status=404;reject("HTTP error") {_=try network(3)}
for url in ["http://github.com/file","https://github.com.evil.test/file","https://user@github.com/file","https://127.0.0.1/file"] {
    check(!GitHubFirmwareHTTP.permitted(URL(string:url)!),"redirect host restrictions")
}
check(GitHubFirmwareHTTP.permitted(URL(string:"https://release-assets.githubusercontent.com/file")!),"official CDN permitted")
print("PASS: actual FOMAJAM FWSC/ZIP, pasted and GitHub SHA-256, metadata/download limits, HTTP errors, loader/layout and device-family guards; no device writes.")
