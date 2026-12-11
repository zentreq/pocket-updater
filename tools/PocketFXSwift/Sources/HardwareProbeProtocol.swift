// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct ProbeMessage:Codable,Equatable {
    let time:Double
    let bytes:[UInt8]
    let sysexBytes:Int?
    var kind:String {
        guard let s=bytes.first else{return "Unknown"}
        if sysexBytes != nil {return "SysEx (length only)"}
        switch s {
        case 0x80...0x8f:return "Note off"
        case 0x90...0x9f:return bytes.count==3 && bytes[2]==0 ? "Note on zero":"Note on"
        case 0xa0...0xaf:return "Poly pressure"
        case 0xb0...0xbf:return "CC"
        case 0xc0...0xcf:return "Program"
        case 0xd0...0xdf:return "Channel pressure"
        case 0xe0...0xef:return "Pitch bend"
        case 0xf8:return "Clock"
        case 0xfa:return "Start"
        case 0xfb:return "Continue"
        case 0xfc:return "Stop"
        default:return "System"
        }
    }
    var channel:Int? {guard let s=bytes.first,s>=0x80,s<0xf0 else{return nil};return Int(s&15)+1}
    var hex:String {bytes.map{String(format:"%02X",$0)}.joined(separator:" ")}
}
struct ProbeMIDIParser {
    private var running:UInt8?
    private var pending:[UInt8]=[]
    private var remaining=0
    private var sysex:Int?
    mutating func feed(_ input:[UInt8],time:Double,emit:(ProbeMessage)->Void) {
        for b in input {
            if b>=0xf8 {
                emit(.init(time:time,bytes:[b],sysexBytes:nil));continue
            }
            if let count=sysex {
                if b==0xf7 {
                    emit(.init(time:time,bytes:[0xf0,0xf7],sysexBytes:min(count+1,1_000_000)));sysex=nil;continue
                }
                if b<0x80 {sysex=min(count+1,1_000_000);continue}
                sysex=nil // interrupted SysEx; do not pretend it was complete
            }
            if b>=0x80 {
                pending=[];remaining=0
                if b==0xf0 {running=nil;sysex=1;continue}
                if b<0xf0 {running=b;remaining=(b&0xe0)==0xc0 ? 1:2}
                else {
                    running=nil
                    switch b {case 0xf1,0xf3:remaining=1;case 0xf2:remaining=2;default:remaining=0}
                }
                pending=[b]
                if remaining==0 {emit(.init(time:time,bytes:pending,sysexBytes:nil));pending=[]}
            } else {
                if pending.isEmpty {
                    guard let s=running else{continue}
                    pending=[s];remaining=(s&0xe0)==0xc0 ? 1:2
                }
                pending.append(b);remaining-=1
                if remaining==0 {emit(.init(time:time,bytes:pending,sysexBytes:nil));pending=[]}
            }
        }
    }
}
struct ProbeNote:Codable,Equatable {
    let channel:Int
    let note:Int
    let velocity:Int
    init(channel:Int,note:Int,velocity:Int)throws {
        guard (1...16).contains(channel),(0...127).contains(note),(1...127).contains(velocity) else{throw ProbeError("MIDI channel/note/velocity out of range")}
        self.channel=channel;self.note=note;self.velocity=velocity
    }
    var on:[UInt8] {[0x90|UInt8(channel-1),UInt8(note),UInt8(velocity)]}
    func off(real:Bool)->[UInt8] {[(real ? 0x80:0x90)|UInt8(channel-1),UInt8(note),0]}
}
struct ProbeError:LocalizedError {
    let message:String
    init(_ message:String){self.message=message}
    var errorDescription:String?{message}
}
struct ProbeStatistics:Codable {
    var counts:[String:Int]=[:]
    var noteRanges:[String:Range]=[:]
    struct Range:Codable {var min:Int;var max:Int;var count:Int}
    mutating func add(_ m:ProbeMessage) {
        counts[m.kind,default:0]+=1
        guard m.kind=="Note on",let ch=m.channel,m.bytes.count==3 else{return}
        let key="Ch \(ch) · Note \(m.bytes[1])",v=Int(m.bytes[2])
        var r=noteRanges[key] ?? Range(min:v,max:v,count:0)
        r.min=Swift.min(r.min,v);r.max=Swift.max(r.max,v);r.count+=1
        noteRanges[key]=r
    }
}
struct ProbeObservation:Codable {
    let time:Double
    let endpoint:String
    let uniqueID:Int32
    let channel:Int
    let note:Int
    let velocity:Int
    let realNoteOff:Bool
    let result:String
}
