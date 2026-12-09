// SPDX-License-Identifier: GPL-3.0-only
// Transport-independent RCSP data phase. See README for upstream protocol evidence.
// This type emits packets for a caller-owned session; it does not connect to hardware,
// authenticate, negotiate update mode, or grant permission to write a device.
import Foundation

struct PadRCSPError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
struct PadRCSPPacket: Equatable {
    let command: Bool, responseRequired: Bool
    let opcode: UInt8, sequence: UInt8
    let status: UInt8? // response only
    let payload: [UInt8]
    static let maxPayload = 4096
    func encode() throws -> [UInt8] {
        guard command == (status == nil), command || !responseRequired,
              payload.count <= Self.maxPayload else { throw PadRCSPError("Invalid RCSP packet") }
        let body = (command ? [sequence] : [status!,sequence]) + payload
        let flags: UInt8 = command ? (responseRequired ? 0xc0 : 0x80) : 0
        return [0xfe,0xdc,0xba,flags,opcode,UInt8(body.count >> 8),UInt8(body.count & 255)] + body + [0xef]
    }
    static func decode(_ data: [UInt8]) throws -> PadRCSPPacket {
        guard data.count >= 9, data.count <= maxPayload+10, data.prefix(3) == [0xfe,0xdc,0xba], data.last == 0xef else { throw PadRCSPError("Invalid RCSP frame") }
        let flags = data[3], command = flags & 0x80 != 0, required = flags & 0x40 != 0
        let size = Int(data[5]) * 256 + Int(data[6]), minSize = command ? 1 : 2
        guard flags & 0x3f == 0, command || !required, size >= minSize, size <= maxPayload+minSize, data.count == 8+size else { throw PadRCSPError("RCSP length or flags") }
        return PadRCSPPacket(command:command,responseRequired:required,opcode:data[4],sequence:data[command ? 7 : 8],status:command ? nil : data[7],payload:Array(data[(7+minSize)..<(data.count-1)]))
    }
    static func cmd(_ opcode: UInt8, _ sn: UInt8, _ data: [UInt8] = []) -> PadRCSPPacket {
        PadRCSPPacket(command:true,responseRequired:true,opcode:opcode,sequence:sn,status:nil,payload:data)
    }
    static func response(_ request: PadRCSPPacket, _ data: [UInt8] = []) -> PadRCSPPacket {
        PadRCSPPacket(command:false,responseRequired:false,opcode:request.opcode,sequence:request.sequence,status:0,payload:data)
    }
    static func be(_ data: ArraySlice<UInt8>) -> Int { data.reduce(0) { ($0 << 8) | Int($1) } }
}

// A streaming decoder for CoreBluetooth notifications or HID fragments. No resync
// by silently ignoring arbitrary data; bad framing invalidates the session.
struct PadRCSPDecoder {
    private var pending: [UInt8] = []
    mutating func append(_ fragment: [UInt8]) throws -> [PadRCSPPacket] {
        guard fragment.count <= 8192, pending.count <= 8192-fragment.count else { pending=[]; throw PadRCSPError("RCSP receive limit") }
        pending += fragment
        var packets: [PadRCSPPacket] = []
        do {
            while !pending.isEmpty {
                guard pending.prefix(min(3,pending.count)).elementsEqual(([0xfe,0xdc,0xba] as [UInt8]).prefix(min(3,pending.count))) else { throw PadRCSPError("RCSP stream framing") }
                if pending.count < 7 { break }
                let size=Int(pending[5])*256+Int(pending[6])
                guard size >= 1, size <= PadRCSPPacket.maxPayload+2 else { throw PadRCSPError("RCSP stream length") }
                if pending.count < size+8 { break }
                packets.append(try PadRCSPPacket.decode(Array(pending.prefix(size+8))))
                pending.removeFirst(size+8)
            }
        } catch { pending=[]; throw error }
        return packets
    }
}

// Call only after an external reviewed session authenticates the selected physical
// target and establishes transfer mode. UFW is the immutable de-interleaved image,
// NOT the FWSC wrapper or flash dump. Each phase has its own termination status.
struct PadRCSPTransfer {
    enum Phase: Equatable { case transferring, awaitingStatus(UInt8), loaderFinished, firmwareVerified, failed }
    private(set) var phase: Phase = .transferring
    private(set) var requestedBytes = 0
    private(set) var uniqueBytes = 0
    private(set) var reportedTotal: Int? = nil
    private(set) var reportedCurrent: Int? = nil
    private let image: [UInt8]
    private var seen: [Bool]
    private var sequence: UInt8
    private var requests = 0
    init(ufw: [UInt8], nextSequence: UInt8 = 0) throws {
        guard !ufw.isEmpty, ufw.count <= 16*1024*1024 else { throw PadRCSPError("Invalid UFW extent") }
        image=ufw; seen=[Bool](repeating:false,count:ufw.count); sequence=nextSequence
    }
    mutating func receive(_ packet: PadRCSPPacket) throws -> [PadRCSPPacket] {
        do { return try handle(packet) } catch { phase = .failed; throw error }
    }
    private mutating func handle(_ packet: PadRCSPPacket) throws -> [PadRCSPPacket] {
        if case .awaitingStatus(let sn)=phase {
            guard !packet.command, packet.opcode==0xe6, packet.sequence==sn, packet.status==0, packet.payload.count==1 else { throw PadRCSPError("Unexpected firmware verification response") }
            switch packet.payload[0] {
            case 0x80: phase = .loaderFinished // reconnect required; not firmware complete
            case 0: phase = .firmwareVerified // device verification only; restart not yet observed
            default: throw PadRCSPError("Device verification rejected: \(packet.payload[0])")
            }
            return []
        }
        guard phase == .transferring, packet.command else { throw PadRCSPError("Packet outside transfer phase") }
        requests+=1
        guard requests <= 100000 else { throw PadRCSPError("Too many RCSP requests") }
        switch packet.opcode {
        case 0xe8:
            guard [4,8].contains(packet.payload.count) else { throw PadRCSPError("Invalid progress report") }
            let total=PadRCSPPacket.be(packet.payload.prefix(4)), current=packet.payload.count==8 ? PadRCSPPacket.be(packet.payload.suffix(4)) : 0
            guard total > 0, total <= image.count, current <= total else { throw PadRCSPError("Progress report outside image") }
            reportedTotal=total;reportedCurrent=current
            return packet.responseRequired ? [.response(packet)] : []
        case 0xe5:
            guard packet.responseRequired, packet.payload.count==6 else { throw PadRCSPError("Invalid data request") }
            let offset=PadRCSPPacket.be(packet.payload.prefix(4)), size=PadRCSPPacket.be(packet.payload.suffix(2))
            if offset==0 && size==0 {
                guard uniqueBytes>0 else { throw PadRCSPError("Premature end of data phase") }
                let sn=sequence;sequence &+= 1;phase = .awaitingStatus(sn)
                return [.response(packet),.cmd(0xe6,sn)]
            }
            guard size>0, size<=PadRCSPPacket.maxPayload, offset<=image.count, size<=image.count-offset,
                  requestedBytes <= image.count*8-size else { throw PadRCSPError("Firmware request outside authorized UFW") }
            requestedBytes+=size
            for i in offset..<offset+size where !seen[i] { seen[i]=true;uniqueBytes+=1 }
            return [.response(packet,Array(image[offset..<offset+size]))]
        default: throw PadRCSPError("Unsupported command in firmware transfer")
        }
    }
}
