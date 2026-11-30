import XCTest
@testable import CompassCore

/// Reminders after a flight, I3's zone names, 12/24-hour times, the newer-store gate, the export's
/// states and late step ideas.
final class ReminderTriggerTests: XCTestCase {
    private var cal: Calendar { Fixtures.calendar }

    private func plan(pinned: String?) -> (plan: [PlannedReminder], calendar: Calendar) {
        var snap = Fixtures.snapshot(today: Fixtures.today())
        snap.settings.timeZoneID = pinned
        var calendar = cal
        if let pinned { calendar.timeZone = TimeZone(identifier: pinned)! }
        return (NotificationPlanner(calendar: calendar).schedule(snapshot: snap, now: Fixtures.date(Fixtures.todayKey, 14)), calendar)
    }

    func testFollowingTheDeviceTriggersFloat() {
        let (plan, calendar) = plan(pinned: nil)
        XCTAssertFalse(plan.isEmpty)
        for reminder in plan {
            let c = ReminderTrigger.components(for: reminder, calendar: calendar, pinnedZoneID: nil)
            XCTAssertNil(c.timeZone, "\(reminder.identifier) carries a zone, so it would fire at the old zone's time after a flight")
            XCTAssertEqual(c.calendar?.identifier, .gregorian)
            XCTAssertEqual(c.calendar?.timeZone, TimeZone.autoupdatingCurrent)
            XCTAssertEqual(c.hour, reminder.time.hour)
            XCTAssertEqual(c.minute, reminder.time.minute)
        }
        let weekly = plan.first { $0.repeatsWeekly && $0.kind == .morning }!
        let c = ReminderTrigger.components(for: weekly, calendar: calendar, pinnedZoneID: nil)
        XCTAssertEqual(c.weekday, weekly.weekday)
        XCTAssertNil(c.year)
        XCTAssertNil(c.day)
        // Tonight's one-off: wall-clock date and time, no instant.
        let tonight = plan.first { !$0.repeatsWeekly && $0.day == Fixtures.todayKey }!
        let t = ReminderTrigger.components(for: tonight, calendar: calendar, pinnedZoneID: nil)
        XCTAssertEqual([t.year, t.month, t.day, t.hour, t.minute], [2026, 11, 10, 21, 0])
        XCTAssertNil(t.weekday)
    }

    func testPinnedRhythmKeepsItsZone() {
        let (plan, calendar) = plan(pinned: "Asia/Bangkok")
        for reminder in plan {
            let c = ReminderTrigger.components(for: reminder, calendar: calendar, pinnedZoneID: "Asia/Bangkok")
            XCTAssertEqual(c.timeZone?.identifier, "Asia/Bangkok")
            XCTAssertEqual(c.calendar?.timeZone.identifier, "Asia/Bangkok")
            XCTAssertEqual(c.hour, reminder.time.hour)
        }
    }

    func testUnknownPinnedZoneFloats() {
        let (plan, calendar) = plan(pinned: nil)
        let c = ReminderTrigger.components(for: plan[0], calendar: calendar, pinnedZoneID: "Not/AZone")
        XCTAssertNil(c.timeZone)
    }
}

final class TimeZoneNameTests: XCTestCase {
    private let gb = Locale(identifier: "en_GB")

    func testNamesTheZoneNotACityInIt() {
        // Boston is on America/New_York, Delhi on Asia/Kolkata, Seattle on America/Los_Angeles.
        XCTAssertEqual(TimeZoneRules.zoneName(for: "America/New_York", locale: gb), "Eastern Time")
        XCTAssertEqual(TimeZoneRules.zoneName(for: "America/Los_Angeles", locale: gb), "Pacific Time")
        XCTAssertEqual(TimeZoneRules.zoneName(for: "Asia/Kolkata", locale: gb), "India Standard Time")
        for id in ["America/New_York", "Asia/Kolkata", "America/Los_Angeles", "Asia/Tokyo", "Asia/Bangkok"] {
            let name = TimeZoneRules.zoneName(for: id, locale: gb)
            XCTAssertFalse(name.contains(TimeZoneRules.city(for: id)), "\(id) → \(name)")
        }
    }

    func testUnknownZoneFallsBackToTheIdentifier() {
        XCTAssertEqual(TimeZoneRules.zoneName(for: "Nowhere/Some_Place", locale: gb), "Some Place")
    }

    func testNoticeCopy() {
        let change = TimeZoneChange(previousID: "America/Los_Angeles", currentID: "America/New_York")
        let copy = TimeZoneNoticeCopy(change: change, morning: "07:00", evening: "21:00", locale: gb)
        XCTAssertEqual(copy.text, "Your phone is on Eastern Time. Today and your 07:00 and 21:00 now follow it.")
        XCTAssertEqual(copy.okLabel, "OK, follow Eastern Time")
        XCTAssertEqual(copy.keepTitle, "Keep Pacific Time")
        XCTAssertFalse(copy.text.contains("New York"))
    }
}

