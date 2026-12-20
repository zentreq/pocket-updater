import Foundation

// Analysis of header-only FDU1 capture records. No USB I/O, frame generation or vendor code execution.
struct BulkTraceReport: Codable {
    struct Record: Decodable {
        let endpoint: UInt8
        let wire_length: Int
        let header_hex: String
        let payload_sha256: String?
        let padding_zero: Bool?
    }
    struct Capture: Decodable {
        let description: String?
        let bulks: [Record]
    }
    struct Chunk: Codable {
        let offset: Int
        let length: Int
        let wireLength: Int
        let sha256: String?
    }
    struct Match: Codable {
        let candidate: String
        let candidateBytes: Int
        let capturedBytes: Int
        let matchingHashes: Int
        let missingHashes: Int
        let mismatchingHashes: Int
        let contiguousOffsets: Bool
        let exactDataPhase: Bool
    }
    let sourceDescription: String
    let traceSHA256: String
    let transferCount: Int
    let outEndpoints: [UInt8]
    let inEndpoints: [UInt8]
    let announcedBytes: Int?
    let finalizedBytes: Int?
    let chunks: [Chunk]
    let acknowledgedDataChunks: Int
    let validStartAcknowledgement: Bool
    let validFinishAcknowledgement: Bool
    let cumulativeAcknowledgementsComplete: Bool
    let observedDataWireLengths: [Int]
    let matchesPinnedChunkSize: Bool
    let paddingWithoutEvidence: Int
    let preambleRecords: Int
    let framingIssues: [String]
    let sequenceIssues: [String]
    let issueCount: Int
    // A structural match is not proof of device acceptance, persistence or recovery.
    let isolatedSessionConsistent: Bool

    func compare(_ candidate: Data, label: String) -> Match {
        var offset=0, matched=0, missing=0, mismatched=0
        var contiguous = !chunks.isEmpty
        for c in chunks {
            if c.offset != offset || c.length == 0 { contiguous=false }
            let end=c.offset+c.length
            if let h=c.sha256 {
                if c.offset >= 0 && end <= candidate.count &&
                    sha256(candidate.subdata(in:c.offset..<end)) == h { matched+=1 }
                else { mismatched+=1 }
            } else { missing+=1 }
            offset+=c.length
        }
        return Match(candidate:label,candidateBytes:candidate.count,capturedBytes:offset,
                     matchingHashes:matched,missingHashes:missing,mismatchingHashes:mismatched,
                     contiguousOffsets:contiguous,
                     exactDataPhase:contiguous && offset == candidate.count && missing == 0 &&
                        mismatched == 0 && matched == chunks.count)
    }

