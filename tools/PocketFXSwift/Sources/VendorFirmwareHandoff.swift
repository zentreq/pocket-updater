// SPDX-License-Identifier: GPL-3.0-only
import AppKit

enum VendorFirmwareHandoff {
    enum Transport {case usb, bluetooth}
    static let usbDownload=URL(string:"https://yms-file-store.oss-cn-hongkong.aliyuncs.com/software/pc/M-UPGRADE.dmg")!
    static let bleDownload=URL(string:"https://apps.apple.com/de/app/sincoota/id6505131053?platform=mac")!
    static func open(_ transport:Transport) {
        let names=transport == .usb ? ["M-UPGRADE.app","M-Upgrade.app"] : ["SincoOTA.app"]
        let roots=[URL(fileURLWithPath:"/Applications",isDirectory:true),FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")]
        for root in roots {for name in names {let app=root.appendingPathComponent(name);if FileManager.default.fileExists(atPath:app.path){NSWorkspace.shared.open(app);return}}}
        let p=NSOpenPanel();p.canChooseDirectories=false;p.canChooseFiles=true;p.allowsMultipleSelection=false;p.message="Select the official installed \(names[0]) or Cancel to open its download page."
        if p.runModal() == .OK,let url=p.url,names.contains(url.lastPathComponent),url.pathExtension=="app" {NSWorkspace.shared.open(url)}
        else {NSWorkspace.shared.open(transport == .usb ? usbDownload : bleDownload)}
    }
}
