// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin

var outputFolder: URL?
do {
    let jobArgs=Array(CommandLine.arguments.dropFirst())
    if ["--probe-rom","--probe-tank-v2"].contains(jobArgs.first ?? "") {
        guard jobArgs.count==5,jobArgs[1]=="--location",let location=UInt32(jobArgs[2]),location != 0,
              String(location)==jobArgs[2],jobArgs[3]=="--registry-id",let registryID=UInt64(jobArgs[4]),registryID != 0,
              String(registryID)==jobArgs[4],geteuid()==0 else {
            throw FXError("ROM probe requires explicit administrator authorization and one nonzero USB location.")
        }
        let ramProbe=jobArgs[0]=="--probe-tank-v2"
        var fields:[String:Any]=["usb_id":"4C4A:8057","usb_location":Int(location),"ram_reader_started":ramProbe]
        // Verify the exact bundled RAM blob before taking USB ownership.
        var loader=[UInt8]()
        if ramProbe {
            let resources=URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Backup")
            loader=Array(try Data(contentsOf:resources.appendingPathComponent("wl82loader.bin")))
            try ROMBackup.verifyReader(loader)
        }
        do {
            let connection=try NativeUSB.open(expectedLocation:location,expectedRegistryID:registryID);defer{connection.close()}
            let reader=ROMReader(ROMBulk(connection))
            if ramProbe {
                let flashID=try reader.start(loader,tank:true,strictROM:true,readChipKey:false)
                fields["flash_id"]=String(format:"%06X",flashID)
                fields["flash_bytes"]=reader.flashSize
                // Geometry only; the chip key is not queried.
            } else {
                let identity=try reader.inquire()
                fields["vendor"]=identity.vendor;fields["product"]=identity.product;fields["revision"]=identity.revision
            }
        }
        fields["flash_contents_read"]=false;fields["flash_erased"]=false;fields["flash_programmed"]=false
        ROMBackup.emit("complete",fields);ROMBackup.emit("helper_exit",["status":0]);exit(0)
    }
    if ["--tank-install","--tank-restore","--tank-test-stock"].contains(jobArgs.first ?? "") {
        guard geteuid()==0 else{throw FXError("Tank application operation requires administrator authorization.")}
        let job=try TankInstallArguments(jobArgs)
        _=try ROMFiles.validate(job.output);outputFolder=job.output
        let source=try TankInstallSource.load(job)
        let resources=URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Backup")
        let app:Data
        if job.testStock {app=Data()}
        else {
            app=try Data(contentsOf:resources.appendingPathComponent("ghr_ambient_app.bin"))
            try TankWritePlan.verifyApp(app)
        }
        let loader=Array(try Data(contentsOf:resources.appendingPathComponent("wl82loader.bin")))
        try ROMBackup.verifyReader(loader)
        do {
            let connection=try NativeUSB.open();defer{connection.close()}
            let bulk=ROMBulk(connection)
            let reader=ROMReader(bulk)
            let flashID=try reader.start(loader,tank:true)
            try TankNativeJob.run(args:job,source:source,app:app,reader:reader,bulk:bulk,flashID:flashID)
        }
        ROMBackup.emit("helper_exit",["status":0]);exit(0)
    }
    var values = [String:String](), flags = Set<String>(), index = 1
    let arguments = CommandLine.arguments
    while index < arguments.count {
        let key = arguments[index]
        if ["--output","--identity"].contains(key), index+1 < arguments.count {
            guard values[key] == nil else { throw FXError("Duplicate backup argument.") }
            values[key] = arguments[index+1]; index += 2
        } else if ["--dump","--capture-rom","--preflight","--check-runtime","--diagnose","--check-output"].contains(key) {
            guard flags.insert(key).inserted else { throw FXError("Duplicate backup flag.") }; index += 1
        } else { throw FXError("Unknown native backup argument.") }
    }
    let modes = flags.intersection(["--dump","--preflight","--check-runtime","--diagnose","--check-output"])
    guard modes.count == 1 else { throw FXError("Choose one native backup operation.") }
    if flags.contains("--check-output") {
        guard !flags.contains("--capture-rom"), geteuid() == 0,
              let output = values["--output"], output.hasPrefix("/"),
              let identity = values["--identity"], ROMBackup.original(identity) else {
            throw FXError("Destination check requires administrator access, an original identity and a destination; USB capture is forbidden.")
        }
        let folder = URL(fileURLWithPath:output,isDirectory:true)
        do { try ROMFiles.checkDestination(folder) }
        catch { throw ROMAccessError("validate backup destination before ROM",error) }
        ROMBackup.emit("diagnostic",["details":["stage":"validate backup destination before ROM",
            "result":"passed","helper_version":ROMBackup.version,"effective_uid":Int(geteuid())]])
        ROMBackup.emit("ready",["destination_checked":true])
        ROMBackup.emit("helper_exit",["status":0])
        exit(0)
    }
    if !flags.contains("--dump"), flags.contains("--capture-rom") || !values.isEmpty { throw FXError("Capture and output arguments are permitted only for an original-firmware backup.") }
    let resources = URL(fileURLWithPath:arguments[0]).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Backup")
    let reader = Array(try Data(contentsOf:resources.appendingPathComponent("wl82loader.bin")))
    try ROMBackup.verifyReader(reader)
    if flags.contains("--dump") {
        guard flags.contains("--capture-rom"), geteuid() == 0, let output = values["--output"],
              let identity = values["--identity"], ROMBackup.original(identity) else { throw FXError("Native dump requires explicitly authorized capture, an original identity and a destination.") }
        let folder = URL(fileURLWithPath:output,isDirectory:true)
        do { _ = try ROMFiles.validate(folder) }
        catch { throw ROMAccessError("validate backup destination before USB capture",error) }
        outputFolder = folder
        let deadline = ProcessInfo.processInfo.systemUptime+600
        ROMBackup.emit("diagnostic",["details":["stage":"start original firmware backup","action":"native-administrator-backup",
            "transport":"IOUSBHost","helper_version":ROMBackup.version,"effective_uid":Int(geteuid()),"real_uid":Int(getuid()),"parent_pid":Int(getppid()),"session_id":Int(getsid(0))]])
        do {
            let connection = try NativeUSB.open(); defer { connection.close() }
            let session = ROMReader(ROMBulk(connection)), flashID = try session.start(reader,tank:TankGBackup.supported(identity))
            try ROMFiles.save(session,folder:folder,identity:identity,flashID:flashID,deadline:deadline)
        }
        ROMBackup.emit("helper_exit",["status":0])
    } else if flags.contains("--check-runtime") { ROMBackup.emit("ready",["transport":"IOUSBHost","helper_version":ROMBackup.version]) }
    else {
        let report = try NativeUSB.diagnose()
        if flags.contains("--preflight"), report["rom_devices"] as? Int != 0 { throw FXError("A USB ROM device is already connected. Return the original device to normal mode and identify it again.") }
        if flags.contains("--diagnose") { ROMBackup.emit("diagnostic",["details":report]) }
        ROMBackup.emit("ready",["diagnostic_only":true,"transport":"IOUSBHost"])
    }
} catch {
    let details = (error as? ROMAccessError)?.details ?? ROMAccessError("native backup",error).details
    if let folder = outputFolder { ROMFiles.diagnostic(folder,details) }
    ROMBackup.emit("diagnostic",["details":details])
    ROMBackup.emit("error",["message":error.localizedDescription]); ROMBackup.emit("helper_exit",["status":1]); exit(1)
}

