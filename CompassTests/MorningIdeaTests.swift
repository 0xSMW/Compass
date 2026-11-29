import XCTest
import CompassCore
@testable import Compass

/// Cloud-enabled planning with a slow step idea (`FakeCloudAssist(suggestionDelay:)`): Skip never waits for
/// the network, and a late idea never replaces the screen the user moved to.
@MainActor
final class MorningIdeaTests: XCTestCase {
    /// B1 at 07:30 on a goal past its first week, cloud help on: planning asks for an idea.
    private func make(delay: TimeInterval) -> (AppModel, FakeCloudAssist) {
        let f = Fixtures.fixture(for: .b1)
        var snapshot = f.snapshot
        snapshot.settings.cloudAssist = true
        let cloud = FakeCloudAssist(isEnabled: true, suggestionDelay: delay)
        let now = f.now
        let model = AppModel(snapshot: snapshot, store: InMemoryStore(snapshot), calendar: f.calendar, now: { now },
                             effects: .none, cloud: cloud)
        return (model, cloud)
    }

    private func settle(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    func testSkipOpensThePlanAtOnceAndTheIdeaLandsThere() async {
        let (model, cloud) = make(delay: 0.4)
        XCTAssertEqual(model.current, .b1)
        model.continueToPlanning() // Skip on B1
        XCTAssertEqual(model.current, .b3, "Skip doesn't wait for the idea")
        XCTAssertNil(model.morningSession.idea)
        XCTAssertTrue(model.morningSession.loadingIdea, "B3 says “Finding a step…”")
        for _ in 0..<40 where model.morningSession.idea == nil { await settle(0.1) }
        XCTAssertNotNil(model.morningSession.idea)
        XCTAssertEqual(model.current, .b3)
        XCTAssertFalse(model.morningSession.loadingIdea)
        XCTAssertEqual(cloud.suggestionRequests, 1)
    }

    func testLateIdeaDoesNotReplaceARecording() async {
        let (model, _) = make(delay: 0.4)
        model.continueToPlanning()
        XCTAssertEqual(model.current, .b3)
        // "Say my own step" while the idea is on its way: B2 takes over.
        model.startMorningListening(.step)
        for _ in 0..<20 where model.current != .b2 { await settle(0.05) }
        XCTAssertEqual(model.current, .b2)
        await settle(0.8)
        XCTAssertEqual(model.current, .b2, "the late idea must not replace B2 while recording")
        XCTAssertNil(model.morningSession.idea)
        _ = await model.voice.stop()
    }

    func testLateIdeaAfterNoStepTodayIsDropped() async {
        let (model, _) = make(delay: 0.3)
        model.continueToPlanning()
        model.noStepToday()
        let left = model.current
        XCTAssertNotEqual(left, .b3)
        await settle(0.6)
        XCTAssertEqual(model.current, left)
        XCTAssertNil(model.morningSession.idea)
    }

    func testNoIdeaComingBackOpensNameYourOwnOnlyIfStillWaiting() async {
        let (model, cloud) = make(delay: 0.3)
        cloud.isOnline = false
        model.continueToPlanning()
        XCTAssertEqual(model.current, .b3)
        for _ in 0..<20 where model.current == .b3 { await settle(0.05) }
        XCTAssertEqual(model.current, .b4, "offline: name it yourself")

        // Typing their own step before the failure arrives: B5 stays.
        let (typing, slow) = make(delay: 0.3)
        slow.isOnline = false
        typing.continueToPlanning()
        typing.openMorningTyping(.step)
        XCTAssertEqual(typing.current, .b5)
        await settle(0.6)
        XCTAssertEqual(typing.current, .b5)
    }

    func testCloudHelpOffGoesStraightToNameYourOwn() {
        let (model, cloud) = make(delay: 0)
        model.setCloudHelp(false)
        model.continueToPlanning()
        XCTAssertEqual(model.current, .b4)
        XCTAssertEqual(cloud.suggestionRequests, 0)
    }
}
