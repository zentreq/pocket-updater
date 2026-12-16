// SPDX-License-Identifier: GPL-3.0-only
// Privileged standalone Tank Pro ROM reader. No MIDI mode switch or firmware writer.
import Foundation
import Darwin

final class LibUSBWL83: WL83Pipe {
    private var handle:UnsafeMutableRawPointer?
    init(library:URL)throws {
        var error=[CChar](repeating:0,count:1024)
        handle=library.path.withCString {path in
            error.withUnsafeMutableBufferPointer {buf in wl83_usb_open(path,buf.baseAddress,buf.count)}
        }
        guard handle != nil else{throw FXError("WL83 USB capture failed: "+String(cString:error))}
    }
    func send(_ bytes:[UInt8],timeout:Int)throws {
        guard let h=handle else{throw FXError("WL83 USB connection closed.")}
        let rc=bytes.withUnsafeBufferPointer {wl83_usb_send(h,$0.baseAddress,Int32($0.count),Int32(timeout))}
        guard rc==0 else{throw FXError("WL83 USB send stopped (libusb \(rc)).")}
    }
    func receive(_ count:Int,timeout:Int)throws->[UInt8] {
        guard let h=handle else{throw FXError("WL83 USB connection closed.")}
        var bytes=[UInt8](repeating:0,count:count)
        let rc=bytes.withUnsafeMutableBufferPointer {wl83_usb_receive(h,$0.baseAddress,Int32($0.count),Int32(timeout))}
        guard rc==0 else{throw FXError("WL83 USB receive stopped (libusb \(rc)).")}
        return bytes
    }
    func close(){if let h=handle{wl83_usb_close(h);handle=nil}}
    deinit{close()}
}

