// SPDX-License-Identifier: GPL-3.0-only
// Independent Swift implementation of the public Jieli OTA 2.2.0 hash-pair algorithm.
// Reference: Jieli-Tech/WeChat-Mini-Program-OTA, commit 6db11194ba53e9f0caf08321bbbd683a7d904d60.
// Public SDK default protocol parameters, not per-device secrets or firmware credentials.
import Foundation

struct JieliHashPair {
    enum Phase { case waiting, verified, complete, failed }
    private(set) var phase: Phase = .waiting
    private let expected: [UInt8]
    let challengeFrame: [UInt8]
    private var buffer: [UInt8] = []
    private var peerChallenge: [UInt8]?
    private var resetSeen = false
    static let resetFrame: [UInt8] = [0xfe,0xdc,0xba,0xc0,0x06,0,2,0xff,1,0xef]
    static let pass: [UInt8] = [2,0x70,0x61,0x73,0x73]
    init(challenge: [UInt8]) throws {
        guard challenge.count == 16 else {throw PadRCSPError("Invalid pairing challenge")}
        challengeFrame = [0] + challenge
        expected = Self.response(challenge)
    }
    static func fresh() throws -> Self {
        var rng = SystemRandomNumberGenerator()
        return try Self(challenge:(0..<16).map { _ in UInt8.random(in:0...255,using:&rng) })
    }
    static let exponent: [UInt8] = {
        var x = 1; var a = [UInt8]()
        for _ in 0..<256 { a.append(UInt8(truncatingIfNeeded:x)); x = (x*45)%257 }
        return a
    }()
    static let logarithm: [UInt8] = {
        var a = [UInt8](repeating:0,count:256)
        for (i,x) in exponent.enumerated() {a[Int(x)] = UInt8(i)}
        return a
    }()
    private static let key: [UInt8] = [6,119,95,135,145,141,212,35,0,93,241,216,207,12,20,43]
    private static let salt: [UInt8] = [17,34,51,51,34,17]
    private static let tweak: [UInt8] = [233,229,223,193,179,167,149,131,233,229,223,193,179,167,149,131]
    private static let permutation = [8,11,12,15,2,1,6,5,10,9,14,13,0,7,4,3]
    private static func xorPosition(_ i: Int) -> Bool {i%4 == 0 || i%4 == 3}
    private static func schedule(_ key: [UInt8]) -> [[UInt8]] {
        var rotating = key + [key.reduce(0,^)]
        var keys = [key]
        for r in 1...16 {
            rotating = rotating.map {($0 << 3) | ($0 >> 5)}
            keys.append((0..<16).map { i in
                let bias = exponent[Int(exponent[(17*(r+1)+i+1)%256])]
                return rotating[(r+i)%17] &+ bias
            })
        }
        return keys
    }
    private static func mix(_ a: inout [UInt8]) {
        for i in stride(from:0,to:16,by:2) {
            let x=a[i],y=a[i+1]; a[i]=x &+ x &+ y; a[i+1]=x &+ y
        }
    }
    private static func encrypt(_ input: [UInt8],_ key: [UInt8],_ modified: Bool) -> [UInt8] {
        let keys=schedule(key); var a=input
        for r in 0..<8 {
            if r==2 && modified {for i in 0..<16 {a[i]=xorPosition(i) ? a[i]^input[i] : a[i]&+input[i]}}
            for i in 0..<16 {
                let x=xorPosition(i) ? a[i]^keys[2*r][i] : a[i]&+keys[2*r][i]
                a[i]=xorPosition(i) ? exponent[Int(x)]&+keys[2*r+1][i] : logarithm[Int(x)]^keys[2*r+1][i]
            }
            for j in 0..<4 {mix(&a);if j<3 {a=permutation.map {a[$0]}}}
        }
        for i in 0..<16 {a[i]=xorPosition(i) ? a[i]^keys[16][i] : a[i]&+keys[16][i]}
        return a
    }
    // Input length is constrained by init and receive; internal tests use 16 bytes.
    static func response(_ challenge: [UInt8]) -> [UInt8] {
        precondition(challenge.count == 16)
        let first=encrypt(challenge,key,false)
        let intermediate=(0..<16).map {(first[$0]^challenge[$0])&+salt[$0%6]}
        var secondKey = key
        for i in 0..<16 {
            let add = i < 8 ? i % 2 == 0 : i % 2 == 1
            secondKey[i] = add ? key[i] &+ tweak[i] : key[i] ^ tweak[i]
        }
        return [1]+encrypt(intermediate,secondKey,true)
    }
    mutating func receive(_ fragment: [UInt8]) throws -> [[UInt8]] {
        do {return try consume(fragment)} catch {phase = .failed;buffer=[];throw error}
    }
    private mutating func consume(_ fragment: [UInt8]) throws -> [[UInt8]] {
        guard phase != .failed,phase != .complete,!fragment.isEmpty,fragment.count <= 256,buffer.count <= 256-fragment.count else {throw PadRCSPError("Invalid hash-pair receive state")}
        buffer += fragment;var out=[[UInt8]]()
        while let type=buffer.first {
            let count:Int
            switch type {
            case 0,1:count=17
            case 2:count=5
            case 0xfe:
                guard !resetSeen,buffer.prefix(min(3,buffer.count)).elementsEqual([UInt8(0xfe),0xdc,0xba].prefix(min(3,buffer.count))) else {throw PadRCSPError("Unexpected pairing reset response")}
                if buffer.count<7 {return out}
                count=8+Int(buffer[5])*256+Int(buffer[6]);guard count>=10,count<=32 else {throw PadRCSPError("Invalid pairing reset response size")}
            default:throw PadRCSPError("Unknown hash-pair frame")
            }
            if buffer.count<count {return out}
            let frame=Array(buffer.prefix(count));buffer.removeFirst(count)
            switch type {
            case 0:
                guard peerChallenge == nil || peerChallenge == frame else {throw PadRCSPError("Unexpected second peer challenge")}
                peerChallenge=frame;out.append(Self.response(Array(frame.dropFirst())))
            case 1:
                guard phase == .waiting,zip(frame,expected).reduce(UInt8(0),{ $0 | ($1.0 ^ $1.1) }) == 0 else {throw PadRCSPError("Jieli hash-pair challenge mismatch")}
                phase = .verified;out.append(Self.pass)
            case 2:
                guard phase == .verified,frame == Self.pass,buffer.isEmpty else {throw PadRCSPError("Jieli hash-pair completion not verified")}
                phase = .complete;return out
            default:
                let p=try PadRCSPPacket.decode(frame)
                guard !p.command,p.opcode==6,p.sequence==255,p.status==0 else {throw PadRCSPError("Pair reset rejected")}
                resetSeen=true
            }
        }
        return out
    }
}
