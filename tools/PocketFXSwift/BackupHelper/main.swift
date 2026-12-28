// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin

var outputFolder: URL?
do {
    let jobArgs=Array(CommandLine.arguments.dropFirst())
    if jobArgs.first=="--gx-install-fwsc" {
        guard geteuid()==0 else{throw FXError("ROM FWSC install requires administrator authorization.")}
        let args=try StereoFWSCInstallArguments(jobArgs)
        let (stock,application)=try args.verifiedInputs(hash:ROMBackup.sha256)
        _=try ROMFiles.validate(args.output);outputFolder=args.output
        let resources=URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Backup")
        let loader=Array(try Data(contentsOf:resources.appendingPathComponent("wl82loader.bin")))
        try ROMBackup.verifyReader(loader)
        do {
            let connection=try NativeUSB.open(expectedLocation:args.location);defer{connection.close()}
            let bulk=ROMBulk(connection),reader=ROMReader(bulk)
            let id=try reader.start(loader,stereo:true)
            try StereoNativeRestore.install(reader,bulk:bulk,flashID:id,args:args,stock:stock,application:application)
        }
        ROMBackup.emit("helper_exit",["status":0]);exit(0)
    }
    if ["--gx-restore","--gx-check-restore"].contains(jobArgs.first ?? "") {
        guard geteuid()==0 else{throw FXError("Stereo raw restore requires administrator authorization.")}
        let args=try StereoRestoreArguments(jobArgs)
        let stock=try args.verifiedSource(hash:ROMBackup.sha256)
        if jobArgs.first=="--gx-check-restore" {
            try ROMFiles.checkDestination(args.output)
            ROMBackup.emit("ready",["destination_checked":true]);ROMBackup.emit("helper_exit",["status":0]);exit(0)
        }
        _=try ROMFiles.validate(args.output);outputFolder=args.output
        let resources=URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Backup")
        let loader=Array(try Data(contentsOf:resources.appendingPathComponent("wl82loader.bin")))
        try ROMBackup.verifyReader(loader)
        do {
            let connection=try NativeUSB.open(expectedLocation:args.location);defer{connection.close()}
            let bulk=ROMBulk(connection),reader=ROMReader(bulk)
            let id=try reader.start(loader,stereo:true)
            try StereoNativeRestore.run(reader,bulk:bulk,flashID:id,args:args,stock:stock)
        }
        ROMBackup.emit("helper_exit",["status":0]);exit(0)
    }
    if jobArgs.first=="--gx-check-output" {
        guard geteuid()==0 else{throw FXError("Stereo-pedal destination check requires administrator access.")}
        let args=try StereoBackupArguments(jobArgs)
        try ROMFiles.checkDestination(args.output)
        ROMBackup.emit("ready",["destination_checked":true]);ROMBackup.emit("helper_exit",["status":0]);exit(0)
    }
    if jobArgs.first=="--gx-dump" {
        guard geteuid()==0 else{throw FXError("Stereo-pedal ROM backup requires administrator access.")}
        let args=try StereoBackupArguments(jobArgs)
        _=try ROMFiles.validate(args.output);outputFolder=args.output
        let resources=URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Backup")
        let loader=Array(try Data(contentsOf:resources.appendingPathComponent("wl82loader.bin")))
        try ROMBackup.verifyReader(loader)
        do {
            let connection=try NativeUSB.open(expectedLocation:args.location);defer{connection.close()}
            let reader=ROMReader(ROMBulk(connection))
            let id=try reader.start(loader,stereo:true)
            try StereoNativeBackup.capture(reader,flashID:id,args:args)
        }
        ROMBackup.emit("helper_exit",["status":0]);exit(0)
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


