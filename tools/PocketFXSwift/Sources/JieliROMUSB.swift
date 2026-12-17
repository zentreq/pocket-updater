// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import IOKit

enum JieliUSBInventory {
    // Read-only IOKit discovery; no capture, USB control, mass-storage or RAM command.
    static func snapshot() throws -> [JieliUSBDevice] {
        guard let matching=IOServiceMatching("IOUSBHostDevice") else {throw FXError("Cannot create USB discovery query.")}
        var iterator:io_iterator_t=0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,matching,&iterator)==KERN_SUCCESS else {throw FXError("USB discovery unavailable.")}
        defer{IOObjectRelease(iterator)}
        var result=[JieliUSBDevice]()
        while true {
            let item=IOIteratorNext(iterator)
            if item==0 {break}
            defer{IOObjectRelease(item)}
            func number(_ key:String)->NSNumber? {
                IORegistryEntryCreateCFProperty(item,key as CFString,kCFAllocatorDefault,0)?.takeRetainedValue() as? NSNumber
            }
            if let vid=number("idVendor"),let pid=number("idProduct") {
                var registryID:UInt64=0
                _=IORegistryEntryGetRegistryEntryID(item,&registryID)
                result.append(JieliUSBDevice(id:JieliUSBID(vendor:vid.intValue,product:pid.intValue),location:number("locationID")?.uint32Value ?? 0,registryID:registryID))
            }
        }
        return result
    }
}
