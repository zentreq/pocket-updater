// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Legacy SINCO MIDI verifier. No change to the arm bytes or package admission.
// First request window follows the documented vendor updater's ~30s timeout.
enum PadMIDIVerifier {
    static func run(_ link:DeviceLink, image:[UInt8], log:(String)->Void,
                    progress:(String,Double?)->Void,
                    clock:()->Double = { ProcessInfo.processInfo.systemUptime },
                    idle:Double = 35, total:Double = 120) throws {
        let start=clock()
        var last=start, bytes=0, requests=0, ignored=0
        link.clear()
        log("TX legacy arm: "+OTA.hex(OTA.arm))
        try link.send(OTA.arm)
        log("Arm delivered to CoreMIDI; waiting for device request 0x30 (not an ACK).")
        while true {
            let now=clock()
            guard now-start<total, now-last<idle, requests<100000 else {
                throw PadRCSPError("USB MIDI verification timed out (requests=\(requests), bytes served=\(bytes), other frames=\(ignored)); "+link.diagnostics())
            }
            guard let f=try link.read(0.25) else { continue }
            if f.command != OTA.data {
                ignored+=1
                if ignored<=8 { log("Ignoring command 0x"+String(f.command,radix:16)+", payload \(f.payload.count)B") }
                continue
            }
            guard f.payload.count==8 else { throw PadRCSPError("Malformed MIDI verifier request: \(f.payload.count)B") }
            let a=OTA.le(f.payload,1,4), n=OTA.le(f.payload,5,3);requests+=1
            if requests<=12 || requests%128==0 || a>=0xc0000000 {
                log("RX request #\(requests) type=\(f.payload[0]) offset=0x"+String(a,radix:16)+" length=\(n)")
            }
            if a & 0xf0000000 == 0xd0000000 { throw PadRCSPError("Device rejected loader/package: \(String(a,radix:16)). No force mode used.") }
            if a & 0xf0000000 == 0xc0000000 {
                guard n==8, a & 0xff000000 != 0xc2000000 else { throw PadRCSPError("Unsupported or failure diagnostic from device: \(String(a,radix:16))") }
                try link.send(OTA.frame(OTA.data,f.payload+Array("success".utf8)+[0]));last=clock();continue
            }
            guard let answer=try OTA.response(f,image:image,finish:OTA.loaderEnd) else { throw PadRCSPError("Unsupported MIDI request") }
            if !answer.finished {
                guard bytes+n<=image.count*8 else { throw PadRCSPError("MIDI verifier request budget exceeded") }
            }
            try link.send(answer.bytes)
            if answer.finished {
                log("Verification end 0xE0000000 acknowledged; requests=\(requests), bytes served=\(bytes).")
                progress("MIDI verifier acknowledged. Waiting for USB HID loader…",nil)
                return
            }
            bytes+=n;last=clock()
            progress("Serving USB verifier requests",min(0.99,Double(bytes)/Double(image.count)))
        }
    }
}
