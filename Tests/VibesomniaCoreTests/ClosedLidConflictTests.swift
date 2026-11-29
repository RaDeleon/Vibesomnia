// Copyright © 2026 Angelo De Leon. SPDX-License-Identifier: AGPL-3.0-only
import XCTest
@testable import VibesomniaCore

final class ClosedLidConflictTests: XCTestCase {
    private let earlierBoot = ClosedLidSessionMarker(nonce: "owned", bootSession: "boot-A",
                                                     startedAt: Date(timeIntervalSince1970: 1000))

    private func classify(sleepDisabled: Bool = false, lockExists: Bool = false, recordUID: UInt32? = nil,
                          workerAlive: Bool = false, marker: ClosedLidSessionMarker? = nil,
                          boot: String? = "boot-B") -> ClosedLidConflict {
        ClosedLidConflict.classify(sleepDisabled: sleepDisabled, lockExists: lockExists, recordUID: recordUID,
                                   recordWorkerAlive: workerAlive, currentUID: 501,
                                   marker: marker, currentBootSession: boot)
    }

    func testNormalAcquisitionHasNoConflict() {
        XCTAssertEqual(classify(), .clear)
        // A leftover marker alone never blocks a start from verified normal state.
        XCTAssertEqual(classify(marker: earlierBoot), .clear)
        XCTAssertEqual(ClosedLidConflict.clear.message(), "")
    }

    func testExternalOverrideWithoutEvidenceIsReportedAsUnknownOwner() {
        XCTAssertEqual(classify(sleepDisabled: true), .unownedOverride)
        // Same boot: Vibesomnia's worker would have kept its record, so the owner is unknown.
        XCTAssertEqual(classify(sleepDisabled: true, marker: earlierBoot, boot: "boot-A"), .unownedOverride)
        // No boot identity available: never guess.
        XCTAssertEqual(classify(sleepDisabled: true, marker: earlierBoot, boot: nil), .unownedOverride)
        let empty = ClosedLidSessionMarker(nonce: "owned", bootSession: "")
        XCTAssertEqual(classify(sleepDisabled: true, marker: empty), .unownedOverride)
    }

    func testInterruptedSessionFromEarlierBootIsIdentified() {
        XCTAssertEqual(classify(sleepDisabled: true, marker: earlierBoot), .interruptedByRestart)
    }

    func testOwnedRecordsTakePriorityOverTheFlag() {
        for flag in [true, false] {
            XCTAssertEqual(classify(sleepDisabled: flag, lockExists: true, recordUID: 501), .ownRecoveryNeeded)
            XCTAssertEqual(classify(sleepDisabled: flag, lockExists: true, recordUID: 501, workerAlive: true),
                           .anotherGuardActive)
            XCTAssertEqual(classify(sleepDisabled: flag, lockExists: true, recordUID: 502, workerAlive: true),
                           .otherUserGuard)
            XCTAssertEqual(classify(sleepDisabled: flag, lockExists: true, marker: earlierBoot), .incompleteRecord)
        }
    }

    func testMessagesNeverOfferSilentResetAndNameManualStepsOnlyForUnownedFlags() {
        let manual = "sudo pmset -a disablesleep 0"
        XCTAssertTrue(ClosedLidConflict.unownedOverride.message().contains(manual))
        XCTAssertTrue(ClosedLidConflict.interruptedByRestart.message().contains(manual))
        XCTAssertTrue(ClosedLidConflict.unownedOverride.message().contains("won't change it"))
        XCTAssertTrue(ClosedLidConflict.ownRecoveryNeeded.message().contains("Recover session"))
        XCTAssertFalse(ClosedLidConflict.ownRecoveryNeeded.message().contains(manual))
        XCTAssertFalse(ClosedLidConflict.anotherGuardActive.message().contains(manual))
        XCTAssertFalse(ClosedLidConflict.otherUserGuard.message().contains(manual))
    }

    func testOtherRunningCopiesAreMentionedWithoutClaimingOwnership() {
        XCTAssertFalse(ClosedLidConflict.unownedOverride.message().contains("copy"))
        XCTAssertTrue(ClosedLidConflict.unownedOverride.message(otherRunningCopies: 1)
            .hasSuffix("Another copy of Vibesomnia is also running; quit copies you don't use."))
        XCTAssertTrue(ClosedLidConflict.unownedOverride.message(otherRunningCopies: 2)
            .contains("2 other copies of Vibesomnia are also running"))
    }

    func testMarkerRoundTrips() throws {
        let data = try JSONEncoder().encode(earlierBoot)
        XCTAssertEqual(try JSONDecoder().decode(ClosedLidSessionMarker.self, from: data), earlierBoot)
    }
}
