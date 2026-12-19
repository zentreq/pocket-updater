// SPDX-License-Identifier: GPL-3.0-only
import Foundation
#if os(macOS)
import Security
import Darwin
#endif

// A user-provided 1 MiB gx_flash.py backup is verified offline. The
// upstream reader compares two reads but exports one file. This does not
// attest unique-unit ownership, so confirmation is mandatory at install.
struct GalaxiaBackupEvidence: Equatable {
    let url:URL
    let identity:String
    let sha256:String
    let byteCount:Int
    static let stockApps: [String:String] = [
        "83431fe7bec6683e9b7065323d1182ea4f7ff8054baaee3995d7a6155448196b":"Galaxia_004",
        "ba82bab885139cab157b59b5f57b3c897dadc02615b218ef7145ab19c8f14107":"ELEMENTAL PRO_004"
    ]
    static func verify(_ url:URL,hash:(Data)->String)throws->GalaxiaBackupEvidence {
        let data=try FirmwareInput.bounded(url,maximum:1048576)
        guard data.count==1048576, let first=data.first,data.contains(where:{$0 != first}) else {
            throw FXError("Select the original 1 MiB gx_flash.py backup, not a FWSC or app binary.")
        }
        let area=try FirmwarePackage.galaxiaApp(Array(data),hash:{hash(Data($0))})
        guard area.cfgHash==FirmwarePackage.galaxiaCfgSHA,
              let id=stockApps[area.appHash] else {
            throw FXError("The original backup must contain a reviewed Galaxia or Elemental Pro V04 stock app. Other revisions remain identification/ROM-only.")
        }
        return GalaxiaBackupEvidence(url:url,identity:id,sha256:hash(data),byteCount:data.count)
    }
    func permits(_ p:FirmwarePackage,device:String)->Bool {
        guard byteCount==1048576,p.isGalaxia,p.permits(device),OTA.galaxiaStock(identity) else {return false}
        // SDK identity is shared; use the verified stock backup's model and
        // require explicit physical ownership confirmation in the UI.
        if OTA.galaxiaStock(device),OTA.family(device) != OTA.family(identity) {return false}
        if OTA.galaxiaStock(p.product),OTA.family(p.product) != OTA.family(identity) {return false}
        return true
    }
}

struct BackupEvidence: Equatable {
    static let readerBlob = "3b47cffaf7bd87f27163ca7bf0c7deb0c783ac87"
    let directory: URL
    let identity: String
    let byteCount: Int
    let sha256: String

    private struct Manifest: Decodable {
        let schema: Int
        let kind: String
        let original_identity: String
        let flash_size: Int
        let sha256: String
        let files: [String]
        let loader_git_blob: String
        let reads_match: Bool
    }

    static func originalIdentity(_ identity: String) -> String {
        identity.hasPrefix("ota-") ? String(identity.dropFirst(4)) : identity
    }

    private static func read(_ url: URL, maximum: Int) throws -> Data {
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true,
              let size = properties.fileSize, size > 0, size <= maximum else {
            throw FXError("Backup contains an invalid file: \(url.lastPathComponent).")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximum + 1) ?? Data()
        guard data.count == size else { throw FXError("Backup file changed while being read.") }
        return data
    }

