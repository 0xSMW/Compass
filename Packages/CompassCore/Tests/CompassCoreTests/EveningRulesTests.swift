import XCTest
@testable import CompassCore

/// The evening after the UX review: a title for words with no summary, "Record again" keeping the saved
/// reflection, the evening's longer pause, and when a closed evening comes back.
final class EveningRulesTests: XCTestCase {
    let cal = Fixtures.calendar

    // MARK: Title without a summary (review 1)

    private func words(_ count: Int) -> String {
        (1...count).map { "word\($0)" }.joined(separator: " ")
    }

    func testShortWordsAreTheTitleWithNoTranscriptRow() {
        let r = Reflection(outcome: .moved, transcript: Fixtures.reflectionTranscript, partID: nil, createdAt: Fixtures.referenceDate)
        XCTAssertEqual(ReflectionRules.title(for: r), Fixtures.reflectionTranscript)
        XCTAssertFalse(ReflectionRules.showsTranscript(r))
        XCTAssertEqual(ReflectionRules.headline(from: "  Sick.   Slept most of the day "), "Sick. Slept most of the day")
    }

    func testLongWordsAreTitledByTheirOpeningSentencesAndTheTranscriptHoldsAll() {
        let r = Reflection(outcome: .moved, transcript: Fixtures.unsummarisedReflection, partID: Fixtures.friendsPartID,
                           createdAt: Fixtures.referenceDate)
        XCTAssertGreaterThanOrEqual(Fixtures.unsummarisedReflection.split(separator: " ").count, 120)
        let title = ReflectionRules.title(for: r)
        XCTAssertEqual(title, "Cooked at Sam’s and it was the first proper evening with…",
                       "the first sentence is over the budget, so its first clause-free words")
        XCTAssertLessThanOrEqual(title.count, ReflectionRules.titleBudget)
        XCTAssertTrue(ReflectionRules.showsTranscript(r), "the full words go in the Transcript slot")
        XCTAssertEqual(ReflectionRules.dayTitle(for: r), title, "E2 titles the day the same way")
        XCTAssertEqual(ReflectionRules.summaryDraft(for: r), title, "the pen opens with the title, not the transcript")
    }

    func testHeadlineKeepsWholeSentencesThatFit() {
        let text = "Texted Sam. Friday is on. She is moving to Lisbon in March, so this might be one of the last easy ones."
        XCTAssertEqual(ReflectionRules.headline(from: text), "Texted Sam. Friday is on.")
    }

    func testHeadlineFallsBackToTheFirstClause() {
        let text = "Spent the afternoon on the Ridgeline pricing, then sent it to Lena before dinner and called Priya about the weekend"
        XCTAssertEqual(ReflectionRules.headline(from: text), "Spent the afternoon on the Ridgeline pricing…")
    }

    func testHeadlineCutsAtAWordWithNoPunctuation() {
        let title = ReflectionRules.headline(from: words(40))
        XCTAssertTrue(title.hasSuffix("…"))
        XCTAssertLessThanOrEqual(title.count, ReflectionRules.titleBudget)
        XCTAssertTrue(words(40).hasPrefix(String(title.dropLast())))
        // One endless "word" is cut too.
        let blob = String(repeating: "a", count: 200)
        XCTAssertEqual(ReflectionRules.headline(from: blob).count, ReflectionRules.titleBudget)
    }

    func testASummaryIsStillTheTitle() {
        var r = Reflection(outcome: .moved, transcript: Fixtures.unsummarisedReflection, partID: nil, createdAt: Fixtures.referenceDate)
        r.summary = "Cooked at Sam’s. Lisbon trip before March."
        XCTAssertEqual(ReflectionRules.title(for: r), r.summary)
        XCTAssertEqual(ReflectionRules.dayTitle(for: r), r.summary)
        XCTAssertTrue(ReflectionRules.showsTranscript(r))
    }

