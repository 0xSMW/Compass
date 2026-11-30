import Foundation
import XCTest
@testable import CompassCore

/// The wipe ledger remembers what the sync state file holds only once a write went through.
final class WipeLedgerTests: XCTestCase {
    let key = Fixtures.todayKey
    struct DiskFull: Error {}

    var old: WipeRecord { WipeRecord(wipedAt: Fixtures.date(key, 8), appliedWipe: Fixtures.date(key, 8)) }
    var new: WipeRecord { WipeRecord(wipedAt: Fixtures.date(key, 10), appliedWipe: Fixtures.date(key, 10)) }

    /// A state write that fails (full disk) leaves the ledger as it was: the file still holds the old wipe.
    func testAFailedWriteLeavesTheLedgerUnchanged() {
        let ledger = WipeLedger(onDisk: old)
        var attempted: [WipeRecord] = []
        XCTAssertThrowsError(try ledger.record(new, storeHoldsModel: true) { record in
            attempted.append(record)
            throw DiskFull()
        })
        XCTAssertEqual(attempted, [new], "the new wipe was what it tried to write")
        XCTAssertEqual(ledger.recorded, old)
    }

    /// The next write that goes through records it.
    func testTheNextSuccessfulWriteRecordsIt() throws {
        let ledger = WipeLedger(onDisk: old)
        var file = old
        _ = try? ledger.record(new, storeHoldsModel: true) { _ in throw DiskFull() }
        XCTAssertEqual(file, old)

        let written = try ledger.record(new, storeHoldsModel: true) { file = $0 }
        XCTAssertEqual(written, new)
        XCTAssertEqual(file, new)
        XCTAssertEqual(ledger.recorded, new)
    }

    /// While the store doesn't hold the filtered snapshot, what is written is what the file had, whether
    /// or not that write goes through; a failed one never moves the ledger forward.
    func testAFailedWriteWhileTheStoreLagsKeepsTheOldWipe() throws {
        let ledger = WipeLedger(onDisk: old)
        XCTAssertEqual(try ledger.record(new, storeHoldsModel: false) { _ in }, old)
        _ = try? ledger.record(new, storeHoldsModel: true) { _ in throw DiskFull() }
        XCTAssertEqual(ledger.recorded, old)
        XCTAssertEqual(try ledger.record(new, storeHoldsModel: true) { _ in }, new)
    }
}

/// The audio purge after a wipe waits until the merge read every device's envelope.
final class AudioPurgeTests: XCTestCase {
    func testPurgesWhenEveryEnvelopeWasRead() {
        let files = [EnvelopeFile(name: "a.json", isDownloaded: true), EnvelopeFile(name: "b.json", isDownloaded: true)]
        XCTAssertTrue(AudioSyncPlan.mayPurge(envelopeFiles: files, merged: ["a.json", "b.json"]))
        XCTAssertTrue(AudioSyncPlan.mayPurge(envelopeFiles: [], merged: []))
    }

    /// Another device's envelope is still an iCloud placeholder: the recordings it uses are unknown here.
    func testWaitsWhileAnEnvelopeIsNotDownloaded() {
        let files = [EnvelopeFile(name: "a.json", isDownloaded: true), EnvelopeFile(name: "b.json", isDownloaded: false)]
        XCTAssertFalse(AudioSyncPlan.mayPurge(envelopeFiles: files, merged: ["a.json"]))
        XCTAssertFalse(AudioSyncPlan.mayPurge(envelopeFiles: files, merged: ["a.json", "b.json"]))
    }

    /// Downloaded but not read into the merge (unreadable, or it landed after the read).
    func testWaitsForAnEnvelopeTheMergeDidNotRead() {
        let files = [EnvelopeFile(name: "a.json", isDownloaded: true), EnvelopeFile(name: "c.json", isDownloaded: true)]
        XCTAssertFalse(AudioSyncPlan.mayPurge(envelopeFiles: files, merged: ["a.json"]))
    }

    /// The pull after the placeholder lands purges with full knowledge.
    func testThePullAfterItLandsPurges() {
        var files = [EnvelopeFile(name: "a.json", isDownloaded: true), EnvelopeFile(name: "b.json", isDownloaded: false)]
        XCTAssertFalse(AudioSyncPlan.mayPurge(envelopeFiles: files, merged: ["a.json"]))
        files[1].isDownloaded = true
        XCTAssertTrue(AudioSyncPlan.mayPurge(envelopeFiles: files, merged: ["a.json", "b.json"]))
    }
}