    // Resolve only the chosen folder, its manifest, or one immediate child.
    // Never choose among multiple backups or follow a selected symlink.
    static func resolveSelection(_ selection: URL) throws -> URL {
        let values = try selection.resourceValues(forKeys: [.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { throw FXError("Select the actual backup folder or manifest, not an alias or symlink.") }
        if values.isRegularFile == true {
            guard selection.lastPathComponent == "manifest.json" else {
                throw FXError("Extract the backup ZIP in Finder, then choose its manifest.json or backup folder.")
            }
            return selection.deletingLastPathComponent()
        }
        guard values.isDirectory == true else { throw FXError("Choose an extracted backup folder or manifest.json.") }
        let fm = FileManager.default
        if fm.fileExists(atPath:selection.appendingPathComponent("manifest.json").path) { return selection }
        let children = try fm.contentsOfDirectory(at:selection,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles])
        let candidates = children.filter { child in
            guard child.lastPathComponent != "__MACOSX",
                  let v = try? child.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
                  v.isDirectory == true, v.isSymbolicLink != true else { return false }
            return fm.fileExists(atPath:child.appendingPathComponent("manifest.json").path)
        }
        if candidates.count == 1 { return candidates[0] }
        if candidates.count > 1 { throw FXError("Multiple backups found. Choose the specific backup folder or its manifest.json.") }
        throw FXError("No manifest.json found. Extract the backup ZIP and select the folder containing manifest.json, flash-1.bin and flash-2.bin.")
    }

    static func verify(folder: URL, hash: (Data) -> String) throws -> BackupEvidence {
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw FXError("Choose a real backup folder.") }
        let data = try read(folder.appendingPathComponent("manifest.json"), maximum: 65536)
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        guard manifest.schema == 1, manifest.kind == "pocketfx-original-flash", manifest.reads_match,
              TankGBackup.original(manifest.original_identity),
              manifest.loader_git_blob == readerBlob,
              manifest.files == ["flash-1.bin", "flash-2.bin"],
              (524288...16777216).contains(manifest.flash_size),
              manifest.flash_size & (manifest.flash_size - 1) == 0,
              manifest.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
            throw FXError("Backup manifest is unsupported or incomplete.")
        }
        let one = try read(folder.appendingPathComponent(manifest.files[0]), maximum: manifest.flash_size)
        let two = try read(folder.appendingPathComponent(manifest.files[1]), maximum: manifest.flash_size)
        guard one.count == manifest.flash_size, two.count == one.count, one == two,
              let first = one.first, one.contains(where: { $0 != first }), hash(one) == manifest.sha256 else {
            throw FXError("Backup reads differ, are incomplete, or fail their SHA-256 check.")
        }
        if TankGBackup.supported(manifest.original_identity) {
            try TankGBackup.validate(one)
            let exported = try read(folder.appendingPathComponent("flash_full_1MiB.bin"),maximum:TankGBackup.size)
            let sums = try read(folder.appendingPathComponent("SHA256SUMS.txt"),maximum:1024)
            guard exported == one, String(data:sums,encoding:.utf8)?.trimmingCharacters(in:.whitespacesAndNewlines) == manifest.sha256+" *flash_full_1MiB.bin" else { throw FXError("Tank v2 raw export differs from verified reads.") }
        }
        return BackupEvidence(directory: folder, identity: manifest.original_identity,
                              byteCount: manifest.flash_size, sha256: manifest.sha256)
    }
}

// File selection only: actual authorization remains in the original validators.
enum VerifiedBackupSelection {
    case fm1(FM1BackupEvidence)
    case amp(BackupEvidence)
    private enum Kind: Equatable { case fm1, amp }
    private static func kind(_ folder: URL) throws -> Kind? {
        let v = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard v.isDirectory == true, v.isSymbolicLink != true else { throw FXError("Choose a real backup folder, not a symlink.") }
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        let fm = !names.isDisjoint(with: ["fm1.json", "fm1.bin"])
        let amp = !names.isDisjoint(with: ["manifest.json", "flash-1.bin", "flash-2.bin"])
        guard !(fm && amp) else { throw FXError("Mixed FM-1 and Pocket AMP/Fame backup files. Select just one backup.") }
        return fm ? .fm1 : (amp ? .amp : nil)
    }
    static func verify(_ selection: URL, hash: (Data) -> String) throws -> VerifiedBackupSelection {
        let v = try selection.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard v.isSymbolicLink != true else { throw FXError("Select the actual backup folder or metadata, not a symlink.") }
        var folder = selection
        var expected: Kind?
        if v.isRegularFile == true {
            switch selection.lastPathComponent {
            case "fm1.json": expected = .fm1
            case "manifest.json": expected = .amp
            default: throw FXError("Extract backup ZIPs first. Choose a folder, fm1.json or manifest.json. Recovery FWSC is separate.")
            }
            folder = selection.deletingLastPathComponent()
        } else if v.isDirectory != true { throw FXError("Choose an extracted backup folder or metadata file.") }
        var found = try kind(folder)
        if found == nil && expected == nil {
            let children = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
            var candidates: [(URL, Kind)] = []
            for child in children where child.lastPathComponent != "__MACOSX" {
                let p = try child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if p.isDirectory == true && p.isSymbolicLink != true, let k = try kind(child) { candidates.append((child,k)) }
            }
            guard candidates.count <= 1 else { throw FXError("Multiple backups found. Choose the specific backup folder or metadata.") }
            if let candidate = candidates.first { folder = candidate.0; found = candidate.1 }
        }
        guard let found = found, expected == nil || expected == found else {
            throw FXError("No matching backup found. FM-1 needs fm1.json and fm1.bin; Pocket AMP/Fame needs manifest.json, flash-1.bin and flash-2.bin.")
        }
        let required = found == .fm1 ? ["fm1.json","fm1.bin"] : ["manifest.json","flash-1.bin","flash-2.bin"]
        for name in required {
            guard let p = try? folder.appendingPathComponent(name).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  p.isRegularFile == true, p.isSymbolicLink != true else {
                throw FXError("Incomplete or invalid \(found == .fm1 ? "FM-1" : "Pocket AMP/Fame") backup: \(name).")
            }
        }
        switch found {
        case .fm1: return .fm1(try FM1BackupEvidence.verify(folder:folder,hash:hash))
        case .amp: return .amp(try BackupEvidence.verify(folder:folder,hash:hash))
        }
    }
}

