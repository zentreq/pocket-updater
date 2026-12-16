// SPDX-License-Identifier: GPL-3.0-only
// Adapted from Pocket Updater's direct administrator backup launcher.
import Foundation
import Security
import IOKit.pwr_mgt
import Darwin

struct RecoveryAuthorization {
    static func validateAdministratorArguments(_ a:[String]) throws {
        let mode=a.first ?? ""
        let planning=mode=="--tank-pro-prct-plan"
        let install=mode=="--tank-pro-install-prct"
        let dump=mode=="--tank-pro-dump"
        guard dump || planning || (install && PRCTInstaller.hardwareWritesEnabled),
              a.count==(dump ? 7 : (install ? 14 : 11)),
              a[1]=="--output",a[3]=="--loader",a[5]=="--stock",
              [a[2],a[4],a[6]].allSatisfy({$0.hasPrefix("/")}),
              a.allSatisfy({!$0.utf8.contains(0)}) else {
            throw StudioError.message("Invalid or locked ROM helper request.")
        }
        if planning || install {
            guard a[7]=="--image",a[8].hasPrefix("/"),a[9]=="--sha256",
                  a[10].range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else {
                throw StudioError.message("Invalid PRCT input.")
            }
        }
        if install {
            guard a[11]=="--expected-before",a[12].range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
                  a[13]=="--confirm-independent-rom" else {
                throw StudioError.message("Independent ROM recovery and a fresh plan are required.")
            }
        }
    }
    // Inspired by M-Flasher's documented macOS authorization architecture.
    // No shell, generic command execution, persistent daemon or private entitlement.
    private typealias Execute = @convention(c) (AuthorizationRef, UnsafePointer<CChar>, UInt32,
        UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, UnsafeMutablePointer<UnsafeMutablePointer<FILE>?>?) -> OSStatus

    private static func executeFunction() throws -> Execute {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "AuthorizationExecuteWithPrivileges") else {
            throw StudioError.message("This macOS does not provide the required direct administrator authorization API. Backup stopped.")
        }
        return unsafeBitCast(symbol,to:Execute.self)
    }

    static func run(_ arguments: [String], event: ([String:Any]) -> Void) throws {
        let executable=Bundle.main.bundleURL.resolvingSymlinksInPath().appendingPathComponent("Contents/MacOS/PocketTankProBackup")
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
            throw StudioError.message("The installed application or native helper failed its integrity check. Reinstall Tank Studio.")
        }
        var assertion: IOPMAssertionID = 0
        guard IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Tank Studio ROM recovery" as CFString, &assertion) == kIOReturnSuccess else {
            throw StudioError.message("Could not prevent idle sleep. No USB operation started.")
        }
        defer { IOPMAssertionRelease(assertion) }
        var auth: AuthorizationRef?
        let created = AuthorizationCreate(nil,nil,[],&auth)
        guard created == errAuthorizationSuccess, let auth = auth else { throw StudioError.message("Could not create administrator authorization (\(created)).") }
        defer { AuthorizationFree(auth,[]) }
        let status = "system.privilege.admin".withCString { rightName -> OSStatus in
            var item = AuthorizationItem(name:rightName,valueLength:0,value:nil,flags:0)
            return withUnsafeMutablePointer(to:&item) { itemPointer in
                var rights = AuthorizationRights(count:1,items:itemPointer)
                return AuthorizationCopyRights(auth,&rights,nil,[.interactionAllowed,.extendRights,.preAuthorize],nil)
            }
        }
        guard status == errAuthorizationSuccess else { throw StudioError.message("Administrator authorization was refused or cancelled (\(status)).") }
        var argv = arguments.map { strdup($0) }
        defer { argv.forEach { free($0) } }
        guard argv.allSatisfy({$0 != nil}) else { throw StudioError.message("Could not allocate helper arguments.") }
        argv.append(nil)
        var channel: UnsafeMutablePointer<FILE>?
        let launched = executable.path.withCString { path in
            argv.withUnsafeMutableBufferPointer { buffer in execute(auth,path,0,buffer.baseAddress,&channel) }
        }
        guard launched == errAuthorizationSuccess, let channel = channel else { throw StudioError.message("Could not launch the authorized backup helper (\(launched)).") }
        defer { fclose(channel) }
        event(["event":"diagnostic","details":["stage":"administrator helper launched","authorization":"AuthorizationExecuteWithPrivileges"]])
        // The helper owns its USB deadline. Never abandon a running privileged operation.
        var pending = Data(), buffer = [UInt8](repeating:0,count:8192)
        var lastError = ""
        let expected = "complete"
        var completed = false, terminal = false, malformed = false
        func receive(_ line: Data) {
            guard !line.isEmpty else { return }
            guard let object = try? JSONSerialization.jsonObject(with:line) as? [String:Any],
                  let kind = object["event"] as? String else { malformed=true; return }
            if terminal { malformed=true }
            if kind == "error" { lastError=object["message"] as? String ?? "Authorized helper failed." }
            if kind == expected { if completed { malformed=true }; completed=true }
            if kind == "helper_exit" {
                terminal = true
                if (object["status"] as? Int) != 0 { lastError = lastError.isEmpty ? "Authorized helper failed." : lastError }
            }
            event(object)
        }
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fileno(channel),$0.baseAddress,$0.count) }
            if count < 0 && errno == EINTR { continue }
            if count < 0 { throw StudioError.message("Could not read the authorized helper channel. No backup accepted.") }
            if count == 0 { break }
            pending.append(contentsOf:buffer.prefix(count))
            while let newline=pending.firstIndex(of:10) {
                receive(Data(pending[..<newline])); pending.removeSubrange(...newline)
            }
            if pending.count > 65536 { malformed=true; pending.removeAll() }
        }
        if !pending.isEmpty { malformed=true }
        guard completed, terminal, !malformed, lastError.isEmpty else {
            throw StudioError.message(lastError.isEmpty ? "Authorized helper stopped without a valid completion record. No verified backup was created." : lastError)
        }
    }
}