    static func parse(url: URL) throws -> BulkTraceReport {
        let n=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? -1
        guard n > 0 && n <= 16*1024*1024 else { throw ToneError.invalid("Bulk trace must be a JSON file of at most 16 MiB.") }
        return try parse(Data(contentsOf:url))
    }
    static func parse(_ data: Data) throws -> BulkTraceReport {
        guard data.count <= 16*1024*1024 else { throw ToneError.invalid("Bulk trace too large.") }
        let cap=try JSONDecoder().decode(Capture.self,from:data)
        guard !cap.bulks.isEmpty && cap.bulks.count <= 100_000 else { throw ToneError.invalid("Invalid bulk record count.") }
        var outs=Set<UInt8>(), ins=Set<UInt8>(), lengths=Set<Int>()
        var frameProblems:[String]=[], seqProblems:[String]=[], count=0
        func issue(_ index:Int, _ message:String, framing:Bool) {
            count+=1
            if framing && frameProblems.count < 100 { frameProblems.append("Record "+String(index+1)+": "+message) }
            if !framing && seqProblems.count < 100 { seqProblems.append("Record "+String(index+1)+": "+message) }
        }
        func isHex(_ s:String,_ n:Int)->Bool {
            s.utf8.count == n && s.utf8.allSatisfy{ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
        }
        var announced:Int?, finalized:Int?, pending:(command:UInt8,expected:Int)?
        var chunks:[Chunk]=[], cumulative=0, acks=0, paddingUnknown=0, preamble=0
        var startAck=false, finishAck=false
        for (i,r) in cap.bulks.enumerated() {
            guard isHex(r.header_hex,24), r.wire_length >= 12, r.wire_length <= 65547,
                  r.payload_sha256.map({isHex($0,64)}) ?? true else { throw ToneError.invalid("Invalid bulk record "+String(i+1)+": expected complete 12-byte hex header, wire length, optional SHA-256.") }
            let h=bytes(r.header_hex)
            let inbound=(r.endpoint & 0x80) != 0
            if r.endpoint & 0x70 != 0 || r.endpoint & 0x0f == 0 { issue(i,"Invalid endpoint address",framing:true) }
            if inbound { ins.insert(r.endpoint) } else { outs.insert(r.endpoint) }
            if h.prefix(4) != Data("FDU1".utf8) { issue(i,"Unrecognized magic",framing:true); continue }
            let command=h[4], status=h[5], length=Int(h[6]) | (Int(h[7])<<8), value=Int(le32(h,8))
            if inbound {
                if r.wire_length != 12 { issue(i,"Unexpected response length",framing:true) }
                if announced == nil { preamble+=1; continue } // host drains old responses before announcing.
                guard let p=pending else { issue(i,"Response without pending command",framing:false); continue }
                if command != p.command { issue(i,"Response command differs from pending command",framing:false); continue }
                pending=nil
                if status != 0 { issue(i,"Nonzero response status "+String(status),framing:false); continue }
                switch command {
                case 1: startAck=true // host does not compare the returned value for command 1.
                case 2:
                    if value == p.expected { acks+=1 }
                    else { issue(i,"Cumulative acknowledgement differs from expected bytes",framing:false) }
                case 3: finishAck=true // host checks status, not returned value.
                default: issue(i,"Unexpected response command",framing:false)
                }
                continue
            }
            if status != 0 { issue(i,"Nonzero outbound reserved byte",framing:true) }
            if command != 2 && (length != 0 || r.wire_length != 12) { issue(i,"Non-data command has extra bytes",framing:true) }
            if command == 4 && announced == nil {
                preamble+=1
                if value != 0 { issue(i,"Unexpected preamble value",framing:true) }
                continue
            }
            if pending != nil { issue(i,"Missing acknowledgement before next command",framing:false); pending=nil }
            switch command {
            case 1:
                if announced != nil || value == 0 { issue(i,"Repeated or empty announcement",framing:false) }
                if announced == nil { announced=value }
                pending=(1,value)
            case 2:
                if announced == nil || !startAck || finalized != nil { issue(i,"Data outside acknowledged transfer",framing:false) }
                if length == 0 || r.wire_length < length+12 { issue(i,"Missing or truncated declared payload",framing:true) }
                if value != cumulative { issue(i,"Unexpected data offset",framing:false) }
                cumulative+=length
                if let total=announced, cumulative > total { issue(i,"Data exceeds announced byte count",framing:false) }
                if r.wire_length > 12+length {
                    if r.padding_zero == false { issue(i,"Nonzero padding",framing:true) }
                    else if r.padding_zero == nil { paddingUnknown+=1 }
                }
                lengths.insert(r.wire_length)
                chunks.append(Chunk(offset:value,length:length,wireLength:r.wire_length,sha256:r.payload_sha256?.lowercased()))
                pending=(2,cumulative)
            case 3:
                if finalized != nil || announced != value || value != cumulative || acks != chunks.count { issue(i,"Final total or prior acknowledgements inconsistent",framing:false) }
                finalized=value
                pending=(3,value)
            default: issue(i,"Unrecognized command "+String(command),framing:false)
            }
        }
        if pending != nil { issue(cap.bulks.count-1,"Capture ends with an unacknowledged command",framing:false) }
        if lengths.count > 1 { issue(cap.bulks.count-1,"Data wire lengths differ; host path uses fixed padding",framing:true) }
        if let n=lengths.first, !chunks.dropLast().allSatisfy({$0.length == n-12}) {
            issue(cap.bulks.count-1,"Nonfinal data chunk does not fill the observed padded length",framing:true)
        }
        let consistent=count==0 && paddingUnknown==0 && outs.count==1 && ins.count==1 && startAck &&
            finishAck && !chunks.isEmpty && acks==chunks.count && announced==cumulative && finalized==cumulative
        return BulkTraceReport(sourceDescription:cap.description ?? "Unlabeled bulk trace",traceSHA256:sha256(data),
            transferCount:cap.bulks.count,outEndpoints:outs.sorted(),inEndpoints:ins.sorted(),
            announcedBytes:announced,finalizedBytes:finalized,chunks:chunks,acknowledgedDataChunks:acks,
            validStartAcknowledgement:startAck,validFinishAcknowledgement:finishAck,cumulativeAcknowledgementsComplete:!chunks.isEmpty && acks==chunks.count,
            observedDataWireLengths:lengths.sorted(),matchesPinnedChunkSize:!chunks.isEmpty && lengths == Set([2060]) && chunks.dropLast().allSatisfy{$0.length == 2048} && (1...2048).contains(chunks.last?.length ?? 0),paddingWithoutEvidence:paddingUnknown,preambleRecords:preamble,
            framingIssues:frameProblems,sequenceIssues:seqProblems,issueCount:count,isolatedSessionConsistent:consistent)
    }
}
