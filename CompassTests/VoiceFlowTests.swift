import XCTest
import CompassCore
@testable import Compass

/// Voice failures through the live path on the fakes: speech recognition off or without an on-device
/// model, a busy microphone, the system ending a take, the 5-minute cap, and the screen kept awake.
@MainActor
final class VoiceFlowTests: XCTestCase {
    let cal = Fixtures.calendar

    private func make(_ snapshot: CompassSnapshot = Fixtures.snapshot(today: Fixtures.today()), hour: Int = 21, minute: Int = 10,
                      conditions: SystemConditions = .normal,
                      recorder: FakeAudioRecorder = FakeAudioRecorder(),
                      transcriber: FakeSpeechTranscriber = FakeSpeechTranscriber()) -> AppModel {
        let now = Fixtures.date(Fixtures.todayKey, hour, minute)
        let model = AppModel(snapshot: snapshot, store: InMemoryStore(snapshot), calendar: cal, now: { now },
                             effects: .none, conditions: conditions, recorder: recorder, transcriber: transcriber)
        model.refreshEntryForClock()
        return model
    }

    /// Poll the main actor until `condition` holds (the flows start takes in their own Tasks).
    private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    override func tearDown() {
        VoiceStorage.shared.delete("fake.m4a")
        super.tearDown()
    }

    // MARK: #7 · Speech recognition off, no on-device model

    func testSpeechOffStopsTheMorningTakeAndOffersTypingWithTheSettingsLink() async {
        let model = make(hour: 8, transcriber: FakeSpeechTranscriber(permission: .denied))
        model.startMorningListening(.intention)
        await waitUntil { model.morningSession.micProblem != nil }

        XCTAssertEqual(model.morningSession.micProblem, .speechOff)
        XCTAssertFalse(model.voice.isBusy, "nothing recorded: the words couldn't have come out")
        XCTAssertNotEqual(model.current, .b2)
        XCTAssertEqual(model.conditions.speech, .denied, "every dock now knows")
        let dock = ritualMicProblem(model, model.morningSession.micProblem)
        XCTAssertEqual(dock, .speechOff)
        XCTAssertEqual(dock?.blocksRecording, true)
        XCTAssertEqual(dock?.fixTitle, "Turn on speech recognition")
        XCTAssertEqual(dock?.opensSettings, true)
    }

    func testNoOnDeviceModelStopsTheEveningTakeSoTryAgainNeverDeadEnds() async {
        let model = make(transcriber: FakeSpeechTranscriber(hasOnDeviceModel: false))
        model.beginEvening()
        model.answerEvening(.moved, kind: .stepOpen)
        await waitUntil { model.eveningSession.micProblem != nil }

        XCTAssertEqual(model.eveningSession.micProblem, .noSpeechModel)
        XCTAssertFalse(model.voice.isBusy)
        XCTAssertNil(model.eveningDay?.reflection?.audioFileName,
                     "no wordless reflection whose “Try again” could never work")
        XCTAssertNil(VoiceProblem.noSpeechModel.fixTitle, "said plainly, no Settings link")

    }

    func testTheDockKnowsBeforeRecording() {
        var conditions = SystemConditions.normal
        conditions.speechOnDevice = false
        let model = make(hour: 8, conditions: conditions)
        XCTAssertEqual(ritualMicProblem(model, nil), .noSpeechModel, "checked before the mic is tapped")
        XCTAssertTrue(model.voiceSpeechStatus.isUnavailable)
    }

    func testANoteStillRecordsAndKeepsItsAudioWhenSpeechIsOff() async throws {
        var conditions = SystemConditions.normal
        conditions.speech = .denied
        XCTAssertNil(RecordingBlock(conditions), "a note is kept as audio without words")

        let capture = VoiceCapture()
        let started = try await capture.start(recorder: FakeAudioRecorder(), transcriber: FakeSpeechTranscriber(permission: .denied),
                                              keepsAudioWithoutWords: true)
        XCTAssertTrue(started)
        let take = await capture.stop()
        XCTAssertNotNil(take.recording, "the audio is never deleted because the words were unavailable")
        XCTAssertTrue(take.transcriptionFailed)
        XCTAssertEqual(take.transcript, "")
    }

    func testSpeechTurnedBackOnUnlocksTheDock() async {
        let transcriber = FakeSpeechTranscriber(permission: .denied)
        let model = make(hour: 8, transcriber: transcriber)
        model.startMorningListening(.intention)
        await waitUntil { model.morningSession.micProblem != nil }
        XCTAssertEqual(ritualMicProblem(model, model.morningSession.micProblem), .speechOff)

        // Settings › Compass › Speech Recognition on, then back to Compass (the foreground refresh).
        transcriber.permission = .granted
        model.conditions.speech = .granted
        XCTAssertNil(ritualMicProblem(model, model.morningSession.micProblem), "one failure never locks the dock")
    }

    // MARK: A busy microphone (a call)

    func testABusyMicrophoneKeepsTheMicAndTryAgainWorks() async {
        let recorder = FakeAudioRecorder(microphoneInUse: true)
        let model = make(hour: 8, recorder: recorder)
        model.startMorningListening(.intention)
        await waitUntil { model.morningSession.micProblem != nil }

        let problem = ritualMicProblem(model, model.morningSession.micProblem)
        XCTAssertEqual(problem, .unavailable)
        XCTAssertEqual(problem?.blocksRecording, false, "the mic stays")
        XCTAssertEqual(problem?.opensSettings, false, "no “Turn on the microphone” link: it is on")
        XCTAssertEqual(problem?.fixTitle, "Try again")
        XCTAssertEqual(model.conditions.microphone, .granted)

        // The call ends; Try again.
        recorder.microphoneInUse = false
        model.startMorningListening(.intention)
        await waitUntil { model.voice.isListening }
        XCTAssertTrue(model.voice.isListening)
        XCTAssertNil(model.morningSession.micProblem)
        await waitUntil { model.current == .b2 }
        XCTAssertEqual(model.current, .b2)
        await model.voice.discard()
    }

