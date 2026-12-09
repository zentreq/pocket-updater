// SPDX-License-Identifier: GPL-3.0-only
// Experimental AC636N USB path: stock MIDI verifier -> RCSP HID loader.
// Hardware-specific report framing and loader profile are not yet measured on this pad.
import Foundation
import SwiftUI
import AppKit
import CryptoKit
import IOKit.hid
import IOKit
import CoreFoundation

private struct USBPadUnit: Equatable {
    let location: Int, serial: String
    static func normal() throws -> USBPadUnit {
        let proc=Process(), out=Pipe();proc.executableURL=URL(fileURLWithPath:"/usr/sbin/ioreg")
        proc.arguments=["-a","-r","-c","IOUSBHostDevice"];proc.standardOutput=out
        try proc.run();let data=out.fileHandleForReading.readDataToEndOfFile();proc.waitUntilExit()
        guard proc.terminationStatus==0 else { throw PadRCSPError("USB inventory failed") }
        let root=try PropertyListSerialization.propertyList(from:data,options:[],format:nil) as? [[String:Any]] ?? []
        var units=[USBPadUnit]()
        func walk(_ d: [String:Any]) {
            if (d["idVendor"] as? NSNumber)?.intValue == 0x4353,
               (d["idProduct"] as? NSNumber)?.intValue == 0x4b4d,
               let loc=(d["locationID"] as? NSNumber)?.intValue,
               let serial=d["USB Serial Number"] as? String, !serial.isEmpty {
                let u=USBPadUnit(location:loc,serial:serial);if !units.contains(u) { units.append(u) }
            }
            for child in d["IORegistryEntryChildren"] as? [[String:Any]] ?? [] { walk(child) }
        }
        for d in root { walk(d) }
        guard units.count == 1, let unit=units.first else { throw PadRCSPError("Connect exactly one normal SINCO 4353:4b4d USB pad with a readable serial number") }
        return unit
    }
}

