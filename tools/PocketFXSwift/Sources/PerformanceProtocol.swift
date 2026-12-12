// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct PerformanceMap:Equatable {
    let channel:Int
    let notes:[Int]
    let velocity:Int
    init(channel:Int,notes:String,velocity:Int)throws {
        let n=notes.split(separator:",",omittingEmptySubsequences:false).compactMap{Int($0.trimmingCharacters(in:.whitespacesAndNewlines))}
        guard notes.split(separator:",",omittingEmptySubsequences:false).count==16,n.count==16,
              Set(n).count==16,n.allSatisfy({(0...127).contains($0)}),
              (1...16).contains(channel),(1...127).contains(velocity) else {
            throw ProbeError("Each pad needs 16 distinct MIDI notes (0–127), a channel (1–16) and an observed nonzero palette value.")
        }
        self.channel=channel;self.notes=n;self.velocity=velocity
    }
    func message(_ index:Int,on:Bool)->[UInt8] {
        [0x90|UInt8(channel-1),UInt8(notes[index]),on ? UInt8(velocity):0]
    }
    func index(_ bytes:[UInt8])->Int? {
        guard bytes.count==3,Int(bytes[0]&15)+1==channel,[UInt8(0x80),0x90].contains(bytes[0]&0xf0) else{return nil}
        return notes.firstIndex(of:Int(bytes[1]))
    }
}

enum PerformancePattern:String,CaseIterable {
    case chase="32-pad chase",wave="Wave",checker="Checkerboard",scanner="Scanner",all="All lit"
    func frame(step:Int,panels:Int)->[[Bool]] {
        let n=max(1,min(2,panels)),width=4*n,t=max(0,step)
        return (0..<n).map {panel in
            (0..<16).map {i in
                let x=panel*4+i%4,y=i/4
                switch self {
                case .chase:return y*width+x==t%(16*n)
                case .wave:return (x+y+t)%width==0
                case .checker:return (x+y+t)%2==0
                case .scanner:
                    let phase=t%(2*width-2)
                    return x==min(phase,2*width-2-phase)
                case .all:return true
                }
            }
        }
    }
}

// Merge notes from independent sources without releasing a note that another
// source still owns. No SysEx, system common, channel mode, or sustain messages.
// Clock/transport may come from only one explicitly chosen source.
struct PerformanceMerge {
    struct Key:Hashable {let channel:UInt8;let note:UInt8}
    private var owners:[Key:Set<Int>]=[:]
    mutating func process(_ m:ProbeMessage,source:Int,clockSource:Int?)->[[UInt8]] {
        let b=m.bytes
        guard m.sysexBytes==nil,let s=b.first else{return []}
        if [UInt8(0xf8),0xfa,0xfb,0xfc].contains(s) {return source==clockSource && b.count==1 ? [b]:[]}
        guard s>=0x80,s<0xf0,b.dropFirst().allSatisfy({$0<128}) else{return []}
        switch s&0xf0 {
        case 0x80,0x90:
            guard b.count==3 else{return []}
            let k=Key(channel:s&15,note:b[1]),on=(s&0xf0)==0x90 && b[2]>0
            var set=owners[k] ?? []
            if on {
                let first=set.isEmpty
                set.insert(source);owners[k]=set
                return first ? [b]:[]
            }
            guard set.remove(source) != nil else{return []}
            if set.isEmpty {owners.removeValue(forKey:k);return [[0x80|k.channel,k.note,0]]}
            owners[k]=set;return []
        case 0xa0,0xe0:return b.count==3 ? [b]:[]
        case 0xd0,0xc0:return b.count==2 ? [b]:[]
        case 0xb0:
            // No sustain/sostenuto/hold, pedals or channel-mode messages in initial merge.
            return b.count==3 && b[1]<120 && !(64...69).contains(b[1]) ? [b]:[]
        default:return []
        }
    }
    mutating func release()->[[UInt8]] {
        let result=owners.keys.sorted{a,b in a.channel==b.channel ? a.note<b.note:a.channel<b.channel}.map{[0x80|$0.channel,$0.note,0]}
        owners.removeAll();return result
    }
}
