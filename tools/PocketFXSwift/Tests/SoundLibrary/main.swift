// SPDX-License-Identifier: GPL-3.0-only
import Foundation

func check(_ condition: Bool, _ label: String) {
    if !condition { fatalError(label) }
}
func rejects(_ label: String, _ work: () throws -> Void) {
    do { try work(); fatalError("Expected rejection: " + label) } catch { }
}
for f in SoundPresetFormat.allCases {
    var bytes = Data(repeating: 0, count: f.size)
    if f == .tank {
        bytes.replaceSubrange(0..<2, with: [0xA5,0x5A])
    } else {
        let at = f.count*f.stride
        bytes.replaceSubrange(at..<at+8, with: "PATCHEND".utf8)
        if f.named { bytes.replaceSubrange(0..<4, with: "Test".utf8) }
    }
    let rows = try SoundLibrary.presets(bytes, format: f)
    check(rows.count == f.count, "record count")
    check(rows.last?.offset == f.prefix+(f.count-1)*f.stride, "record offset")
    check(rows.first?.candidateName == (f.named ? "Test" : nil), "candidate name")
    rejects("short file") { _ = try SoundLibrary.presets(bytes.dropLast(), format: f) }
    bytes[f == .tank ? 0 : f.count*f.stride] = 0xFF
    rejects("bad signature") { _ = try SoundLibrary.presets(bytes, format: f) }
}
var bank = Data(repeating: 0, count: 8197)
bank.replaceSubrange(0..<8, with: [65,77,52,0,84,101,115,116])
bank.replaceSubrange(4096..<4100, with: [67,65,66,0])
bank.replaceSubrange(8192..<8197, with: [65,77,50,0,255])
bank.replaceSubrange(100..<104, with: [65,77,51,0])
let marks = try SoundLibrary.markers(bank)
check(marks.map { $0.offset } == [0,4096,8192], "aligned markers")
check(marks.map { $0.kind } == ["AM4","CAB","AM2"], "marker types")
check(marks.first?.candidateName == "Test" && marks.last?.candidateName == nil, "marker names")
rejects("empty bank") { _ = try SoundLibrary.markers(Data()) }
rejects("oversize bank") { _ = try SoundLibrary.markers(Data(repeating: 0, count: SoundLibrary.maxBytes+1)) }
let changes = try SoundLibrary.differingBytes(Data([1,2]),Data([1,3]))
check(changes == 1, "byte diff")
rejects("unequal bank lengths") { _ = try SoundLibrary.differingBytes(Data([1]),Data([1,2])) }
check(URM1000MIDI.controls.count == 31 && Set(URM1000MIDI.controls.map { $0.0 }).count == 31, "31 documented CCs")
let pc = try URM1000MIDI.program(channel: 1, address: 138)
check(pc == [[0xB0,0,127],[0xC0,10]], "banked example")
let last = try URM1000MIDI.program(channel: 16, address: 255)
check(last == [[0xBF,0,127],[0xCF,127]], "channel boundary")
let first = try URM1000MIDI.program(channel: 1, address: 0)
check(first == [[0xB0,0,0],[0xC0,0]], "explicit bank zero")
let cc = try URM1000MIDI.control(channel: 1, cc: 49, value: 64)
check(cc == [0xB0,0x31,0x40], "master example")
rejects("undocumented CC") { _ = try URM1000MIDI.control(channel: 1, cc: 38, value: 127) }
rejects("invalid value") { _ = try URM1000MIDI.control(channel: 1, cc: 49, value: 128) }
rejects("invalid channel") { _ = try URM1000MIDI.program(channel: 0, address: 0) }
rejects("invalid address") { _ = try URM1000MIDI.program(channel: 1, address: 256) }
// Optional local fixtures: format index and path pairs. Never required in public CI.
let args = Array(CommandLine.arguments.dropFirst())
check(args.count % 2 == 0, "fixture arguments must be pairs")
for i in stride(from: 0, to: args.count, by: 2) {
    let path = args[i+1]
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    if args[i] == "markers" {
        let found = try SoundLibrary.markers(data)
        check(!found.isEmpty, "no markers: " + path)
        print("markers \(found.count): \(URL(fileURLWithPath: path).lastPathComponent)")
    } else {
        guard let n = Int(args[i]), SoundPresetFormat.allCases.indices.contains(n) else { fatalError("bad fixture format") }
        let f = SoundPresetFormat.allCases[n]
        let rows = try SoundLibrary.presets(data, format: f)
        check(rows.count == f.count, "fixture count")
        print("records \(rows.count): \(URL(fileURLWithPath: path).lastPathComponent)")
    }
}
print("Sound library tests passed.")
