import XCTest
import CompassCore
@testable import Compass

/// The evening on the live path after the UX review: a closed question comes back, "Record again" keeps
/// the saved reflection, Back on D3/D4, a saved evening held past midnight, and typed text holding a
/// tapped reminder.
@MainActor
final class EveningFlowTests: XCTestCase {
    let cal = Fixtures.calendar

    private func day(_ offset: Int) -> DayKey { Fixtures.todayKey.adding(days: offset, calendar: cal) }
    private func at(_ key: DayKey, _ h: Int, _ m: Int = 0) -> Date { Fixtures.date(key, h, m) }

    private func make(_ snapshot: CompassSnapshot, at date: Date) -> (AppModel, TestClock) {
        let clock = TestClock(date)
        let model = AppModel(snapshot: snapshot, store: InMemoryStore(snapshot), calendar: cal, now: { clock.now },
                             effects: .none)
        model.refreshEntryForClock()
        return (model, clock)
    }

    private var typingSnapshot: CompassSnapshot {
        var snap = Fixtures.snapshot(today: Fixtures.today())
        snap.settings.input = .typing
        return snap
    }

    // MARK: Closing the question (review 5)

    func testAClosedEveningStaysOnTodayUntilTheAppIsLeftThenComesBack() {
        let (model, clock) = make(Fixtures.snapshot(today: Fixtures.today()), at: at(day(0), 21, 5))
        XCTAssertEqual(model.current, .d1)
        model.closeEvening()
        XCTAssertEqual(model.current, .c3)
        XCTAssertTrue(model.offersLookBack, "Today offers the look-back")

        clock.now = at(day(0), 21, 40)
        XCTAssertEqual(model.refreshEntryForClock(), .unchanged, "the clock alone doesn't bring it back")
        XCTAssertEqual(model.current, .c3)

        // Leaving the app and opening it again shows the question.
        model.leftApp()
        XCTAssertEqual(model.refreshEntryForClock(), .moved)
        XCTAssertEqual(model.current, .d1)
        XCTAssertFalse(model.offersLookBack)
    }

    func testTodaysLookBackOpensTheQuestion() {
        let (model, _) = make(Fixtures.snapshot(today: Fixtures.today()), at: at(day(0), 21, 5))
        model.closeEvening()
        model.openLookBack()
        XCTAssertEqual(model.path, [.d1])
    }

    func testAddingAStepAfterClosingTheEveningStaysOnToday() {
        let (model, _) = make(Fixtures.snapshot(today: Fixtures.today(step: nil)), at: at(day(0), 21, 30))
        XCTAssertEqual(model.current, .d2)
        model.closeEvening()
        XCTAssertEqual(model.current, .c2)
        model.go(model.todayPlanningScreen)
        model.addTypedStep("call lena", partID: model.morningDefaultPartID)
        XCTAssertEqual(model.today?.step?.title, "Call lena")
        XCTAssertEqual(model.current, .c3, "not straight to “Did you do it?”")
    }

    func testTheEveningReminderOpensAClosedEvening() {
        let (model, _) = make(Fixtures.snapshot(today: Fixtures.today()), at: at(day(0), 21, 5))
        model.closeEvening()
        XCTAssertEqual(model.openFromReminder(), .moved)
        XCTAssertEqual(model.path, [.d1])
    }

    func testAnsweringTheEveningLeavesNothingPutOff() {
        let (model, _) = make(typingSnapshot, at: at(day(0), 21, 5))
        model.beginEvening()
        model.answerEvening(.notToday, kind: .stepOpen)
        model.saveTypedReflection("Sick.")
        model.closeEvening()
        XCTAssertFalse(model.offersLookBack)
        XCTAssertEqual(model.current, .c3)
    }

    // MARK: Back to the question