func emit(_ event:String,_ values:[String:Any]=[:]) {
    var object=values;object["event"]=event
    if let data=try? JSONSerialization.data(withJSONObject:object,options:[.sortedKeys]),let s=String(data:data,encoding:.utf8){print(s);fflush(stdout)}
}
func folderOwner(_ url:URL)throws->(uid_t,gid_t) {
    var st=stat()
    guard url.standardizedFileURL.path==url.resolvingSymlinksInPath().path,
          lstat(url.path,&st)==0,st.st_mode&S_IFMT==S_IFDIR,
          st.st_uid != 0,st.st_mode&0o077==0,
          try FileManager.default.contentsOfDirectory(atPath:url.path).isEmpty else{throw FXError("Choose a new, empty private backup folder, owned by your Mac user (not a symlink).")}
    let space=try url.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
    guard space>=40*1024*1024 else{throw FXError("At least 40 MiB of free space required.")}
    return (st.st_uid,st.st_gid)
}
func file(_ url:URL,_ owner:(uid_t,gid_t))throws->FileHandle {
    let fd=open(url.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0o600)
    guard fd>=0 else{throw FXError("Could not exclusively create "+url.lastPathComponent)}
    guard fchmod(fd,0o600)==0,fchown(fd,owner.0,owner.1)==0 else{Darwin.close(fd);throw FXError("Could not secure backup file.")}
    return FileHandle(fileDescriptor:fd,closeOnDealloc:true)
}
func save(_ data:Data,to url:URL,owner:(uid_t,gid_t))throws {
    let f=try file(url,owner);defer{try? f.close()}
    try f.write(contentsOf:data);try f.synchronize();try f.close()
    guard try TankProPhysical.readFile(url,exact:data.count,maximum:data.count)==data else{throw FXError("Saved file readback mismatch.")}
}
let p=TankProPhysical.self
var diagnostic:(URL,(uid_t,gid_t))?
do {
    let args=Array(CommandLine.arguments.dropFirst())
    let planning=args.first=="--tank-pro-restore-plan"
    guard args.count==(planning ? 9:7), (planning || args.first=="--tank-pro-dump"),args[1]=="--output",args[3]=="--loader",args[5]=="--stock",
          (!planning || (args[7]=="--source" && args[8].hasPrefix("/") && !args[8].utf8.contains(0))),
          [args[2],args[4],args[6]].allSatisfy({$0.hasPrefix("/") && !$0.utf8.contains(0)}),
          geteuid()==0 else{throw FXError("Tank Pro physical backup requires explicit administrator authorization, output folder, exact WL83 loader and stock v040 FWSC.")}
    let folder=URL(fileURLWithPath:args[2],isDirectory:true),owner=try folderOwner(folder)
    diagnostic=(folder,owner)
    // All user files are read through bounded, O_NOFOLLOW file descriptors and exact SHA pins.
    let stock=try p.stock(p.readFile(URL(fileURLWithPath:args[6]),exact:p.stockSize,maximum:p.stockSize))
    let loader=try p.readFile(URL(fileURLWithPath:args[4]),exact:p.loaderSize,maximum:p.loaderSize)
    let restoreTarget:TankProNORRestore.Snapshot?
    if planning {
        let source=URL(fileURLWithPath:args[8],isDirectory:true)
        guard source.standardizedFileURL != folder.standardizedFileURL else{throw FXError("Source and fresh backup folders must differ.")}
        let target=try TankProNORRestore.load(source)
        guard try p.bootConfig(Array(target.bytes.prefix(0x5000)))==stock.config else{throw FXError("Selected backup boot configuration differs from reviewed stock.")}
        restoreTarget=target
    }else{restoreTarget=nil}
    let image=try p.image(loader,config:stock.config)
    emit("progress",["message":"Validated stock FWSC and pinned WL83 RAM loader. Waiting for USB ROM…","fraction":0.0])
    let executable=URL(fileURLWithPath:CommandLine.arguments[0])
    let library=executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Backup/libusb-1.0.dylib")
    var resetRequested=false
    var buffer=0
    var capturedJEDEC=""
    do {
        let connection=try LibUSBWL83(library:library);defer{connection.close()}
        let reader=WL83Reader(connection)
        defer {
            if reader.phase == .loader {
                do{try reader.reset();resetRequested=true;emit("diagnostic",["details":["stage":"WL83 loader reset requested; normal firmware restart not yet verified"]])}
                catch{emit("diagnostic",["details":["stage":"WL83 loader reset failed","message":error.localizedDescription]])}
            }
        }
        try reader.start(image){emit("progress",["message":$0,"fraction":0.0])}
        if planning && reader.jedec != TankProNORRestore.jedec {throw FXError("Restore planning requires GigaDevice C84017 / 8 MiB, before flash reads.")}
        buffer=reader.buffer
        capturedJEDEC=String(format:"%06x",reader.jedec)
        for pass in 1...2 {
            let partial=folder.appendingPathComponent("flash-\(pass).partial")
            let target=folder.appendingPathComponent("flash-\(pass).bin")
            let stream=try file(partial,owner);defer{try? stream.close()}
            for address in stride(from:0,to:p.size,by:p.chunk) {
                try stream.write(contentsOf:reader.read(address))
                if address%0x10000==0 || address+p.chunk==p.size {
                    emit("progress",["message":"Reading Tank Pro physical NOR · pass \(pass)/2 · \((address+p.chunk)/1024)/8192 KiB",
                                      "fraction":Double((pass-1)*p.size+address+p.chunk)/Double(2*p.size)])
                }
            }
            try stream.synchronize();try stream.close()
            try FileManager.default.moveItem(at:partial,to:target)
        }
    }
    let a=try p.readFile(folder.appendingPathComponent("flash-1.bin"),exact:p.size,maximum:p.size)
    let b=try p.readFile(folder.appendingPathComponent("flash-2.bin"),exact:p.size,maximum:p.size)
    guard a==b,let initial=a.first,a.contains(where:{$0 != initial}) else{throw FXError("The two 8 MiB reads differ or are blank. Both diagnostic files are retained; no verified backup.")}
    guard try p.bootConfig(Array(a.prefix(0x5000)))==stock.config else{throw FXError("Raw NOR boot configuration does not match the reviewed v040 stock configuration. No verified backup accepted.")}
    let hash=p.sha(a)
    let matchesStock=a.prefix(stock.primary.count)==stock.primary
    let meta:[String:Any]=["kind":"tank-pro-physical-nor-v1","flash_size":p.size,"raw_physical_flash":true,
        "read_count":2,"reads_match":true,"sha256":hash,"files":["flash-1.bin","flash-2.bin"],
        "rom_vendor":"WL83","rom_product":"UBOOT1.00","usb_vid":"4c4a","usb_pid":"2942","jedec":capturedJEDEC,
        "loader_sha256":p.loaderSHA,"stock_sha256":p.stockSHA,"stock_primary_matches":matchesStock,
        "compiled_config_matches":true,"verified_ram_patches":7,"rom_transform":"both","loader_buffer":buffer,
        "reset_requested":resetRequested,"unique_unit_id_verified":false,"looper_nand_included":false,
        "restore_supported":false,"captured_at":ISO8601DateFormatter().string(from:Date())]
    try save(Data((hash+" *flash-1.bin\n"+hash+" *flash-2.bin\n").utf8),to:folder.appendingPathComponent("SHA256SUMS.txt"),owner:owner)
    try save(Data("Private verified Tank Pro NOR backup. Contains the firmware actually installed at the time of capture (including any boot-entry probe if installed). No restoration support; not Tank B/G compatible. Keep an offline copy. Looper NAND is not included.\n".utf8),to:folder.appendingPathComponent("KEEP THIS FOLDER.txt"),owner:owner)
    try save(JSONSerialization.data(withJSONObject:meta,options:[.prettyPrinted,.sortedKeys]),to:folder.appendingPathComponent("tank-pro-physical.json"),owner:owner)
    guard try p.verifyFolder(folder)==hash else{throw FXError("Local verification failed.")}
    if let target=restoreTarget {
        let fresh=try TankProNORRestore.load(folder)
        let plan=try TankProNORRestore.plan(current:fresh,target:target)
        try save(JSONSerialization.data(withJSONObject:plan.report(fresh:true),options:[.prettyPrinted,.sortedKeys]),to:folder.appendingPathComponent("restore-plan.json"),owner:owner)
        emit("restore_plan",["message":plan.summary,"changed":plan.changed.count,"blocked":plan.blocked.count])
    }
    emit("complete",["folder":folder.path,"sha256":hash,"flash_size":p.size,"stock_primary_matches":matchesStock,"reset_requested":resetRequested])
    emit("helper_exit",["status":0])
} catch {
    if let (folder,owner)=diagnostic {
        try? save(Data(("UNVERIFIED physical backup attempt.\n"+error.localizedDescription+"\n").utf8),to:folder.appendingPathComponent("UNVERIFIED.txt"),owner:owner)
    }
    emit("error",["message":error.localizedDescription]);emit("helper_exit",["status":1]);exit(1)
}
