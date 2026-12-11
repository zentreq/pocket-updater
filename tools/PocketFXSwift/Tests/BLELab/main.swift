import Foundation
func require(_ ok:Bool,_ message:String){if !ok{fatalError(message)}}
var a=BLELabSnapshot(uuid:"01234567-89AB-CDEF-0123-456789ABCDEF",name:"SMC-PAD Pocket",capturedAt:Date(timeIntervalSince1970:0))
a.recordRSSI(-70);a.recordRSSI(-40);a.recordRSSI(127)
require(a.advertisementCount==3 && a.minRSSI == -70 && a.maxRSSI == -40 && a.lastRSSI == -40,"RSSI unavailable sentinel")
a.services=[.init(uuid:"AE40",primary:true,characteristics:[.init(uuid:"AE41",properties:4,notifying:false),.init(uuid:"AE42",properties:16,notifying:false)])]
a.discoveryComplete=true;a.advertisedServices=["AE40"];a.identity="SMC-PAD Pocket_100"
for i in 0..<140 {a.event("event","test",elapsed:Double(i))}
require(a.events.count==128 && a.droppedEvents==12,"event cap")
let decoded=try BLELabSnapshot.decode(a.encoded())
require(a==decoded,"round trip")
var b=a;b.uuid="01234567-89AB-CDEF-0123-456789ABCDE0";b.advertisedServices=["AE00"];b.services[0].characteristics[0].properties=8
let diff=a.comparison(to:b)
require(diff.contains(where:{$0.contains("Different CoreBluetooth UUIDs")}) && diff.contains("- Advertised AE40") && diff.contains("+ Advertised AE00") && diff.contains(where:{$0.contains("properties=0x8")}),"fingerprints and identity comparison")
b.discoveryComplete=false
require(a.comparison(to:b).contains(where:{$0.contains("incomplete")}),"incomplete warning")
do{_=try BLELabSnapshot.decode(Data(repeating:0,count:BLELabSnapshot.maxBytes+1));fatalError("oversized accepted")}catch{}
b.format="unknown";do{_=try BLELabSnapshot.decode(b.encoded());fatalError("unknown schema accepted")}catch{}
print("PASS: BLE Lab snapshot bounds, RSSI, event cap, round trip and comparison")
