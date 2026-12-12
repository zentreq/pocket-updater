// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AppKit
import CryptoKit
import UniformTypeIdentifiers

struct SoundLibraryView: View {
    private enum Mode: String, CaseIterable {
        case presets = "Presets"
        case models = "Amp / cabinet markers"
    }

    @State private var mode = Mode.presets
    @State private var format = SoundPresetFormat.tank
    @State private var filename = ""
    @State private var bytes: Data?
    @State private var rows: [SoundPresetRow] = []
    @State private var markers: [SoundBankMarker] = []
    @State private var status = "Choose a local factory bank. No device connection is used."
    @State private var comparison = ""
    @State private var channel = 1
    @State private var address = 0
    @State private var cc = 49
    @State private var value = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            inspectionCard
            midiCard
        }
    }

    private var inspectionCard: some View {
        Card(title: "Sound library · offline", symbol: "square.stack") {
            Text("Inspect locally extracted factory banks. Geometry and marker matches do not establish device compatibility. No import to hardware, conversion, or firmware writes.").foregroundColor(.secondary)
            Picker("Resource type", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.onChange(of: mode) { _ in inspect() }
            if mode == .presets {
                Picker("Record format", selection: $format) {
                    ForEach(SoundPresetFormat.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.onChange(of: format) { _ in inspect() }
                Text(format.confidence).font(.caption).foregroundColor(.secondary)
            }
            HStack {
                Button("Open local bank…") { chooseBank(compare: false) }
                Button("Compare equal-sized bank…") { chooseBank(compare: true) }.disabled(bytes == nil)
                Button("Clear") { clear() }.disabled(bytes == nil)
            }
            if let data = bytes {
                ValueRow(key: "File", value: filename)
                ValueRow(key: "Bytes", value: String(data.count))
                ValueRow(key: "SHA-256", value: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
            }
            Text(status).textSelection(.enabled)
            if !comparison.isEmpty { Text(comparison).textSelection(.enabled) }
            if !rows.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(rows) { row in
                            HStack {
                                Text(String(format: "%03d", row.index)).monospacedDigit()
                                Text(row.candidateName ?? "—")
                                Spacer()
                                Text(String(format: "0x%06X", row.offset)).monospacedDigit()
                            }.font(.system(size: 12, design: .monospaced))
                        }
                    }
                }.frame(maxHeight: 260)
                Text("Indices are zero-based. Names are printable prefix candidates, not decoded effect parameters.").font(.caption).foregroundColor(.secondary)
            }
            if !markers.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(markers) { marker in
                            HStack {
                                Text(String(format: "0x%06X", marker.offset)).monospacedDigit()
                                Text(marker.kind)
                                Text(marker.candidateName ?? "—")
                                Spacer()
                            }.font(.system(size: 12, design: .monospaced))
                        }
                    }
                }.frame(maxHeight: 260)
            }
        }
    }

    private var midiCard: some View {
        Card(title: "URM-1000 · MIDI reference", symbol: "music.note.list") {
            Text("Offline calculator based on the documented URM-1000 map. Not a Tank Pro map. Program addresses 0–255 do not imply that all slots exist. Nothing is transmitted.").foregroundColor(.secondary)
            Stepper("MIDI channel: \(channel)", value: $channel, in: 1...16)
            Stepper("Preset address: \(address)", value: $address, in: 0...255)
            let pc = (try? URM1000MIDI.program(channel: channel, address: address)) ?? []
            Text(pc.map { URM1000MIDI.hex($0) }.joined(separator: "\n")).font(.system(.body, design: .monospaced)).textSelection(.enabled)
            Picker("Control", selection: $cc) {
                ForEach(URM1000MIDI.controls.map { $0.0 }, id: \.self) { number in
                    Text("CC\(number) · \(URM1000MIDI.controls.first(where: { $0.0 == number })?.1 ?? "")").tag(number)
                }
            }
            Stepper("Value: \(value)", value: $value, in: 0...127)
            let message = (try? URM1000MIDI.control(channel: channel, cc: cc, value: value)) ?? []
            Text(URM1000MIDI.hex(message)).font(.system(.body, design: .monospaced)).textSelection(.enabled)
        }
    }

    private func clear() {
        bytes = nil; filename = ""; rows = []; markers = []; comparison = ""
        status = "Choose a local factory bank. No device connection is used."
    }

    private func inspect() {
        rows = []; markers = []; comparison = ""
        guard let data = bytes else { return }
        do {
            switch mode {
            case .presets:
                rows = try SoundLibrary.presets(data, format: format)
                status = "\(rows.count) candidate records · \(format.stride) bytes each."
            case .models:
                markers = try SoundLibrary.markers(data)
                status = "\(markers.count) aligned signature candidates, not a validated slot count."
            }
        } catch { status = error.localizedDescription }
    }

    private func chooseBank(compare: Bool) {
        let p = NSOpenPanel()
        p.canChooseDirectories = false
        p.allowsMultipleSelection = false
        p.allowedContentTypes = [UTType(filenameExtension: "bin") ?? .data]
        guard p.runModal() == .OK, let url = p.url else { return }
        do {
            let a = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard a.isRegularFile == true, a.isSymbolicLink != true, let size = a.fileSize,
                  (1...SoundLibrary.maxBytes).contains(size) else { throw SoundLibraryError.invalid("Choose a regular file up to 16 MiB") }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: SoundLibrary.maxBytes + 1) ?? Data()
            guard data.count == size else { throw SoundLibraryError.invalid("File changed during read") }
            if compare {
                guard let original = bytes else { return }
                let changes = try SoundLibrary.differingBytes(original, data)
                comparison = "\(url.lastPathComponent): \(changes) differing bytes out of \(data.count). Not a semantic conversion."
            } else {
                bytes = data; filename = url.lastPathComponent; inspect()
            }
        } catch {
            if compare { comparison = error.localizedDescription } else { clear(); status = error.localizedDescription }
        }
    }
}
