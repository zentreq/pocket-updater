// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Firmware capabilities are independent of hardware and transport. An adapter
// advertises only the operations it implements, never aspirational features.
enum StudioCapability: String, CaseIterable, Hashable {
    case identify, stockSettingsBackup, rig, presets, scenes, romEntry, physicalNOR, prctInspection, prctInstall
    case nam, impulseResponses, ofx, drums, looper, routing, synth, midiMapping, leds
}
struct StudioFirmwareProfile {
    let hardware: String
    let firmware: String
    let capabilities: Set<StudioCapability>
    func supports(_ capability: StudioCapability) -> Bool { capabilities.contains(capability) }

    static func tankPro(mode: String) -> StudioFirmwareProfile {
        let offline: Set<StudioCapability> = [.identify,.prctInspection]
        switch mode {
        case "Lumen":
            return .init(hardware:"Tank Pro",firmware:"Lumen",capabilities:offline.union([.rig,.presets,.scenes]))
        case "TANK PRO_040":
            return .init(hardware:"Tank Pro",firmware:"Stock v040",capabilities:offline.union([.stockSettingsBackup,.romEntry]))
        case "TANK PRO_038":
            return .init(hardware:"Tank Pro",firmware:"Stock v038",capabilities:offline.union([.stockSettingsBackup]))
        case "WL83 ROM":
            // These are candidate operations; exact USB, JEDEC, stock and image
            // validation and explicit independent recovery confirmation still gate installation.
            return .init(hardware:"Tank Pro",firmware:"WL83 ROM",capabilities:offline.union([.physicalNOR,.prctInstall]))
        default:
            return .init(hardware:"Tank Pro",firmware:"Not identified",capabilities:offline)
        }
    }
}