// UI routing only, never flash authorization.
enum UpdateRecoveryKind: Equatable {
    case neutral, fm1, amp
    static func choose(identity: String?, packageIsFM1: Bool?) -> UpdateRecoveryKind {
        if let identity = identity {
            let device: UpdateRecoveryKind = OTA.fm1(identity) ? .fm1 : (OTA.allowed(identity) ? .amp : .neutral)
            if let p = packageIsFM1, device != (p ? .fm1 : .amp) { return .neutral }
            return device
        }
        return packageIsFM1 == true ? .fm1 : .neutral
    }
}

// Separate evidence format; never import into the Pocket AMP backup allow-list.
struct FM1BackupEvidence: Equatable {
    let directory:URL
    let identity:String
    let sha256:String
    let unitID:String
    let flashID:String
    static func verify(folder:URL,hash:(Data)->String)throws->FM1BackupEvidence {
        let v=try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard v.isDirectory==true,v.isSymbolicLink != true else {throw FXError("Choose a real FM-1 backup folder.")}
        let meta=try FirmwareInput.bounded(folder.appendingPathComponent("fm1.json"),maximum:65536)
        guard let j=try JSONSerialization.jsonObject(with:meta) as? [String:Any],
              j["model"] as? String == "FM-1",let identity=j["original_identity"] as? String,OTA.fm1Normal(identity),
              j["flash_size"] as? Int == 1048576,j["reads_match"] as? Bool == true,j["chip_crc32_match"] as? Bool == true,
              j["chip key"] as? String == "0x980F",let flashID=j["flash"] as? String,["0x856014","0xB36014"].contains(flashID),
              let uid=j["unit id"] as? String,uid=="–" || uid.range(of:"^[0-9a-f]{16}$",options:.regularExpression) != nil,
              j["fm1kit_commit"] as? String == "408ac4c0e7b7cec0ffb0b008431108bb24074261",
              let sha=j["sha256"] as? String,sha.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else {
            throw FXError("Invalid Pocket Updater FM-1 backup metadata.")
        }
        let data=try FirmwareInput.bounded(folder.appendingPathComponent("fm1.bin"),maximum:1048576)
        guard data.count==1048576,let first=data.first,data.contains(where:{$0 != first}),hash(data)==sha else {throw FXError("FM-1 backup is incomplete or its SHA-256 differs.")}
        return FM1BackupEvidence(directory:folder,identity:identity,sha256:sha,unitID:uid,flashID:flashID)
    }
}

