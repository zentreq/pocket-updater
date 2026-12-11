import Foundation
func require(_ value:Bool,_ message:String){if !value{fatalError(message)}}
func reject(_ f:()throws->Void){do{try f();fatalError("Unexpected acceptance")}catch{}}
let candidate=Data("SPY1".utf8)+Data(repeating:0,count:44)
let image=try ScriptImageInspection(candidate)
require(image.bytes.count==48 && image.headerHex.hasPrefix("53 50 59 31"),"candidate inspection")
require(image.crc32==0x778be58b,"CRC32 reference")
reject{_=try ScriptImageInspection(Data("SPY1".utf8))}
reject{_=try ScriptImageInspection(Data(repeating:0,count:48))}
reject{_=try ScriptImageInspection(Data("SPY1".utf8)+Data(repeating:0,count:ScriptImageInspection.maxBytes))}
let raw="""
[{"elapsed":0,"direction":"RX","connection":3,"generation":0,"attribute":66,"command":35,"payload":"5350594400","size":5,"markers":["SPYD"]},{"elapsed":1,"direction":"RX","connection":3,"generation":0,"attribute":66,"command":35,"payload":"5350594401","size":5,"markers":["SPYD"]}]
"""
let c=try ManagementCapture(Data(raw.utf8))
require(c.frames.count==2 && c.frames[0].markers==["SPYD"],"capture magic")
require(c.histogram.contains("cmd 23: 2"),"histogram")
require(ManagementCapture.compare(c.frames[0],c.frames[1]).contains("0004: 00 → 01"),"byte difference")
reject{_=try ManagementCapture(Data(raw.replacingOccurrences(of:"\"size\":5",with:"\"size\":4").utf8))}
reject{_=try ManagementCapture(Data(raw.replacingOccurrences(of:"5350594400",with:"53505944zz").utf8))}
reject{_=try ManagementCapture(Data(raw.replacingOccurrences(of:"\"command\":35",with:"\"command\":256").utf8))}
require(try ManagementCapture(Data("[]".utf8)).frames.isEmpty,"empty capture")
print("PASS: offline SPY1 candidate screening, full-file CRC fingerprint, bounded capture decoding and comparison")
