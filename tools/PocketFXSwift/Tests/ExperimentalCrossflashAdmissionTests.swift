// SPDX-License-Identifier: GPL-3.0-only
// Compile with ExperimentalCrossflashAdmission.swift in the same Swift target.
// This file intentionally performs no device I/O.
import Foundation

func testExperimentalCrossflashAdmission() throws {
    let digest = ExperimentalCrossflashAdmission.targetDigest
    func evidence(_ recovery: Bool, _ reviewed: Bool, _ confirmation: String) -> CrossflashEvidence {
        CrossflashEvidence(currentIdentity:"SDK-Galaxia_912",
          freshIdentity:"SDK-Galaxia_912",
          sourceBackupSHA256:String(repeating:"a",count:64),
          verifiedSameUnitBackupSHA256:String(repeating:"a",count:64),
          recoveryRestoredAndBooted:recovery,sdkLoaderLayoutReviewed:reviewed,
          targetProduct:"ELEMENTAL PRO_004",targetSHA256:digest,
          packageChecksPassed:true,confirmation:confirmation)
    }
    assert((try? ExperimentalCrossflashAdmission.validate(evidence(false,true,
      ExperimentalCrossflashAdmission.requiredConfirmation))) == nil)
    assert((try? ExperimentalCrossflashAdmission.validate(evidence(true,false,
      ExperimentalCrossflashAdmission.requiredConfirmation))) == nil)
    assert((try? ExperimentalCrossflashAdmission.validate(evidence(true,true,""))) == nil)
    try ExperimentalCrossflashAdmission.validate(evidence(true,true,
      ExperimentalCrossflashAdmission.requiredConfirmation))
}