// Official stock restore is separate from custom packages and ROM authorization.
enum FM1StockRestore {
    static func permits(device:String,backup:FM1BackupEvidence?,stock:FM1Recovery?) -> Bool {
        guard OTA.fm1Custom(device),let b=backup,b.identity==device,b.flashID=="0x856014",
              b.unitID.range(of:"^[0-9a-f]{16}$",options:.regularExpression) != nil,
              let s=stock,s.stock else{return false}
        return true
    }
    #if os(macOS)
    static func run(stock:FM1Recovery,device:String,backup:FM1BackupEvidence,event:([String:Any])->Void)throws {
        guard permits(device:device,backup:backup,stock:stock) else{throw FXError("Stock restore preconditions failed.")}
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion>=14,
              let resource=Bundle.main.resourceURL else{throw FXError("FM-1 stock restore needs macOS 14 or newer.")}
        let executable=resource.deletingLastPathComponent().appendingPathComponent("MacOS/PocketFM1Restore")
        var code:SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL,SecCSFlags(rawValue:0),&code)==errSecSuccess,
              let code=code,SecStaticCodeCheckValidity(code,SecCSFlags(rawValue:UInt32(kSecCSCheckAllArchitectures|kSecCSCheckNestedCode)),nil)==errSecSuccess,
              executable.resolvingSymlinksInPath().path==executable.path,
              FileManager.default.isExecutableFile(atPath:executable.path) else{throw FXError("Restore helper integrity check failed.")}
        let p=Process(),pipe=Pipe()
        p.executableURL=executable
        p.arguments=["--restore-stock",stock.url.path,"--sha256",stock.sha,"--identity",device,
                     "--backup-folder",backup.directory.path,"--backup-sha256",backup.sha256]
        p.standardOutput=pipe;p.standardError=FileHandle.nullDevice;p.standardInput=FileHandle.nullDevice
        try p.run()
        // Do not kill a running writer on a GUI timeout. The library owns its protocol timeouts.
        var pending=Data(),complete=false,terminal=false,malformed=false,lastError=""
        func line(_ data:Data){
            if terminal{malformed=true;return}
            guard let o=try? JSONSerialization.jsonObject(with:data) as? [String:Any],let kind=o["event"] as? String else{malformed=true;return}
            if kind=="complete" {complete=o["identity"] as? String==stock.identity}
            if kind=="error"{lastError=o["message"] as? String ?? "FM-1 restore failed."}
            if kind=="helper_exit"{terminal=true;if o["status"] as? Int != 0 && lastError.isEmpty {lastError="Restore helper failed."}}
            event(o)
        }
        while true {
            let data=pipe.fileHandleForReading.availableData
            if data.isEmpty{break}
            pending.append(data)
            while let n=pending.firstIndex(of:10){line(Data(pending[..<n]));pending.removeSubrange(...n)}
            if pending.count>65536{malformed=true;pending.removeAll()}
        }
        p.waitUntilExit()
        guard p.terminationStatus==0,complete,terminal,!malformed,pending.isEmpty,lastError.isEmpty else{
            throw FXError(lastError.isEmpty ? "Restore did not report a verified completion. Keep the FM-1 powered and reidentify it." : lastError)
        }
    }
    #endif
}

enum BackupMode: String, CaseIterable {
    case standard, administrator
    var administrator: Bool { self == .administrator }
    var action: String { administrator ? "native IOUSBHost administrator backup" : "standard libusb backup without capture" }
    func dumpArguments(folder: URL, identity: String) -> [String] {
        let flags = administrator ? ["--dump","--capture-rom"] : ["--dump"]
        return flags + ["--output",folder.path,"--identity",identity]
    }
    func destinationArguments(folder: URL, identity: String) -> [String]? {
        administrator ? ["--check-output","--output",folder.path,"--identity",identity] : nil
    }
}

struct BackupRunner {
    let python: URL?
    let script: URL
    let native: URL
    let fm1Native: URL
    let tankProNative: URL

    static func validateAdministratorArguments(_ arguments: [String]) throws {
        if arguments.first=="--tank-pro-dump" {
            guard arguments.count==7,arguments[1]=="--output",arguments[3]=="--loader",arguments[5]=="--stock",
                  [arguments[2],arguments[4],arguments[6]].allSatisfy({$0.hasPrefix("/") && !$0.utf8.contains(0)}) else {
                throw FXError("Invalid Tank Pro read-only ROM backup authorization.")
            }
            return
        }
        if ["--tank-install","--tank-restore","--tank-test-stock"].contains(arguments.first ?? "") {
            guard arguments.count==9,arguments[1]=="--output",arguments[2].hasPrefix("/"),arguments[3]=="--identity",
                  TankGBackup.supported(arguments[4]),arguments[5]=="--source",arguments[6].hasPrefix("/"),
                  arguments[2] != arguments[6],arguments[7]=="--sha256",
                  arguments[8].range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
                  arguments.allSatisfy({!$0.utf8.contains(0)}) else{throw FXError("Invalid same-unit Tank application operation authorization.")}
            return
        }
        if arguments.first=="--fm1-restore" {
            guard arguments.count==9,arguments[1]=="--output",arguments[2].hasPrefix("/"),
                  arguments[3]=="--identity",OTA.fm1Normal(arguments[4]),arguments[5]=="--source",
                  arguments[6].hasPrefix("/"),arguments[2] != arguments[6],arguments[7]=="--sha256",
                  arguments[8].range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
                  arguments.allSatisfy({!$0.utf8.contains(0)}) else {throw FXError("Invalid same-unit restore authorization.")}
            return
        }
        if ["--fm1-check-output","--fm1-dump"].contains(arguments.first ?? "") {
            guard arguments.count==5,arguments[1]=="--output",arguments[2].hasPrefix("/"),
                  arguments[3]=="--identity",OTA.fm1Normal(arguments[4]),arguments.allSatisfy({!$0.utf8.contains(0)}) else {
                throw FXError("Invalid FM-1 administrator backup arguments.")
            }
            return
        }
        let prefix: Int
        if arguments.starts(with:["--dump","--capture-rom"]) { prefix = 2 }
        else if arguments.starts(with:["--check-output"]) { prefix = 1 }
        else { throw FXError("Administrator access is limited to the explicit ROM backup and destination check actions.") }
        guard arguments.count == prefix + 4, arguments[prefix] == "--output",
              arguments[prefix+1].hasPrefix("/"), arguments[prefix+2] == "--identity",
              TankGBackup.original(arguments[prefix+3]),
              arguments.allSatisfy({ !$0.utf8.contains(0) }) else {
            throw FXError("Invalid administrator backup arguments.")
        }
    }