    func testDayTitleForAudioOnly() {
        var r = Reflection(outcome: .moved, transcript: "", partID: nil, createdAt: Fixtures.referenceDate)
        XCTAssertEqual(ReflectionRules.dayTitle(for: r), "Saved.")
        r.summaryState = .waitingForNetwork
        XCTAssertEqual(ReflectionRules.dayTitle(for: r), "Saved as audio.")
        XCTAssertFalse(ReflectionRules.showsTranscript(r))
    }

    func testAchievedStepIsTheDoneStepOrTheReflectionTitledLikeE2() {
        let key = Fixtures.todayKey
        let created = Fixtures.referenceDate
        let done = Step(title: "Signed Ridgeline", createdAt: created, completedAt: created)
        let long = Reflection(outcome: .moved, transcript: Fixtures.unsummarisedReflection, partID: nil, createdAt: created)
        XCTAssertEqual(ReflectionRules.achievedStepTitle(for: Day(key: key, step: done, reflection: long)), "Signed Ridgeline")

        let open = Step(title: "Call Lena", createdAt: created)
        let reflected = Day(key: key, step: open, reflection: long)
        XCTAssertEqual(ReflectionRules.achievedStepTitle(for: reflected), ReflectionRules.dayTitle(for: long),
                       "a long reflection is titled, not drawn whole")
        XCTAssertLessThanOrEqual(ReflectionRules.achievedStepTitle(for: reflected).count, ReflectionRules.titleBudget)

        var summarised = long
        summarised.summary = "Cooked at Sam’s."
        XCTAssertEqual(ReflectionRules.achievedStepTitle(for: Day(key: key, reflection: summarised)), "Cooked at Sam’s.")

        let short = Reflection(outcome: .moved, transcript: "Ran 5k.", partID: nil, createdAt: created)
        XCTAssertEqual(ReflectionRules.achievedStepTitle(for: Day(key: key, reflection: short)), "Ran 5k.")
        let wordless = Reflection(outcome: .moved, transcript: "", partID: nil, createdAt: created)
        XCTAssertEqual(ReflectionRules.achievedStepTitle(for: Day(key: key, reflection: wordless)), "")
        XCTAssertEqual(ReflectionRules.achievedStepTitle(for: Day(key: key)), "")
    }

    func testLongReflectionFixture() {
        let key = Fixtures.todayKey
        let snap = Fixtures.withLongReflection(Fixtures.fixture(for: .d5).snapshot, on: key)
        let r = snap.day(key)?.reflection
        XCTAssertNil(r?.summary)
        XCTAssertEqual(r?.transcript, Fixtures.unsummarisedReflection)
        XCTAssertEqual(r?.duration, Fixtures.savedReflection.duration, "audio is kept")
    }

    // MARK: Record again (review 3)

    private let saved = Reflection(outcome: .moved, transcript: "Texted Sam.", summary: "Texted Sam.", duration: 120,
                                   partID: Fixtures.friendsPartID, createdAt: Fixtures.date(Fixtures.todayKey, 21, 20),
                                   audioFileName: "old.m4a")

    private func take(_ words: String, file: String? = "new.m4a") -> Reflection {
        ReflectionRules.draft(outcome: .moved, transcript: words,
                              recording: file.map { Recording(duration: 1, fileName: $0, createdAt: Fixtures.referenceDate) },
                              transcriptionFailed: words.isEmpty, partID: Fixtures.friendsPartID,
                              now: Fixtures.date(Fixtures.todayKey, 21, 40))
    }

    func testFirstAnswerIsSavedAsItIs() {
        let empty = ReflectionRules.settle(take: take("", file: nil), previous: nil, redoing: false, end: .closed)
        XCTAssertFalse(empty.keptPrevious)
        XCTAssertEqual(empty.reflection.transcript, "")
        XCTAssertEqual(empty.deleteAudio, [])

        let audioOnly = ReflectionRules.settle(take: take(""), previous: nil, redoing: false, end: .saved)
        XCTAssertEqual(audioOnly.reflection.audioFileName, "new.m4a")
        XCTAssertEqual(audioOnly.reflection.summaryState, .transcriptionFailed)
    }