    func testTheMicrophoneOffStillLinksToSettings() async {
        let model = make(hour: 8, recorder: FakeAudioRecorder(permission: .denied))
        model.startMorningListening(.intention)
        await waitUntil { model.morningSession.micProblem != nil }
        XCTAssertEqual(model.morningSession.micProblem, .microphoneOff)
        XCTAssertEqual(ritualMicProblem(model, model.morningSession.micProblem)?.fixTitle, "Turn on the microphone")
    }

    // MARK: #4 · Takes the system ends

    func testTheSystemEndingATakeKeepsWhatWasSaidAndSaysWhy() async throws {
        let recorder = FakeAudioRecorder()
        let capture = VoiceCapture()
        var saved = false
        capture.onSilence = { saved = true }
        let started = try await capture.start(recorder: recorder, transcriber: FakeSpeechTranscriber())
        XCTAssertTrue(started)
        XCTAssertNil(capture.endNotice)

        recorder.endTakeBySystem() // a phone call
        await waitUntil { saved }
        XCTAssertTrue(saved, "the screen saves, as after a pause")
        XCTAssertEqual(capture.endNotice, .interrupted)
        let take = await capture.stop()
        XCTAssertNotNil(take.recording, "what was said is kept")
        XCTAssertFalse(capture.isBusy)

        // The next take clears the notice.
        _ = try await capture.start(recorder: recorder, transcriber: FakeSpeechTranscriber())
        XCTAssertNil(capture.endNotice)
        await capture.discard()
    }

    func testLeavingTheScreenEndsTheTakeAndSaysWhy() async throws {
        let capture = VoiceCapture()
        var saved = false
        capture.onSilence = { saved = true }
        _ = try await capture.start(recorder: FakeAudioRecorder(), transcriber: FakeSpeechTranscriber())
        capture.systemEnded(.backgrounded)
        XCTAssertTrue(saved)
        XCTAssertEqual(capture.endNotice, .backgrounded)
        let take = await capture.stop()
        XCTAssertNotNil(take.recording)
    }

    func testAPhoneCallOnTodaySavesTheNote() async throws {
        let recorder = FakeAudioRecorder()
        let model = make(Fixtures.snapshot(today: Fixtures.today(notes: [])), hour: 14, recorder: recorder)
        let capture = model.voice
        var ended = false
        capture.onSilence = { ended = true }
        _ = try await capture.start(recorder: recorder, transcriber: FakeSpeechTranscriber(), keepsAudioWithoutWords: true)
        recorder.endTakeBySystem()
        await waitUntil { ended }
        XCTAssertTrue(ended)
        // What Today's `finishRecording` does from `onSilence`.
        let take = await capture.stop()
        let note = model.saveVoiceNote(transcript: take.transcript, recording: take.recording)
        XCTAssertNotNil(note)
        XCTAssertEqual(model.today?.notes.count, 1)
        XCTAssertEqual(capture.endNotice, .interrupted, "Today's notes row says why the note stopped")
    }

    func testTheLengthCapSaysWhyTheTakeEnded() async throws {
        let capture = VoiceCapture(maxDuration: 0.3)
        var saved = false
        capture.onSilence = { saved = true }
        _ = try await capture.start(recorder: FakeAudioRecorder(), transcriber: FakeSpeechTranscriber())
        await waitUntil { saved }
        XCTAssertTrue(saved)
        XCTAssertEqual(capture.endNotice, .timeLimit)
        await capture.discard()
    }

    func testAPauseIsNotExplained() async throws {
        let capture = VoiceCapture()
        var saved = false
        capture.onSilence = { saved = true }
        _ = try await capture.start(recorder: FakeAudioRecorder(), transcriber: FakeSpeechTranscriber(), pause: 0.2)
        await waitUntil { saved }
        XCTAssertTrue(saved)
        XCTAssertNil(capture.endNotice, "the user paused: nothing to explain")
        await capture.discard()
    }

    // MARK: #4 · The phone stays awake

    func testThePhoneStaysAwakeWhileATakeRunsAndOnTheBreathingScreen() async throws {
        let model = make(hour: 8)
        model.replace(with: .c3)
        XCTAssertFalse(model.keepsScreenAwake(appActive: true))

        _ = try await model.voice.start(recorder: model.recorder, transcriber: model.transcriber, keepsAudioWithoutWords: true)
        XCTAssertTrue(model.keepsScreenAwake(appActive: true))
        XCTAssertFalse(model.keepsScreenAwake(appActive: false), "restored in the background")
        _ = await model.voice.stop()
        XCTAssertFalse(model.keepsScreenAwake(appActive: true), "restored once the take ends")

        model.replace(with: .b1)
        XCTAssertTrue(model.keepsScreenAwake(appActive: true), "B1 breathes while the user gathers words")
        model.conditions.microphone = .denied
        XCTAssertFalse(model.keepsScreenAwake(appActive: true), "Type instead: nothing to wait for")
    }

    func testAFailedStartRestoresTheIdleTimer() async {
        let model = make(hour: 8, recorder: FakeAudioRecorder(microphoneInUse: true))
        model.replace(with: .b4)
        model.startMorningListening(.step)
        await waitUntil { model.morningSession.micProblem != nil }
        XCTAssertFalse(model.voice.isBusy)
        XCTAssertFalse(model.keepsScreenAwake(appActive: true))
    }
}