    #if os(macOS)
    // Inspired by M-Flasher's documented macOS authorization architecture.
    // No shell, generic command execution, persistent daemon or private entitlement.
    private typealias Execute = @convention(c) (AuthorizationRef, UnsafePointer<CChar>, UInt32,
        UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, UnsafeMutablePointer<UnsafeMutablePointer<FILE>?>?) -> OSStatus

    private static func executeFunction() throws -> Execute {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "AuthorizationExecuteWithPrivileges") else {
            throw FXError("This macOS does not provide the required direct administrator authorization API. Backup stopped.")
        }
        return unsafeBitCast(symbol,to:Execute.self)
    }

    private func authorize(_ arguments: [String], executable:URL, event: ([String:Any]) -> Void) throws {
        try Self.validateAdministratorArguments(arguments)
        let execute = try Self.executeFunction()
        // Check the installed bundle seal before requesting elevated execution.
        // Ad-hoc signing is an integrity check, not a publisher identity.
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, SecCSFlags(rawValue:0), &code) == errSecSuccess,
              let code = code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)), nil) == errSecSuccess,
              executable.resolvingSymlinksInPath().path == executable.path,
              FileManager.default.isExecutableFile(atPath:executable.path) else {
            throw FXError("The installed application or native helper failed its integrity check. Reinstall Pocket Updater.")
        }
        var auth: AuthorizationRef?
        let created = AuthorizationCreate(nil,nil,[],&auth)
        guard created == errAuthorizationSuccess, let auth = auth else { throw FXError("Could not create administrator authorization (\(created)).") }
        defer { AuthorizationFree(auth,[]) }
        let status = "system.privilege.admin".withCString { rightName -> OSStatus in
            var item = AuthorizationItem(name:rightName,valueLength:0,value:nil,flags:0)
            return withUnsafeMutablePointer(to:&item) { itemPointer in
                var rights = AuthorizationRights(count:1,items:itemPointer)
                return AuthorizationCopyRights(auth,&rights,nil,[.interactionAllowed,.extendRights,.preAuthorize],nil)
            }
        }
        guard status == errAuthorizationSuccess else { throw FXError("Administrator authorization was refused or cancelled (\(status)).") }
        var argv = arguments.map { strdup($0) }
        defer { argv.forEach { free($0) } }
        guard argv.allSatisfy({$0 != nil}) else { throw FXError("Could not allocate helper arguments.") }
        argv.append(nil)
        var channel: UnsafeMutablePointer<FILE>?
        let launched = executable.path.withCString { path in
            argv.withUnsafeMutableBufferPointer { buffer in execute(auth,path,0,buffer.baseAddress,&channel) }
        }
        guard launched == errAuthorizationSuccess, let channel = channel else { throw FXError("Could not launch the authorized backup helper (\(launched)).") }
        defer { fclose(channel) }
        event(["event":"diagnostic","details":["stage":"administrator helper launched","authorization":"AuthorizationExecuteWithPrivileges"]])
        // The helper owns its USB deadline. Never abandon a running privileged operation.
        var pending = Data(), buffer = [UInt8](repeating:0,count:8192)
        var lastError = "", expected = ["--check-output","--fm1-check-output"].contains(arguments.first ?? "") ? "ready" : "complete"
        var completed = false, terminal = false, malformed = false
        func receive(_ line: Data) {
            guard !line.isEmpty else { return }
            guard let object = try? JSONSerialization.jsonObject(with:line) as? [String:Any],
                  let kind = object["event"] as? String else { malformed=true; return }
            if terminal { malformed=true }
            if kind == "error" { lastError=object["message"] as? String ?? "Authorized helper failed." }
            if kind == expected { completed=true }
            if kind == "helper_exit" {
                terminal = true
                if object["status"] as? Int != 0 { lastError = lastError.isEmpty ? "Authorized helper failed." : lastError }
            }
            event(object)
        }
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fileno(channel),$0.baseAddress,$0.count) }
            if count < 0 && errno == EINTR { continue }
            if count < 0 { throw FXError("Could not read the authorized helper channel. No backup accepted.") }
            if count == 0 { break }
            pending.append(contentsOf:buffer.prefix(count))
            while let newline=pending.firstIndex(of:10) {
                receive(Data(pending[..<newline])); pending.removeSubrange(...newline)
            }
            if pending.count > 65536 { malformed=true; pending.removeAll() }
        }
        if !pending.isEmpty { malformed=true }
        guard completed, terminal, !malformed, lastError.isEmpty else {
            throw FXError(lastError.isEmpty ? "Authorized helper stopped without a valid completion record. No verified backup was created." : lastError)
        }
    }
    #endif

    init() throws {
        let candidates = ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
        guard let resources = Bundle.main.resourceURL else { throw FXError("App resources are unavailable.") }
        let helper = resources.appendingPathComponent("Backup/dump.py")
        guard FileManager.default.fileExists(atPath: helper.path) else { throw FXError("Backup support is missing from this app bundle.") }
        python = candidates.first(where: { FileManager.default.isExecutableFile(atPath:$0) }).map { URL(fileURLWithPath:$0) }
        script = helper
        native = resources.deletingLastPathComponent().appendingPathComponent("MacOS/PocketFXBackup")
        fm1Native = resources.deletingLastPathComponent().appendingPathComponent("MacOS/PocketFM1Backup")
        tankProNative = resources.deletingLastPathComponent().appendingPathComponent("MacOS/PocketTankProBackup")
    }

    func run(_ arguments: [String], administrator: Bool = false, nativeUSB: Bool = false, event: @escaping ([String: Any]) -> Void = { _ in }) throws {
        let process = Process()
        let executable: URL, helperArguments: [String]
        if administrator || nativeUSB {
            let fm1 = arguments.first?.hasPrefix("--fm1-") == true
            if fm1 && ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 14 {throw FXError("Integrated FM-1 backup requires macOS 14 or newer.")}
            executable = arguments.first=="--tank-pro-dump" ? tankProNative : (fm1 ? fm1Native : native)
            guard FileManager.default.isExecutableFile(atPath:executable.path) else { throw FXError("Native USB backup support is missing. Reinstall this app.") }
            helperArguments = arguments
        } else {
            guard let python = python else { throw FXError("The standard USB path needs Python 3.9+. Use the native administrator backup action, or install Python 3.") }
            executable = python; helperArguments = ["-I","-S","-B",script.path] + arguments
        }
        if administrator {
            #if os(macOS)
            try authorize(arguments,executable:executable,event:event)
            return
            #else
            throw FXError("Direct administrator authorization requires macOS.")
            #endif
        }
        process.executableURL = executable
        process.arguments = helperArguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 900)
        timer.setEventHandler { if process.isRunning { process.terminate() } }
        timer.resume()
        defer { timer.cancel() }
        var pending = Data()
        var lastError = ""
        var completed = false
        var reportedError = false
        func receive(_ line: Data) {
            guard !line.isEmpty else { return }
            if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                if object["event"] as? String == "error" { reportedError=true; lastError = object["message"] as? String ?? "Backup helper failed." }
                if object["event"] as? String == "helper_exit", let status = object["status"] as? Int, status != 0 {
                    reportedError=true
                    if lastError.isEmpty { lastError="Administrator backup helper exited with status \(status)." }
                }
                if ["complete", "ready"].contains(object["event"] as? String ?? "") { completed = true }
                event(object)
            } else if let text = String(data: line, encoding: .utf8), !reportedError { lastError = String(text.suffix(2000)) }
        }
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            pending.append(chunk)
            while let newline = pending.firstIndex(of: 10) {
                receive(Data(pending[..<newline]))
                pending.removeSubrange(...newline)
            }
            if pending.count > 65536 { process.terminate(); lastError = "Unexpected backup helper output."; break }
        }
        receive(pending)
        process.waitUntilExit()
        guard process.terminationStatus == 0, completed, !reportedError else {
            throw FXError(lastError.isEmpty ? "Backup helper stopped or timed out. No verified backup was created." : lastError)
        }
    }
}