final class TimeFormatTests: XCTestCase {
    func testLocalesPickTheirClock() {
        XCTAssertTrue(TimeFormatRules.uses24Hour(locale: Locale(identifier: "en_GB")))
        XCTAssertTrue(TimeFormatRules.uses24Hour(locale: Locale(identifier: "de_DE")))
        XCTAssertFalse(TimeFormatRules.uses24Hour(locale: Locale(identifier: "en_US")))
    }

    func testTimeText() {
        let morning = TimeOfDay(hour: 7, minute: 0), evening = TimeOfDay(hour: 21, minute: 15)
        XCTAssertEqual(morning.text(uses24Hour: true), "07:00")
        XCTAssertEqual(evening.text(uses24Hour: true), "21:15")
        XCTAssertEqual(morning.text(uses24Hour: false), "7:00 AM")
        XCTAssertEqual(evening.text(uses24Hour: false), "9:15 PM")
        XCTAssertEqual(TimeOfDay(hour: 0, minute: 30).text(uses24Hour: false), "12:30 AM")
        XCTAssertEqual(TimeOfDay(hour: 12, minute: 0).text(uses24Hour: false), "12:00 PM")
        // The fixtures' locale keeps the boards' 24-hour times, so screenshots don't change.
        XCTAssertEqual(evening.text(locale: Fixtures.calendar.locale!), "21:15")
        XCTAssertEqual(evening.text(locale: Locale(identifier: "en_US")), "9:15 PM")
    }
}

final class StoreProblemPresentationTests: XCTestCase {
    func testNewerStoreBlocksTheWholeApp() {
        XCTAssertEqual(StoreProblemPresentation.of(nil), .none)
        XCTAssertEqual(StoreProblemPresentation.of(StoreProblem(kind: .corrupt, quarantinedCopy: nil)), .alertOnce)
        let newer = StoreProblem(kind: .newerSchema(CompassSnapshot.currentSchema + 1), quarantinedCopy: URL(fileURLWithPath: "/tmp/x.json"))
        XCTAssertEqual(StoreProblemPresentation.of(newer), .blockingUpdateScreen)
    }

    func testNewerStoreOnDiskIsKeptAndBlocks() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("compass.json")
        let newer = "{\"schemaVersion\": \(CompassSnapshot.currentSchema + 1), \"days\": {}}"
        try Data(newer.utf8).write(to: file)
        let store = JSONFileStore(url: file)
        let read = store.loadRecovering()
        XCTAssertEqual(StoreProblemPresentation.of(read.problem), .blockingUpdateScreen)
        XCTAssertNotNil(read.problem?.quarantinedCopy)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), newer, "the newer file is never overwritten")
    }
}

final class ExportStateTests: XCTestCase {
    func testOneExportAtATime() {
        XCTAssertEqual(ExportState.idle.start(), .preparing)
        XCTAssertNil(ExportState.preparing.start(), "a second tap while preparing does nothing")
        XCTAssertEqual(ExportState.failed.start(), .preparing, "after a failure the row tries again")
        let url = URL(fileURLWithPath: "/tmp/Compass export.zip")
        XCTAssertNil(ExportState.ready([url]).start())
    }

    func testEmptyResultIsAFailureNotAnEmptyShareSheet() {
        XCTAssertEqual(ExportState.finished([]), .failed)
        XCTAssertNil(ExportState.finished([]).readyURLs)
        let url = URL(fileURLWithPath: "/tmp/Compass export.zip")
        XCTAssertEqual(ExportState.finished([url]).readyURLs, [url])
    }
}

final class LateIdeaTests: XCTestCase {
    func testReplyOnlyLandsWhereTheUserIsWaiting() {
        XCTAssertTrue(MorningRules.acceptsIdeaReply(requestedOn: .b3, current: .b3, requestIsCurrent: true, recording: false))
        XCTAssertTrue(MorningRules.acceptsIdeaReply(requestedOn: .b6, current: .b6, requestIsCurrent: true, recording: false))
        // Moved on: speaking a step (B2), typing it (B5), naming their own (B4), or out of the morning.
        for current in [ScreenID.b2, .b5, .b4, .c3, .b1] {
            XCTAssertFalse(MorningRules.acceptsIdeaReply(requestedOn: .b3, current: current, requestIsCurrent: true, recording: false), "\(current)")
        }
        XCTAssertFalse(MorningRules.acceptsIdeaReply(requestedOn: .b3, current: .b3, requestIsCurrent: true, recording: true))
        XCTAssertFalse(MorningRules.acceptsIdeaReply(requestedOn: .b3, current: .b3, requestIsCurrent: false, recording: false),
                       "a reply to an older request (left and came back) is dropped")
    }

    func testDelayedFakeCanBeCancelled() async throws {
        let cloud = FakeCloudAssist(isEnabled: true, suggestionDelay: 5)
        let goal = Fixtures.snapshot(today: nil).goal!
        let task = Task { try await cloud.suggestStep(goal: goal, part: nil, size: .regular, recent: []) }
        task.cancel()
        let started = Date()
        do {
            _ = try await task.value
            XCTFail("a cancelled request returned an idea")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(cloud.suggestionRequests, 1)
    }
}
