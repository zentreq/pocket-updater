// SPDX-License-Identifier: GPL-3.0-only
// Experimental Galaxia -> Elemental Pro admission. No USB writes in this file.
// This is an independent policy component; integration with the SDK flashing
// view and transport requires a separate reviewed change.
import Foundation

struct CrossflashEvidence {
    let currentIdentity: String
    let freshIdentity: String
    let sourceBackupSHA256: String
    let verifiedSameUnitBackupSHA256: String
    let recoveryRestoredAndBooted: Bool
    let sdkLoaderLayoutReviewed: Bool
    let targetProduct: String
    let targetSHA256: String
    let packageChecksPassed: Bool
    let confirmation: String
}

enum ExperimentalCrossflashAdmission {
    static let target = "ELEMENTAL PRO_004"
    static let targetDigest = "0642a11425d269b2663e0f3bc695d33773b4f20677bcdd62a474c1b1fd751c14"
    static let requiredConfirmation = "CROSSFLASH GALAXIA TO ELEMENTAL PRO V004"
    static func validate(_ e: CrossflashEvidence) throws {
        func require(_ valid: Bool, _ why: String) throws {
            if !valid { throw NSError(domain:"ExperimentalCrossflash",code:1,
                userInfo:[NSLocalizedDescriptionKey:why]) }
        }
        try require(e.currentIdentity.hasPrefix("SDK-Galaxia_"),
                    "Not an SDK Galaxia source device.")
        try require(e.currentIdentity == e.freshIdentity,
                    "Device changed since discovery. Rescan.")
        try require(e.sourceBackupSHA256.count == 64 &&
                    e.sourceBackupSHA256 == e.verifiedSameUnitBackupSHA256,
                    "A verified same-unit Galaxia backup is required.")
        try require(e.recoveryRestoredAndBooted,
                    "Independent ROM restoration and successful stock boot are required.")
        try require(e.sdkLoaderLayoutReviewed,
                    "SDK loader and target flash layout have not been reviewed.")
        try require(e.targetProduct == target && e.targetSHA256 == targetDigest &&
                    e.packageChecksPassed,
                    "Only the original, verified Elemental Pro V004 package is admitted.")
        try require(e.confirmation == requiredConfirmation,
                    "Explicit experimental crossflash confirmation required.")
    }
}