    func testBackBeforeAnythingIsSaidUndoesDone() async {
        let (model, _) = make(typingSnapshot, at: at(day(0), 21, 5))
        model.beginEvening()
        model.answerEvening(.moved, kind: .stepOpen)
        XCTAssertEqual(model.current, .d3)
        XCTAssertTrue(model.today?.step?.isDone ?? false)
        model.backToEveningQuestion()
        for _ in 0..<50 where model.current != .d1 { await Task.yield() }
        XCTAssertEqual(model.current, .d1)
        XCTAssertFalse(model.today?.step?.isDone ?? true, "Done was undone")
        XCTAssertNil(model.today?.reflection, "nothing saved")
    }

    // MARK: Record again (review 3)

    private func savedEvening() -> (AppModel, TestClock) {
        var today = Fixtures.today(done: true)
        today.reflection = Fixtures.savedReflection
        let (model, clock) = make(Fixtures.snapshot(today: today), at: at(day(0), 21, 40))
        model.beginEvening()
        model.replace(with: .d5)
        return (model, clock)
    }

    func testARedoWithNoWordsOrClosedKeepsTheSavedReflection() {
        let (model, _) = savedEvening()
        let saved = model.today?.reflection

        model.eveningSession.redoing = true
        model.saveEveningTake(transcript: "", recording: nil, transcriptionFailed: true)
        XCTAssertEqual(model.today?.reflection, saved, "an empty take keeps the old one")

        model.eveningSession.redoing = true
        model.saveEveningTake(transcript: "Something else", recording: nil, transcriptionFailed: false, end: .closed)
        XCTAssertEqual(model.today?.reflection, saved, "Close keeps the old one")
    }

    func testARedoWithWordsReplacesTheSavedReflection() {
        let (model, _) = savedEvening()
        model.eveningSession.redoing = true
        model.saveEveningTake(transcript: "Cooked at Sam’s.", recording: nil, transcriptionFailed: false)
        XCTAssertEqual(model.today?.reflection?.transcript, "Cooked at Sam’s.")
        XCTAssertFalse(model.eveningSession.redoing)
        XCTAssertEqual(model.today?.reflection?.partID, Fixtures.savedReflection.partID, "the part stays")
    }

    // MARK: A saved evening past midnight (nit)

    func testASavedEveningIsKeptPastMidnightUntilLeft() {
        let (model, clock) = savedEvening()
        model.savedEveningReleased = false
        clock.now = at(day(1), 0, 5)
        XCTAssertEqual(model.refreshEntryForClock(), .deferred)
        XCTAssertEqual(model.current, .d5)
        model.closeEvening()
        XCTAssertEqual(model.current, .b1, "Close after midnight opens the new day")
    }

    func testASavedEveningLetsTheNewDayInOnceTheAppWasLeft() {
        let (model, clock) = savedEvening()
        model.savedEveningReleased = false
        clock.now = at(day(1), 7, 30)
        model.leftApp()
        XCTAssertEqual(model.refreshEntryForClock(), .moved)
        XCTAssertEqual(model.current, .b1)
    }

    // MARK: A tapped reminder never drops typed text

    func testAReminderWaitsWhileAPastDayIsEdited() {
        let (model, _) = make(Fixtures.snapshot(today: Fixtures.today()), at: at(day(0), 14))
        model.go(.e1)
        model.go(.e4)
        XCTAssertEqual(model.openFromReminder(), .deferred)
        XCTAssertEqual(model.current, .e4)
        model.back()
        XCTAssertEqual(model.refreshEntryForClock(), .moved)
        XCTAssertEqual(model.path, [.c3])
    }

    func testAReminderWaitsWhileAViewHoldsTypedText() {
        let (model, _) = make(Fixtures.snapshot(today: Fixtures.today()), at: at(day(0), 14))
        model.go(.g1)
        model.holdTypedText(true, for: "goal")
        XCTAssertEqual(model.openFromReminder(), .deferred)
        XCTAssertEqual(model.current, .g1)
        model.holdTypedText(false, for: "goal")
        XCTAssertEqual(model.refreshEntryForClock(), .moved)
        XCTAssertEqual(model.path, [.c3])
    }
}