private final class PadHIDLink {
    private let manager: IOHIDManager
    private let device: IOHIDDevice
    private let buffer=UnsafeMutablePointer<UInt8>.allocate(capacity:64)
    private let runLoop=CFRunLoopGetCurrent()!
    private var codec=RCSPHIDReports(), queue=[PadRCSPPacket](), failure: Error?
    private var closed=true
    private static let descriptor: [UInt8] = [0x06,0x02,0xff,0x09,0x02,0xa1,0x01,0x09,0x03,0x15,0x00,0x26,0xff,0x00,0x75,0x08,0x95,0x40,0x81,0x00,0x09,0x04,0x15,0x00,0x26,0xff,0x00,0x75,0x08,0x95,0x40,0x91,0x00,0xc0]
    private static func matching() -> IOHIDManager {
        let m=IOHIDManagerCreate(kCFAllocatorDefault,IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(m,["VendorID":0x4d4a,"ProductID":0x4155] as CFDictionary)
        return m
    }
    private static func devices(_ manager: IOHIDManager) -> [IOHIDDevice] {
        Array(IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? [])
    }
    static func assertNoLoader() throws {
        let m=matching();guard devices(m).isEmpty else { throw PadRCSPError("A JieLi HID loader is already connected. Disconnect other hardware before starting.") }
    }
    static func connect(location: Int, timeout: Double = 40) throws -> PadHIDLink {
        let deadline=ProcessInfo.processInfo.systemUptime+timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            let m=matching();let all=devices(m)
            if !all.isEmpty {
                guard all.count==1,let d=all.first,(IOHIDDeviceGetProperty(d,"LocationID" as CFString) as? NSNumber)?.intValue==location else { throw PadRCSPError("Unexpected or ambiguous HID loader USB location") }
                guard (IOHIDDeviceGetProperty(d,"MaxInputReportSize" as CFString) as? NSNumber)?.intValue==64,
                      (IOHIDDeviceGetProperty(d,"MaxOutputReportSize" as CFString) as? NSNumber)?.intValue==64,
                      let desc=IOHIDDeviceGetProperty(d,"ReportDescriptor" as CFString) as? Data,Array(desc)==descriptor else { throw PadRCSPError("HID loader detected, but its report descriptor is not the supported raw RCSP 64-byte profile. Keep the pad powered; use the vendor USB updater.") }
                return try PadHIDLink(manager:m,device:d)
            }
            Thread.sleep(forTimeInterval:0.3)
        }
        throw PadRCSPError("USB HID loader did not appear at the expected location")
    }
    private init(manager:IOHIDManager,device:IOHIDDevice) throws {
        self.manager=manager;self.device=device
        guard IOHIDDeviceOpen(device,IOOptionBits(kIOHIDOptionsTypeNone))==kIOReturnSuccess else { throw PadRCSPError("Cannot open USB HID loader") }
        closed=false
        IOHIDDeviceScheduleWithRunLoop(device,runLoop,CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceRegisterInputReportCallback(device,buffer,64,{ context,result,_,_,reportID,report,count in
            guard let context=context else { return }
            let owner=Unmanaged<PadHIDLink>.fromOpaque(context).takeUnretainedValue()
            do {
                guard result==kIOReturnSuccess,reportID==0,count==64 else { throw PadRCSPError("Unexpected HID report type or error") }
                let packets=try owner.codec.receive(Array(UnsafeBufferPointer(start:report,count:count)))
                guard owner.queue.count+packets.count<=256 else { throw PadRCSPError("HID queue overflow") }
                owner.queue += packets
            } catch { owner.failure=error }
        },Unmanaged.passUnretained(self).toOpaque())
    }
    func send(_ packet:PadRCSPPacket) throws {
        if let failure=failure { throw failure }
        for report in try RCSPHIDReports.encode(packet) {
            let result=report.withUnsafeBufferPointer { IOHIDDeviceSetReport(device,kIOHIDReportTypeOutput,0,$0.baseAddress!,$0.count) }
            guard result==kIOReturnSuccess else { throw PadRCSPError("USB HID report write failed (\(result))") }
        }
    }
    func read(_ seconds:Double) throws -> PadRCSPPacket? {
        let end=ProcessInfo.processInfo.systemUptime+seconds
        while ProcessInfo.processInfo.systemUptime < end {
            if let failure=failure { throw failure };if !queue.isEmpty { return queue.removeFirst() }
            _=CFRunLoopRunInMode(CFRunLoopMode.defaultMode,0.05,true)
        }
        return nil
    }
    func close() { guard !closed else{return};closed=true;IOHIDDeviceUnscheduleFromRunLoop(device,runLoop,CFRunLoopMode.defaultMode.rawValue);IOHIDDeviceClose(device,IOOptionBits(kIOHIDOptionsTypeNone)) }
    deinit { close();buffer.deallocate() }
}

private enum PadUSBWriter {
    static func verifyLoader(_ link:DeviceLink, image:[UInt8], progress:(String,Double?)->Void) throws {
        let start=ProcessInfo.processInfo.systemUptime;var last=start,bytes=0,requests=0
        link.clear();try link.send(OTA.arm)
        while true {
            let now=ProcessInfo.processInfo.systemUptime
            guard now-start<120,now-last<15,requests<100000 else { throw PadRCSPError("USB MIDI verification timed out") }
            guard let f=try link.read(0.25),f.command==OTA.data else { continue }
            guard f.payload.count==8 else { throw PadRCSPError("Malformed MIDI verifier request") }
            let a=OTA.le(f.payload,1,4), n=OTA.le(f.payload,5,3);requests+=1
            if a & 0xf0000000 == 0xd0000000 { throw PadRCSPError("Device rejected loader/package: \(String(a,radix:16)). No force mode used.") }
            if a & 0xf0000000 == 0xc0000000 {
                guard n==8, a & 0xff000000 != 0xc2000000 else { throw PadRCSPError("Unsupported or failure diagnostic from device: \(String(a,radix:16))") }
                try link.send(OTA.frame(OTA.data,f.payload+Array("success".utf8)+[0]));last=now;continue
            }
            guard let answer=try OTA.response(f,image:image,finish:OTA.loaderEnd) else { throw PadRCSPError("Unsupported MIDI request") }
            try link.send(answer.bytes)
            if answer.finished { progress("MIDI verifier acknowledged. Waiting for USB HID loader…",nil);Thread.sleep(forTimeInterval:3);return }
            bytes+=n;guard bytes<=image.count*8 else { throw PadRCSPError("MIDI verifier request budget exceeded") }
            last=now;progress("Serving USB verifier requests",min(0.99,Double(bytes)/Double(image.count)))
        }
    }
    static func install(_ file:PadFirmwareFile, selected:Detected, experimentalConfirmed:Bool, progress:@escaping (String,Double?)->Void) throws -> String {
        let transport=try CoreTransport(),ports=transport.ports()
        guard PadStockRead.eligible(ports,selected),ports.allSatisfy({PadStockRead.padName($0.name)}) else { throw PadRCSPError("Disconnect other MIDI hardware, scan and identify the pad again") }
        let unit=try USBPadUnit.normal();try PadHIDLink.assertNoLoader()
        let updater=Updater(transport,log:{_ in},progress:{_,_ in})
        let link=try transport.open(selected.port);defer {link.close()}
        guard try updater.identity(link)==selected.identity else { throw PadRCSPError("USB identity changed") }
        try PadWriteAdmission.check(file.info,sha:file.sha,live:selected.identity,experimentalConfirmed:experimentalConfirmed)
        progress("Starting experimental USB MIDI verifier",0)
        try verifyLoader(link,image:file.info.ufw,progress:progress);link.close()
        let hid=try PadHIDLink.connect(location:unit.location);defer {hid.close()}
        var session=try RCSPInstallSession(ufw:file.info.ufw,profile:.usbHIDLoader)
        try hid.send(session.begin()) // read-only capabilities first; no auth bypass
        let start=ProcessInfo.processInfo.systemUptime;var last=start
        while session.stage != .verified {
            let now=ProcessInfo.processInfo.systemUptime
            guard now-start<600,now-last<25 else { throw PadRCSPError("RCSP USB session timed out. Keep device powered.") }
            guard let packet=try hid.read(0.25) else {continue}
            for reply in try session.receive(packet) {try hid.send(reply)};last=now
            guard session.stage != .loaderRequired else {throw PadRCSPError("Unexpected second loader handoff; use M-UPGRADE")}
            progress("USB HID RCSP: \(session.stage)",session.progress)
        }
        try hid.send(session.reboot());hid.close()
        progress("Device reported verification success. Waiting for normal USB identity…",nil)
        let end=ProcessInfo.processInfo.systemUptime+60
        while ProcessInfo.processInfo.systemUptime<end {
            if (try? USBPadUnit.normal())==unit {
                let p=transport.ports().filter{PadStockRead.privateName($0.name)}
                if p.count==1,let l=try? transport.open(p[0]) {
                    defer{l.close()}
                    if (try? updater.identity(l))==file.info.identity {
                        if let expected=["STARRYPAD MINI_008":"091be0df855aded6567b10a1c123f8e4060ea6f74b53f5bd612ebaa80f3f13f9","STARRYPAD MINI_010":"9fd3fbc07b297dd14966e1ba5e0bf40a66a096aca1326b8b0cae2a68dd7a42ab"][file.info.identity] {
                            var data=Data();for address in stride(from:0,to:151552,by:256) {
                                l.clear();try l.send(PadStockRead.request(address));guard let response=try l.read(1) else {throw PadRCSPError("Restart identity matches, protected readback timed out")};data.append(try PadStockRead.block(response,address))
                                if address % 4096 == 0 {progress("Verifying protected flash after USB restart",Double(address)/151552)}
                            }
                            let actual=SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined();guard actual==expected else {throw PadRCSPError("Restart identity matches but protected readback hash differs")}
                            return "Verified \(file.info.identity) restart and 151,552-byte protected readback"
                        }
                        return "Verified \(file.info.identity) restart identity; flash bytes not independently compared"
                    }
                }
            }
            Thread.sleep(forTimeInterval:0.5)
        }
        throw PadRCSPError("Device reported successful verification, but matching restart not observed. Do not report update complete.")
    }
}

struct PadUSBWriteView: View {
    @ObservedObject var model:Model
    @State private var file:PadFirmwareFile?
    @State private var authorized=false
    @State private var message="Choose a complete pad FWSC. Native HID path is experimental; M-UPGRADE remains the vendor recovery route."
    @State private var confirm=false
    private var admitted:Bool {
        guard !model.busy,let f=file,let d=model.detected else{return false}
        return (try? PadWriteAdmission.check(f.info,sha:f.sha,live:d.identity,experimentalConfirmed:authorized)) != nil && authorized
    }
    var body: some View {
        Card(title:"Pad USB firmware installation",symbol:"cable.connector") {
            Text("Native experimental USB MIDI → HID writer. No raw erase/write or force-version command. Requires the exact supported HID descriptor, RCSP loader profile and one identified physical pad. May stop in loader mode; hardware recovery is not proven.").foregroundColor(.secondary)
            Button("Choose Pad Firmware…") {do {if let f=try PadFirmwareFile.choose(){file=f;authorized=false;message="\(f.info.identity) · \(f.experimental ? "experimental V008 template" : "full FWSC")\nSHA-256 \(f.sha)"}}catch{message=error.localizedDescription}}.disabled(model.busy)
            Text(message).textSelection(.enabled)
            Toggle("I have the same unit's backup, disconnected other devices, and accept experimental installation and possible recovery risk.",isOn:$authorized).disabled(model.busy)
            Button("Write Pad via USB…") {confirm=true}.buttonStyle(.borderedProminent).disabled(!admitted)
            Button("Open M-UPGRADE (vendor USB updater)") {VendorFirmwareHandoff.open(.usb)}.disabled(model.busy)
            Link("Download official M-UPGRADE",destination:VendorFirmwareHandoff.usbDownload)
        }.alert("Start experimental pad USB write?",isPresented:$confirm) {
            Button("Cancel",role:.cancel){}
            Button("Write firmware",role:.destructive){start()}
        } message:{Text("Keep the pad powered and connected. The vendor may reject this version. No force mode is used. A reconstructed V008 is not an original vendor update.")}
    }
    private func start(){
        guard admitted,let f=file,let d=model.detected else{return}
        let allowed=authorized;model.busy=true;model.flashing=true;model.status="Starting native pad USB writer…";model.fraction=nil
        DispatchQueue.global(qos:.userInitiated).async {
            let result=Result {try PadUSBWriter.install(f,selected:d,experimentalConfirmed:allowed,progress:{s,p in DispatchQueue.main.async{model.status=s;model.fraction=p}})}
            DispatchQueue.main.async {
                switch result {case .success(let s):message=s;model.status=s;model.fraction=1
                case .failure(let e):message="Stopped: \(e.localizedDescription)";model.status=message;model.fraction=nil}
                model.log += "\n"+message+"\n";model.flashing=false;model.busy=false;authorized=false;model.detected=nil
            }
        }
    }
}
