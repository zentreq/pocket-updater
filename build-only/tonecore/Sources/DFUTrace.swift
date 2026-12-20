import Foundation

// Offline analysis of a captured or simulated USB control-transfer trace.
// This type does not open USB interfaces or execute any supplied request.
struct DFUTraceReport: Codable {
    struct Count: Codable, Identifiable {
        var id: String { name }
        let name: String
        let count: Int
    }
    let sourceDescription: String
    let transferCount: Int
    let requestCounts: [Count]
    let statusCounts: [Count]
    let states: [Count]
    let downloadDataBlocks: Int
    let downloadDataBytes: Int
    let zeroLengthDownloads: Int
    let outboundPayloadHashes: Int
    let shortStatusResponses: Int
    let statusErrors: Int
    let maximumReportedPollMilliseconds: Int
    let lastStatusState: String?
    let traceSHA256: String
    struct DownloadBlock: Codable {
        let value: UInt16
        let interface: UInt16
        let byteCount: Int
        let sha256: String?
    }
    let blocks: [DownloadBlock]
    // Only describes the NanoCore-style value >= 2 data phase. No PD200 transport assumption.
    struct Match: Codable {
        let candidate: String
        let byteCount: Int
        let capturedBytes: Int
        let contiguousBlockNumbers: Bool
        let singleInterface: Bool
        let missingHashes: Int
        let matchingHashes: Int
        let mismatchingHashes: Int
        let exactDataPhase: Bool
    }
    func compare(_ candidate: Data, label: String) -> Match {
        var offset = 0, missing = 0, matched = 0, mismatched = 0
        for b in blocks {
            let end = offset + b.byteCount
            if let h = b.sha256 {
                if end <= candidate.count && sha256(candidate.subdata(in: offset..<end)) == h.lowercased() { matched += 1 }
                else { mismatched += 1 }
            } else { missing += 1 }
            offset = end
        }
        let contiguous = !blocks.isEmpty && blocks.enumerated().allSatisfy { i,b in Int(b.value) == i+2 }
        let sameInterface = !blocks.isEmpty && Set(blocks.map{$0.interface}).count == 1
        return Match(candidate:label,byteCount:candidate.count,capturedBytes:offset,
                     contiguousBlockNumbers:contiguous,singleInterface:sameInterface,
                     missingHashes:missing,matchingHashes:matched,mismatchingHashes:mismatched,
                     exactDataPhase:contiguous && sameInterface && offset == candidate.count && missing == 0 && mismatched == 0 && matched == blocks.count)
    }
    func compareFirmware(_ f: Firmware) -> [Match] {
        [compare(f.signed,label:"Complete signed FMU"), compare(f.payload,label:"Decoded application")]
    }
    struct Capture: Decodable {
        let description: String?
        let control_count: Int?
        let controls: [Control]
    }
    struct Control: Decodable {
        let type: UInt8
        let request: UInt8
        let value: UInt16
        let index: UInt16
        let length: UInt16
        let timeout: UInt32?
        let out_sha256: String?
        let response: Response?
    }
    enum Response: Decodable {
        case bytes([UInt8])
        case text(String)
        init(from decoder: Decoder) throws {
            let c=try decoder.singleValueContainer()
            if let bytes=try? c.decode([UInt8].self) { self = .bytes(bytes) }
            else { self = .text(try c.decode(String.self)) }
        }
    }
    static let stateNames = ["appIDLE","appDETACH","dfuIDLE","dfuDNLOAD_SYNC","dfuDNBUSY","dfuDNLOAD_IDLE","dfuMANIFEST_SYNC","dfuMANIFEST","dfuMANIFEST_WAIT_RESET","dfuUPLOAD_IDLE","dfuERROR"]
    static func parse(url: URL) throws -> DFUTraceReport {
        let n=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? -1
        guard n > 0, n <= 16*1024*1024 else { throw ToneError.invalid("Trace must be a JSON file of at most 16 MiB.") }
        return try parse(Data(contentsOf:url))
    }
    static func parse(_ data: Data) throws -> DFUTraceReport {
        guard data.count <= 16*1024*1024 else { throw ToneError.invalid("Trace too large.") }
        let capture=try JSONDecoder().decode(Capture.self,from:data)
        guard !capture.controls.isEmpty, capture.controls.count <= 100_000, capture.control_count == nil || capture.control_count == capture.controls.count else { throw ToneError.invalid("Invalid control-transfer count.") }
        var requests:[String:Int]=[:], statuses:[String:Int]=[:], states:[String:Int]=[:]
        var blocks=0, total=0, empty=0, hashes=0, short=0, errors=0, poll=0
        var last:String?
        var blockEvidence:[DownloadBlock]=[]
        for c in capture.controls {
            let label=String(format:"%02X / %02X",c.type,c.request)
            requests[label,default:0]+=1
            if let h=c.out_sha256 {
                guard h.utf8.count==64, h.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { throw ToneError.invalid("Invalid outbound SHA-256 field.") }
                hashes+=1
            }
            if c.type==0x21 && c.request==1 {
                if c.length==0 { empty+=1 }
                else if c.value>=2 {
                    blocks+=1; total+=Int(c.length)
                    blockEvidence.append(DownloadBlock(value:c.value,interface:c.index,byteCount:Int(c.length),sha256:c.out_sha256))
                }
            }
            if c.type==0xa1 && c.request==3 {
                if case .bytes(let b)? = c.response, b.count==6 {
                    let status=String(format:"0x%02X",b[0])
                    statuses[status,default:0]+=1
                    if b[0] != 0 { errors+=1 }
                    poll=max(poll,Int(b[1]) | Int(b[2])<<8 | Int(b[3])<<16)
                    let state=Int(b[4]) < stateNames.count ? stateNames[Int(b[4])] : "Unknown("+String(b[4])+")"
                    states[state,default:0]+=1; last=state
                } else { short+=1 }
            }
        }
        func list(_ d:[String:Int])->[Count] { d.keys.sorted().map{Count(name:$0,count:d[$0]!)} }
        return DFUTraceReport(sourceDescription:capture.description ?? "Unlabeled trace",transferCount:capture.controls.count,requestCounts:list(requests),statusCounts:list(statuses),states:list(states),downloadDataBlocks:blocks,downloadDataBytes:total,zeroLengthDownloads:empty,outboundPayloadHashes:hashes,shortStatusResponses:short,statusErrors:errors,maximumReportedPollMilliseconds:poll,lastStatusState:last,traceSHA256:sha256(data),blocks:blockEvidence)
    }
}