    func testRedoWithWordsReplacesAndDeletesTheOldAudio() {
        let result = ReflectionRules.settle(take: take("Called Lena too."), previous: saved, redoing: true, end: .saved)
        XCTAssertFalse(result.keptPrevious)
        XCTAssertEqual(result.reflection.transcript, "Called Lena too.")
        XCTAssertEqual(result.deleteAudio, ["old.m4a"])
    }

    func testRedoClosedKeepsTheOldReflectionWhateverWasSaid() {
        let result = ReflectionRules.settle(take: take("Called Lena too."), previous: saved, redoing: true, end: .closed)
        XCTAssertTrue(result.keptPrevious)
        XCTAssertEqual(result.reflection, saved)
        XCTAssertEqual(result.deleteAudio, ["new.m4a"], "the new take's audio goes, the old one stays")
    }

    func testRedoWithNoWordsKeepsTheOldReflection() {
        for t in [take(""), take("   "), take("", file: nil)] {
            let result = ReflectionRules.settle(take: t, previous: saved, redoing: true, end: .saved)
            XCTAssertTrue(result.keptPrevious)
            XCTAssertEqual(result.reflection, saved)
            XCTAssertFalse(result.deleteAudio.contains("old.m4a"))
        }
    }

    func testTypedRedoReplacesKeepingNoStaleAudio() {
        let typed = take("Typed instead.", file: nil)
        let result = ReflectionRules.settle(take: typed, previous: saved, redoing: true, end: .saved)
        XCTAssertEqual(result.reflection.transcript, "Typed instead.")
        XCTAssertNil(result.reflection.audioFileName)
        XCTAssertEqual(result.deleteAudio, ["old.m4a"])
    }

    func testRedoWithNothingSavedBeforeActsAsAFirstAnswer() {
        let result = ReflectionRules.settle(take: take(""), previous: nil, redoing: true, end: .closed)
        XCTAssertFalse(result.keptPrevious)
        XCTAssertEqual(result.reflection.audioFileName, "new.m4a")
    }

    // MARK: The evening's pause

    func testAReflectionSurvivesAThinkingPause() {
        var answer = SilenceDetector()
        var reflection = SilenceDetector(silence: SilenceDetector.reflectionPause)
        for t in stride(from: 0.0, through: 2.0, by: 0.25) {
            answer.feed(level: 0.6, at: t)
            reflection.feed(level: 0.6, at: t)
        }
        for t in stride(from: 2.25, through: 6.0, by: 0.25) {
            answer.feed(level: 0.01, at: t)
            reflection.feed(level: 0.01, at: t)
        }
        XCTAssertEqual(SilenceDetector().silence, SilenceDetector.answerPause)
        XCTAssertTrue(answer.shouldStop(at: 5, hasWords: true), "a short answer ends on a 2.5 s pause")
        XCTAssertFalse(reflection.shouldStop(at: 5, hasWords: true), "a three-second pause doesn't end a reflection")
        XCTAssertTrue(reflection.shouldStop(at: 8.1, hasWords: true), "a long quiet still does")
    }

    // MARK: Closing the evening (review 5)

    private let today = Fixtures.todayKey
    private var evening: DayPhase { .evening(.stepOpen) }

    func testClosingTheQuestionPutsItOffForTodayOnly() {
        XCTAssertEqual(EveningEntry.closing(phase: evening, today: today), today)
        XCTAssertNil(EveningEntry.closing(phase: .today, today: today), "an answered evening has nothing to put off")
        XCTAssertTrue(EveningEntry.isPutOff(phase: evening, today: today, closedOn: today))
        XCTAssertFalse(EveningEntry.isPutOff(phase: evening, today: today.adding(days: 1, calendar: cal), closedOn: today),
                       "the next evening asks again")
        XCTAssertFalse(EveningEntry.isPutOff(phase: .today, today: today, closedOn: today))
    }

