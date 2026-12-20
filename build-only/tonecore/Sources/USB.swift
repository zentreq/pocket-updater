import Foundation
import CoreMIDI

struct USBDevice: Codable, Identifiable {
    var id: String { location + "|" + vendor + "|" + product + "|" + name }
    let name: String, vendor: String, product: String, location: String
    let classification: String?
    init(name: String, vendor: String, product: String, location: String) {
        self.name=name; self.vendor=vendor; self.product=product; self.location=location
        self.classification=PD200USBProfile.classify(vendor:UInt16(vendor,radix:16) ?? 0,product:UInt16(product,radix:16) ?? 0)
    }
}
struct USBReport: Codable {
    let date: String
    let devices: [USBDevice]
    let midiInputs, midiOutputs: [String]
    let dfuList: String?
}
enum USBProbe {
    // All operations are host-side enumeration. No MIDI or USB transactions sent by ToneCore.
    static func run(_ exe: String, _ args: [String]) throws -> Data {
        let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw ToneError.invalid("\(exe) returned \(p.terminationStatus).") }
        return data
    }
    static func endpointName(_ endpoint: MIDIEndpointRef) -> String {
        var name: Unmanaged<CFString>?
        if MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name) == noErr, let n = name { return n.takeRetainedValue() as String }
        return "Endpoint \(endpoint)"
    }
    static func scan(includeDFU: Bool) throws -> USBReport {
        let data = try run("/usr/sbin/ioreg", ["-a", "-p", "IOUSB", "-l", "-w", "0"])
        let obj = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        var list: [USBDevice] = []
        func walk(_ item: Any) {
            if let a = item as? [Any] { a.forEach(walk); return }
            guard let d = item as? [String:Any] else { return }
            if let v = d["idVendor"] as? NSNumber, let p = d["idProduct"] as? NSNumber {
                let name = (d["USB Product Name"] as? String) ?? (d["IORegistryEntryName"] as? String) ?? "USB device"
                let loc = (d["locationID"] as? NSNumber).map { String(format:"0x%08X",$0.uint32Value) } ?? "Unknown"
                list.append(USBDevice(name:name, vendor:String(format:"%04X",v.uint16Value), product:String(format:"%04X",p.uint16Value), location:loc))
            }
            if let children = d["IORegistryEntryChildren"] { walk(children) }
        }
        walk(obj)
        let inputs = (0..<MIDIGetNumberOfSources()).map { endpointName(MIDIGetSource($0)) }
        let outputs = (0..<MIDIGetNumberOfDestinations()).map { endpointName(MIDIGetDestination($0)) }
        var dfu: String?
        if includeDFU {
            if let exe = ["/opt/homebrew/bin/dfu-util","/usr/local/bin/dfu-util"].first(where: { FileManager.default.isExecutableFile(atPath:$0) }) {
                do { let out = try run(exe, ["--list"]); dfu = String(decoding: out, as: UTF8.self) }
                catch { dfu = "DFU enumeration failed: \(error.localizedDescription)" }
            } else { dfu = "dfu-util not installed. Optional Homebrew package; no installation performed." }
        }
        let unique = Dictionary(grouping:list, by: \.id).compactMap { $0.value.first }.sorted { $0.id < $1.id }
        return USBReport(date:ISO8601DateFormatter().string(from:Date()), devices:unique, midiInputs:inputs, midiOutputs:outputs, dfuList:dfu)
    }
}
