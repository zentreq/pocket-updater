// SPDX-License-Identifier: GPL-3.0-only
// IOUSBHost capture/open/pipe access adapted from ocean/FM1Kit at
// 408ac4c0e7b7cec0ffb0b008431108bb24074261 (MIT). See bundled licence.
import Foundation
import IOKit
import IOUSBHost
import Darwin

final class NativeUSB: ROMPipe {
    private let device: IOUSBHostDevice
    private let interface: IOUSBHostInterface
    private let input: IOUSBHostPipe
    private let output: IOUSBHostPipe
    private var closed = false
    private init(_ device: IOUSBHostDevice, _ interface: IOUSBHostInterface, _ input: IOUSBHostPipe, _ output: IOUSBHostPipe) {
        self.device=device; self.interface=interface; self.input=input; self.output=output
    }
    private static func property(_ service: io_service_t, _ name: String) -> Int? {
        IORegistryEntryCreateCFProperty(service,name as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? Int
    }
    private static func services() throws -> [io_service_t] {
        let matching = IOUSBHostDevice.__createMatchingDictionary(withVendorID:NSNumber(value:0x4c4a),
            productID:NSNumber(value:0x8057),bcdDevice:nil,deviceClass:nil,deviceSubclass:nil,
            deviceProtocol:nil,speed:nil,productIDArray:nil).takeRetainedValue()
        var iterator: io_iterator_t = 0
        let status = IOServiceGetMatchingServices(kIOMainPortDefault,matching,&iterator)
        guard status == KERN_SUCCESS else { throw ROMAccessError("enumerate ROM device",NSError(domain:NSMachErrorDomain,code:Int(status))) }
        defer { IOObjectRelease(iterator) }
        var result = [io_service_t]()
        while true { let service=IOIteratorNext(iterator); if service == 0 { break }; result.append(service) }
        return result
    }
    static func diagnose() throws -> [String:Any] {
        let found = try services(); defer { found.forEach { IOObjectRelease($0) } }
        return ["transport":"IOUSBHost","helper_version":ROMBackup.version,"effective_uid":Int(geteuid()),
            "rom_devices":found.count,"devices":found.map { ["vid":property($0,"idVendor") ?? -1,"pid":property($0,"idProduct") ?? -1] }]
    }
    private static func diagnostic(_ stage: String, _ details: [String:Any] = [:]) {
        var fields: [String:Any] = ["stage":stage,"transport":"IOUSBHost",
            "helper_version":ROMBackup.version,"effective_uid":Int(geteuid())]
        details.forEach { fields[$0.key] = $0.value }
        ROMBackup.emit("diagnostic",["details":fields])
    }
    private static func releaseDevice(_ device: IOUSBHostDevice) {
        // The SDK exposes destroyWithOptions: even on deployment targets where
        // the installed framework may not implement it (observed on Sonoma).
        let supportsSurrender = device.responds(to:NSSelectorFromString("destroyWithOptions:"))
        diagnostic("IOUSBHostDevice cleanup",["method":supportsSurrender ? "destroyWithOptions:" : "destroy",
            "surrender_selector_supported":supportsSurrender])
        if supportsSurrender {
            device.destroy(options:[.deviceSurrender])
        } else {
            device.destroy()
        }
        diagnostic("IOUSBHostDevice cleanup complete")
    }
    static func open(expectedLocation: UInt32? = nil, expectedRegistryID: UInt64? = nil) throws -> NativeUSB {
        guard geteuid() == 0 else { throw FXError("Native USB capture requires the explicitly authorized administrator backup action.") }
        let deadline = ProcessInfo.processInfo.systemUptime+30
        var found = try services()
        while found.isEmpty, ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval:0.1); found = try services()
        }
        // Match upstream's service ownership: a successful IOUSBHost initializer
        // takes the iterator's service reference and destroy releases it.
        var transferred = false
        defer { if !transferred { found.forEach { IOObjectRelease($0) } } }
        guard found.count == 1, let service = found.first else { throw FXError(found.isEmpty ? "The device did not enter USB ROM mode." : "More than one ROM device appeared; backup stopped.") }
        guard property(service,"idVendor") == 0x4c4a, property(service,"idProduct") == 0x8057 else { throw FXError("Refused capture: device is not the selected JieLi ROM device.") }
        if let location=expectedLocation {
            guard location != 0, property(service,"locationID")==Int(location) else {
                throw FXError("ROM USB location changed; capture blocked.")
            }
        }
        if let registryID=expectedRegistryID {
            var actual:UInt64=0
            guard registryID != 0,IORegistryEntryGetRegistryEntryID(service,&actual)==KERN_SUCCESS,actual==registryID else {
                throw FXError("ROM registry instance changed; capture blocked.")
            }
        }
        let device: IOUSBHostDevice
        do { device = try IOUSBHostDevice(__ioService:service,options:[.deviceCapture],queue:nil,interestHandler:nil); transferred = true }
        catch { throw ROMAccessError("IOUSBHostDevice capture",error,["capture_result":"failed"]) }
        ROMBackup.emit("diagnostic",["details":["stage":"IOUSBHostDevice capture","capture_result":"succeeded",
            "transport":"IOUSBHost","helper_version":ROMBackup.version,"effective_uid":Int(geteuid())]])
        var last: Error = FXError("The expected mass-storage interface did not appear.")
        for attempt in 1...30 {
            do {
                let connection = try openInterface(device,service:service,attempt:attempt)
                ROMBackup.emit("diagnostic",["details":["stage":"IOUSBHostInterface open","interface_open_attempts":attempt,
                    "transport":"IOUSBHost","helper_version":ROMBackup.version,"effective_uid":Int(geteuid())]])
                return connection
            } catch {
                last = error
                var failure = (error as? ROMAccessError) ?? ROMAccessError("IOUSBHostInterface discovery",error)
                failure.details["interface_open_attempt"] = attempt
                failure.details["capture_result"] = "succeeded"
                ROMBackup.emit("diagnostic",["details":failure.details])
                if attempt < 30 { Thread.sleep(forTimeInterval:0.1) }
            }
        }
        var failure = (last as? ROMAccessError) ?? ROMAccessError("IOUSBHostInterface discovery",last)
        failure.details["capture_result"] = "succeeded"
        failure.details["interface_open_attempts"] = 30
        // Preserve the actual error before calling any framework cleanup code.
        ROMBackup.emit("error",["message":failure.localizedDescription])
        releaseDevice(device)
        throw failure
    }
    private static func openInterface(_ device: IOUSBHostDevice, service: io_service_t, attempt: Int) throws -> NativeUSB {
        diagnostic("enumerate ROM interfaces",["attempt":attempt])
        var iterator: io_iterator_t = 0
        let status = IORegistryEntryGetChildIterator(service,kIOServicePlane,&iterator)
        guard status == KERN_SUCCESS else { throw ROMAccessError("enumerate ROM interfaces",NSError(domain:NSMachErrorDomain,code:Int(status))) }
        var candidates = [io_service_t](), children = [[String:Any]]()
        while true {
            let child = IOIteratorNext(iterator); if child == 0 { break }
            let isInterface = IOObjectConformsTo(child,"IOUSBHostInterface") != 0
            let cls = property(child,"bInterfaceClass") ?? -1
            children.append(["is_usb_host_interface":isInterface,"interface_class":cls,
                "interface_subclass":property(child,"bInterfaceSubClass") ?? -1,
                "interface_protocol":property(child,"bInterfaceProtocol") ?? -1,
                "interface_number":property(child,"bInterfaceNumber") ?? -1])
            if isInterface, cls == 8 { candidates.append(child) }
            else { IOObjectRelease(child) }
        }
        IOObjectRelease(iterator)
        var transferred = false
        defer { if !transferred { candidates.forEach { IOObjectRelease($0) } } }
        diagnostic("ROM interface candidates",["attempt":attempt,"child_count":children.count,
            "mass_storage_candidates":candidates.count,"children":Array(children.prefix(32))])
        guard candidates.count == 1, let service = candidates.first else {
            throw ROMAccessError("ROM interface discovery",FXError("Expected exactly one ROM mass-storage interface."),
                ["mass_storage_candidates":candidates.count,"child_count":children.count])
        }
        diagnostic("initialize IOUSBHostInterface",["attempt":attempt])
        let interface: IOUSBHostInterface
        do { interface = try IOUSBHostInterface(__ioService:service,options:[],queue:nil,interestHandler:nil); transferred = true }
        catch { throw ROMAccessError("IOUSBHostInterface open",error) }
        do {
            diagnostic("read ROM interface descriptor",["attempt":attempt])
            let descriptor = interface.interfaceDescriptor.pointee
            diagnostic("ROM interface descriptor",["attempt":attempt,"interface":Int(descriptor.bInterfaceNumber),
                "class":Int(descriptor.bInterfaceClass),"subclass":Int(descriptor.bInterfaceSubClass),
                "protocol":Int(descriptor.bInterfaceProtocol),"alternate":Int(descriptor.bAlternateSetting)])
            guard descriptor.bInterfaceClass == 8, descriptor.bInterfaceSubClass == 6,
                  descriptor.bInterfaceProtocol == 0x50, descriptor.bAlternateSetting == 0 else { throw ROMAccessError("validate ROM interface descriptor",FXError("Unexpected ROM interface descriptors.")) }
            diagnostic("enumerate ROM bulk endpoints",["attempt":attempt])
            var incoming = [Int](), outgoing = [Int](), current: UnsafePointer<IOUSBEndpointDescriptor>?
            while true {
                current = IOUSBGetNextEndpointDescriptor(interface.configurationDescriptor,interface.interfaceDescriptor,
                    UnsafeRawPointer(current)?.assumingMemoryBound(to:IOUSBDescriptorHeader.self))
                guard let endpoint = current?.pointee else { break }
                guard endpoint.bmAttributes & 3 == 2 else { continue }
                if endpoint.bEndpointAddress & 0x80 != 0 { incoming.append(Int(endpoint.bEndpointAddress)) }
                else { outgoing.append(Int(endpoint.bEndpointAddress)) }
            }
            diagnostic("ROM bulk endpoints",["attempt":attempt,"incoming":incoming,"outgoing":outgoing])
            guard incoming.count == 1, outgoing.count == 1 else { throw ROMAccessError("validate ROM bulk endpoints",FXError("Expected one incoming and one outgoing ROM bulk endpoint.")) }
            let input: IOUSBHostPipe, output: IOUSBHostPipe
            do {
                diagnostic("copy incoming bulk pipe",["attempt":attempt,"endpoint":incoming[0]])
                input = try interface.copyPipe(withAddress:incoming[0])
                diagnostic("copy outgoing bulk pipe",["attempt":attempt,"endpoint":outgoing[0]])
                output = try interface.copyPipe(withAddress:outgoing[0])
            }
            catch { throw ROMAccessError("IOUSBHostInterface copy bulk pipes",error,["interface":Int(descriptor.bInterfaceNumber)]) }
            return NativeUSB(device,interface,input,output)
        } catch {
            let failure = (error as? ROMAccessError) ?? ROMAccessError("configure ROM interface",error)
            ROMBackup.emit("diagnostic",["details":failure.details])
            diagnostic("IOUSBHostInterface cleanup",["attempt":attempt])
            interface.destroy()
            throw failure
        }
    }
    private func request(_ data: NSMutableData, pipe: IOUSBHostPipe, stage: String) throws -> Int {
        guard !closed else { throw FXError("Native USB connection is closed.") }
        var moved = 0
        do { try pipe.__sendIORequest(with:data,bytesTransferred:&moved,completionTimeout:stage.hasPrefix("Tank firmware") ? 20 : 5) }
        catch { throw ROMAccessError(stage,error,["interface":Int(interface.interfaceDescriptor.pointee.bInterfaceNumber)]) }
        return moved
    }
    func send(_ bytes: [UInt8], stage: String) throws {
        let data = NSMutableData(bytes:bytes,length:bytes.count)
        guard try request(data,pipe:output,stage:stage) == bytes.count else { throw FXError("Short native USB write at \(stage).") }
    }
    func receive(_ count: Int, stage: String) throws -> [UInt8] {
        guard let data = NSMutableData(length:count) else { throw FXError("Could not allocate USB read buffer.") }
        let moved = try request(data,pipe:input,stage:stage)
        guard moved == count else { throw FXError("Short native USB read at \(stage).") }
        return Array(Data(referencing:data).prefix(moved))
    }
    func close() { guard !closed else { return }; closed=true; Self.diagnostic("IOUSBHostInterface cleanup"); interface.destroy(); Self.releaseDevice(device) }
    deinit { close() }
}

