// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CryptoKit
import AppKit
import UniformTypeIdentifiers
struct PadFirmwareFile {
    let url: URL, info: WirelessPackageInfo, sha: String
    var experimental: Bool { sha == PadWriteAdmission.experimental || sha == PadWriteAdmission.pocket004 }
    static func choose() throws -> PadFirmwareFile? {
        let panel = NSOpenPanel();panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        panel.allowedContentTypes=[UTType(filenameExtension:"fwsc") ?? .data]
        guard panel.runModal() == .OK, let url=panel.url else { return nil }
        let v=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard v.isRegularFile == true, v.isSymbolicLink != true, let size=v.fileSize, size > 0, size <= WirelessPackageInfo.maxBytes else { throw PadRCSPError("Not a bounded regular firmware file") }
        let d=try Data(contentsOf:url)
        return PadFirmwareFile(url:url,info:try WirelessPackageInfo.parse(Array(d)),sha:SHA256.hash(data:d).map{String(format:"%02x",$0)}.joined())
    }
}