    func testAPutOffEveningLandsOnToday() {
        let day = Fixtures.today()
        XCTAssertEqual(EveningEntry.entry(for: evening, today: day, todayKey: today, closedOn: nil), .d1)
        XCTAssertEqual(EveningEntry.entry(for: evening, today: day, todayKey: today, closedOn: today), .c3,
                       "adding a step from Today after closing the question stays on Today")
        XCTAssertEqual(EveningEntry.entry(for: .evening(.noStep), today: Fixtures.today(step: nil), todayKey: today, closedOn: today), .c2)
        XCTAssertEqual(EveningEntry.entry(for: .today, today: day, todayKey: today, closedOn: today), .c3)
    }

    func testTheEveningComesBackOnceNoLongerPutOff() {
        XCTAssertTrue(EveningEntry.reopens(phase: evening, root: .c3, today: today, closedOn: nil))
        XCTAssertFalse(EveningEntry.reopens(phase: evening, root: .c3, today: today, closedOn: today), "still put off")
        XCTAssertFalse(EveningEntry.reopens(phase: evening, root: .d1, today: today, closedOn: nil), "already showing")
        XCTAssertFalse(EveningEntry.reopens(phase: evening, root: .a2, today: today, closedOn: nil), "onboarding is never pulled")
        XCTAssertFalse(EveningEntry.reopens(phase: evening, root: nil, today: today, closedOn: nil))
        XCTAssertFalse(EveningEntry.reopens(phase: .today, root: .c3, today: today, closedOn: nil), "answered")
        XCTAssertTrue(EveningEntry.offersLookBack(phase: evening, today: today, closedOn: today))
        XCTAssertFalse(EveningEntry.offersLookBack(phase: .today, today: today, closedOn: today))
    }

    func testASavedEveningIsHeldUntilLeft() {
        for id in [ScreenID.d5, .d5L, .d6, .d6b, .d8] {
            XCTAssertTrue(EveningEntry.holdsSavedEvening(current: id, released: false))
            XCTAssertFalse(EveningEntry.holdsSavedEvening(current: id, released: true))
        }
        XCTAssertFalse(EveningEntry.holdsSavedEvening(current: .d1, released: false), "an unanswered question moves on")
        XCTAssertFalse(EveningEntry.holdsSavedEvening(current: .c3, released: false))
    }

    func testTypedTextScreensHoldAReminder() {
        for id in [ScreenID.e4, .a2, .a3, .a4, .a4b, .a4k, .a5] { XCTAssertTrue(EveningEntry.holdsTypedText(id), id.rawValue) }
        for id in [ScreenID.e1, .e2, .h1, .c3, .a6, .a7] { XCTAssertFalse(EveningEntry.holdsTypedText(id), id.rawValue) }
    }

    // MARK: History: a past goal's parts

    func testAPastGoalsDayIsEditedAgainstThatGoalsParts() {
        let past = Fixtures.pastGoals
        let runPart = past[0].parts[0].id
        let day = Day(key: DayKey(year: 2026, month: 3, day: 2), goalID: past[0].id,
                      step: Step(title: "Run 5 km", partID: runPart, createdAt: Fixtures.referenceDate))
        XCTAssertEqual(HistoryDayRules.partsGoal(for: day, showing: Fixtures.goal, current: Fixtures.goal, past: past)?.id, past[0].id)
        XCTAssertEqual(HistoryDayRules.partsGoal(for: day, showing: past[0], current: Fixtures.goal, past: past)?.id, past[0].id)
        let noPart = Day(key: day.key, goalID: nil)
        XCTAssertEqual(HistoryDayRules.partsGoal(for: noPart, showing: past[1], current: Fixtures.goal, past: past)?.id, past[1].id)
        XCTAssertEqual(HistoryDayRules.partsGoal(for: nil, showing: nil, current: Fixtures.goal, past: past)?.id, Fixtures.goal.id)
        let current = Fixtures.today()
        XCTAssertEqual(HistoryDayRules.partsGoal(for: current, showing: Fixtures.goal, current: Fixtures.goal, past: past)?.id, Fixtures.goal.id)
    }
}
