// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct BLELabView:View {
    @ObservedObject var model:Model
    @ObservedObject var probe:BluetoothOTAProbe
    @State private var baseline:BLELabSnapshot?
    @State private var message=""
    var body:some View {
        VStack(alignment:.leading,spacing:18) {
            scanCard
            if probe.labMode,let s=probe.labSelected {
                observationCard(s)
                gattCard(s)
                captureCard(s)
            }
            researchCard
        }.disabled(model.busy)
    }
    private var scanCard:some View {
        Card(title:"Bluetooth Lab",symbol:"waveform.path.ecg") {
                Text("Inspect endpoints separately. Scanning sends no application commands; connecting and GATT discovery may affect existing links. No firmware, configuration-write, bond-removal or arbitrary characteristic-write commands in Lab.").foregroundColor(.secondary)
                HStack {
                    Button("Scan advertisements"){probe.scanLab()}.disabled(!probe.canStartLab)
                    Button("Disconnect / Stop"){probe.disconnect()}.disabled(!probe.labMode || probe.writing || (!probe.active && !probe.scanning))
                    Button("Copy diagnostic log"){probe.copy()}
                }
                Text(probe.status).textSelection(.enabled)
                if !probe.labMode && (probe.active || probe.scanning) {Text("Finish or disconnect the Bluetooth OTA session first.").foregroundColor(.secondary)}
                if probe.labMode && !probe.labPeers.isEmpty {
                    Picker("Endpoint",selection:$probe.selection) {
                        Text("Select a physical endpoint…").tag(UUID?.none)
                        ForEach(probe.labPeers){peer in
                            Text(peerLabel(peer)).tag(Optional(peer.id))
                        }
                    }.disabled(probe.active)
                    Button("Inspect GATT"){probe.connectLab()}.disabled(probe.selection==nil || probe.active || probe.writing)
                    Button("Read SINCO identity (0x11)"){probe.readLabIdentity()}.disabled(!probe.canReadLabIdentity)
                    Text("Optional identity query uses only the existing reviewed command on an unambiguous AE41/AE42 pair. No AE02 subscription or HashPair.").font(.caption).foregroundColor(.secondary)
                }
            }
    }
    private func observationCard(_ s:BLELabSnapshot)->some View {
        Card(title:"Endpoint observation",symbol:"antenna.radiowaves.left.and.right") {
                    ValueRow(key:"Name",value:s.name)
                    ValueRow(key:"CoreBluetooth UUID",value:s.uuid)
                    ValueRow(key:"Advertisements",value:String(s.advertisementCount))
                    ValueRow(key:"RSSI min / max / last",value:rssi(s))
                    ValueRow(key:"System-connected at scan",value:s.systemConnected ? "Yes" : "Not observed")
                    ValueRow(key:"Connectable flag",value:s.connectable.map{$0 ? "Yes" : "No"} ?? "Not advertised")
                    ValueRow(key:"TX power",value:s.txPower.map{"\($0) dBm"} ?? "Not advertised")
                    ValueRow(key:"Advertised UUIDs",value:s.advertisedServices.joined(separator:", "))
                    if !s.overflowServices.isEmpty {ValueRow(key:"Overflow UUIDs",value:s.overflowServices.joined(separator:", "))}
                    if !s.solicitedServices.isEmpty {ValueRow(key:"Solicited UUIDs",value:s.solicitedServices.joined(separator:", "))}
                    if let m=s.manufacturerHex {ValueRow(key:"Manufacturer data (hex)",value:m)}
                    ForEach(s.serviceData.keys.sorted(),id:\.self){k in ValueRow(key:"Service data "+k,value:s.serviceData[k] ?? "")}
                    ValueRow(key:"SINCO identity",value:s.identity ?? "Not read")
                    Text("Names and service UUIDs do not establish physical-device equivalence or management/performance role. Historical observations remain visible after disconnect.").font(.caption).foregroundColor(.secondary)
                }
    }
    private func gattCard(_ s:BLELabSnapshot)->some View {
        Card(title:"GATT profile",symbol:"list.bullet.rectangle") {
                    Text(s.discoveryComplete ? "Discovery complete" : "Not inspected / incomplete").foregroundColor(.secondary)
                    if !s.profile.isEmpty {ValueRow(key:"Observed candidates",value:s.profile)}
                    ForEach(s.services.indices,id:\.self){i in
                        VStack(alignment:.leading,spacing:4){
                            Text(s.services[i].uuid+(s.services[i].primary ? " · primary":" · secondary")).font(.headline)
                            ForEach(s.services[i].characteristics.indices,id:\.self){j in
                                let c=s.services[i].characteristics[j]
                                ValueRow(key:c.uuid,value:characteristicText(c))
                            }
                        }
                    }
                }
    }
    private func captureCard(_ s:BLELabSnapshot)->some View {
        Card(title:"Local capture and comparison",symbol:"doc.on.doc") {
                    Text("Export only the selected endpoint. UUID, name, manufacturer/service data and identity frames may be private. This is not a PacketLogger/HCI trace.").foregroundColor(.secondary)
                    HStack {
                        Button("Export snapshot…"){export(s)}
                        Button("Use as baseline"){baseline=s;message="Baseline stored in memory."}
                        Button("Open baseline JSON…"){openBaseline()}
                    }
                    if let b=baseline {
                        ValueRow(key:"Baseline",value:b.name+" · "+String(b.uuid.prefix(8)))
                        Text(b.comparison(to:s).joined(separator:"\n")).font(.system(size:11,design:.monospaced)).textSelection(.enabled)
                        Button("Clear baseline"){baseline=nil}
                    }
                    if !message.isEmpty {Text(message).textSelection(.enabled)}
                    Text(eventText(s)).font(.system(size:11,design:.monospaced)).textSelection(.enabled)
                    if s.droppedEvents>0 {Text("\(s.droppedEvents) events omitted by capture limit.")}
                }
    }
    private var researchCard:some View {
        Card(title:"V100 management research",symbol:"slider.horizontal.3") {
                Text("Use Pad Settings for the experimental V100 USB RGB trial. Script Lab inspects local compiled .spy candidates and decoded management captures. Wireless LED writes, role changes and device script deployment remain unavailable pending verified transactions.").foregroundColor(.secondary)
            }
    }
    private func peerLabel(_ peer:BluetoothOTAProbe.Peer)->String {
        let signal=peer.rssi==127 ? "RSSI unavailable" : "\(peer.rssi) dBm"
        return peer.name+" · "+String(peer.id.uuidString.prefix(8))+" · "+signal
    }
    private func rssi(_ s:BLELabSnapshot)->String {
        let values:[Int?]=[s.minRSSI,s.maxRSSI,s.lastRSSI]
        return values.map{v in v.map{String($0)} ?? "—"}.joined(separator:" / ")
    }
    private func eventText(_ s:BLELabSnapshot)->String {
        s.events.map{e in String(format:"%.3f",e.elapsed)+" "+e.kind+" "+e.detail}.joined(separator:"\n")
    }
    private func characteristicText(_ c:BLELabSnapshot.Characteristic)->String {
        let flags=properties(c.properties)
        let raw=String(c.properties,radix:16)
        return flags+" · 0x"+raw+(c.notifying ? " · subscribed":"")
    }
    private func properties(_ p:UInt)->String {
        let flags:[(UInt,String)]=[(1,"broadcast"),(2,"read"),(4,"write without response"),(8,"write"),(16,"notify"),(32,"indicate"),(64,"signed write"),(128,"extended"),(256,"notify encrypted"),(512,"indicate encrypted")]
        return flags.filter{p & $0.0 != 0}.map{$0.1}.joined(separator:", ")
    }
    private func export(_ s:BLELabSnapshot) {
        let panel=NSSavePanel();panel.allowedContentTypes=[.json];panel.nameFieldStringValue="BLE-"+String(s.uuid.prefix(8))+".json"
        guard panel.runModal() == .OK,let url=panel.url else{return}
        do {try s.encoded().write(to:url,options:.atomic);message="Selected endpoint snapshot exported locally."}catch{message=error.localizedDescription}
    }
    private func openBaseline() {
        let panel=NSOpenPanel();panel.canChooseDirectories=false;panel.allowsMultipleSelection=false;panel.allowedContentTypes=[.json]
        guard panel.runModal() == .OK,let url=panel.url else{return}
        do {
            let attrs=try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
            guard attrs.isRegularFile==true,attrs.isSymbolicLink != true,let size=attrs.fileSize,size>0,size<=BLELabSnapshot.maxBytes else{throw BLELabSnapshot.Invalid.snapshot}
            baseline=try BLELabSnapshot.decode(Data(contentsOf:url));message="Baseline loaded; no hardware commands sent."
        }catch{message=error.localizedDescription}
    }
}
