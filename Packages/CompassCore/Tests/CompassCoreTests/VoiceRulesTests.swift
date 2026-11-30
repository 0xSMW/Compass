import XCTest
@testable import CompassCore

final class VoiceRulesTests: XCTestCase {
    // MARK: Speech status

    func testSpeechStatusFromPermissionAndModel() {
        XCTAssertEqual(VoiceRules.speechStatus(permission: .granted, hasOnDeviceModel: true), .available)
        XCTAssertEqual(VoiceRules.speechStatus(permission: .granted, hasOnDeviceModel: false), .noOnDeviceModel)
        XCTAssertEqual(VoiceRules.speechStatus(permission: .denied, hasOnDeviceModel: true), .denied)
        XCTAssertEqual(VoiceRules.speechStatus(permission: .denied, hasOnDeviceModel: false), .denied,
                       "denied wins: the Settings link is the fix the user can make")
        XCTAssertEqual(VoiceRules.speechStatus(permission: .notDetermined, hasOnDeviceModel: true), .notDetermined)
        XCTAssertEqual(VoiceRules.speechStatus(permission: .notDetermined, hasOnDeviceModel: false), .noOnDeviceModel)
        XCTAssertTrue(SpeechStatus.denied.isUnavailable)
        XCTAssertTrue(SpeechStatus.noOnDeviceModel.isUnavailable)
        XCTAssertFalse(SpeechStatus.notDetermined.isUnavailable)
        XCTAssertFalse(SpeechStatus.available.isUnavailable)
    }

    func testConditionsReportSpeechStatus() {
        XCTAssertEqual(SystemConditions.normal.speechStatus, .available)
        XCTAssertEqual(SystemConditions(speech: .denied).speechStatus, .denied)
        XCTAssertEqual(SystemConditions(speechOnDevice: false).speechStatus, .noOnDeviceModel)
    }

    // MARK: Start

    func testStartProblemOrder() {
        XCTAssertNil(VoiceRules.startProblem(microphone: .granted, speech: .available, storageFull: false, keepsAudioWithoutWords: false))
        XCTAssertNil(VoiceRules.startProblem(microphone: .notDetermined, speech: .notDetermined, storageFull: false, keepsAudioWithoutWords: false),
                     "not asked yet: the take asks")
        XCTAssertEqual(VoiceRules.startProblem(microphone: .denied, speech: .denied, storageFull: true, keepsAudioWithoutWords: false), .microphoneOff)
        XCTAssertEqual(VoiceRules.startProblem(microphone: .granted, speech: .denied, storageFull: true, keepsAudioWithoutWords: false), .storageFull)
        XCTAssertEqual(VoiceRules.startProblem(microphone: .granted, speech: .denied, storageFull: false, keepsAudioWithoutWords: false), .speechOff)
        XCTAssertEqual(VoiceRules.startProblem(microphone: .granted, speech: .noOnDeviceModel, storageFull: false, keepsAudioWithoutWords: false), .noSpeechModel)
    }

    func testANoteKeepsItsAudioWhenSpeechIsUnavailable() {
        XCTAssertNil(VoiceRules.startProblem(microphone: .granted, speech: .denied, storageFull: false, keepsAudioWithoutWords: true))
        XCTAssertNil(VoiceRules.startProblem(microphone: .granted, speech: .noOnDeviceModel, storageFull: false, keepsAudioWithoutWords: true))
        XCTAssertEqual(VoiceRules.startProblem(microphone: .denied, speech: .available, storageFull: false, keepsAudioWithoutWords: true), .microphoneOff)
        XCTAssertEqual(VoiceRules.startProblem(microphone: .granted, speech: .available, storageFull: true, keepsAudioWithoutWords: true), .storageFull)
    }

    func testStartErrorsMapToProblems() {
        XCTAssertEqual(VoiceRules.problem(forStartError: RecorderError.permissionDenied), .microphoneOff)
        XCTAssertEqual(VoiceRules.problem(forStartError: RecorderError.storageFull), .storageFull)
        XCTAssertEqual(VoiceRules.problem(forStartError: FakeRecorderFailure.microphoneInUse), .unavailable)
        XCTAssertEqual(VoiceRules.problem(forStartError: CocoaError(.fileWriteUnknown)), .unavailable)
        XCTAssertEqual(VoiceRules.problem(forStartError: VoiceProblem.speechOff), .speechOff)
    }

    // MARK: Dock

    func testUnavailableKeepsTheMicrophoneAndNeverLinksToSettings() {
        let p = VoiceProblem.unavailable
        XCTAssertFalse(p.blocksRecording)
        XCTAssertFalse(p.opensSettings)
        XCTAssertEqual(p.fixTitle, "Try again")
        XCTAssertEqual(p.noticeText, "The microphone isn’t available right now.")
    }

    func testOnlyDeniedPermissionsLinkToSettings() {
        XCTAssertTrue(VoiceProblem.microphoneOff.opensSettings)
        XCTAssertTrue(VoiceProblem.speechOff.opensSettings)
        XCTAssertTrue(VoiceProblem.storageFull.opensSettings)
        XCTAssertFalse(VoiceProblem.noSpeechModel.opensSettings)
        XCTAssertNil(VoiceProblem.noSpeechModel.fixTitle, "nothing in Settings fixes a missing model")
        XCTAssertEqual(VoiceProblem.microphoneOff.fixTitle, "Turn on the microphone")
        XCTAssertEqual(VoiceProblem.speechOff.fixTitle, "Turn on speech recognition")
        XCTAssertEqual(VoiceProblem.microphoneOff.noticeText, "The microphone is off for Compass.")
        XCTAssertNotNil(VoiceProblem.speechOff.wordlessNoteText)
        XCTAssertNotNil(VoiceProblem.noSpeechModel.wordlessNoteText)
        XCTAssertNil(VoiceProblem.microphoneOff.wordlessNoteText)
    }

    func testDockFollowsTheConditionsBeforeTheLastFailure() {
        // Conditions alone.
        XCTAssertNil(VoiceRules.dockProblem(lastFailure: nil, microphone: .granted, speech: .available, storageFull: false))
        XCTAssertEqual(VoiceRules.dockProblem(lastFailure: nil, microphone: .denied, speech: .available, storageFull: false), .microphoneOff)
        XCTAssertEqual(VoiceRules.dockProblem(lastFailure: nil, microphone: .granted, speech: .denied, storageFull: false), .speechOff)
        XCTAssertEqual(VoiceRules.dockProblem(lastFailure: nil, microphone: .granted, speech: .noOnDeviceModel, storageFull: false), .noSpeechModel)
        // A blocking condition beats a transient failure.
        XCTAssertEqual(VoiceRules.dockProblem(lastFailure: .unavailable, microphone: .denied, speech: .available, storageFull: false), .microphoneOff)
        // A transient failure shows (with Try again) while nothing blocks.
        XCTAssertEqual(VoiceRules.dockProblem(lastFailure: .unavailable, microphone: .granted, speech: .available, storageFull: false), .unavailable)
        XCTAssertEqual(VoiceRules.dockProblem(lastFailure: .storageFull, microphone: .granted, speech: .available, storageFull: false), .storageFull)
    }

    func testAPermissionTurnedBackOnUnlocksTheDock() {
        XCTAssertNil(VoiceRules.dockProblem(lastFailure: .microphoneOff, microphone: .granted, speech: .available, storageFull: false))
        XCTAssertNil(VoiceRules.dockProblem(lastFailure: .speechOff, microphone: .granted, speech: .available, storageFull: false))
        XCTAssertNil(VoiceRules.dockProblem(lastFailure: .noSpeechModel, microphone: .granted, speech: .available, storageFull: false))
        // Not confirmed either way (iOS hasn't been asked again): keep what the take reported.
        XCTAssertEqual(VoiceRules.dockProblem(lastFailure: .microphoneOff, microphone: .notDetermined, speech: .available, storageFull: false), .microphoneOff)
        XCTAssertEqual(VoiceRules.dockProblem(lastFailure: .speechOff, microphone: .granted, speech: .notDetermined, storageFull: false), .speechOff)
    }

    // MARK: Screen awake

    func testScreenStaysAwakeWhileATakeRuns() {
        XCTAssertTrue(VoiceRules.keepsScreenAwake(takeInProgress: true, screen: .d3, dockBlocked: false, appActive: true))
        XCTAssertTrue(VoiceRules.keepsScreenAwake(takeInProgress: true, screen: .c3, dockBlocked: false, appActive: true))
        XCTAssertFalse(VoiceRules.keepsScreenAwake(takeInProgress: false, screen: .d3, dockBlocked: false, appActive: true),
                       "restored once the take ends: saved, failed or interrupted")
        XCTAssertFalse(VoiceRules.keepsScreenAwake(takeInProgress: true, screen: .d3, dockBlocked: false, appActive: false),
                       "never while Compass isn't the active app")
    }

    func testBreathingScreenStaysAwakeOnlyWithItsVoiceDock() {
        XCTAssertTrue(VoiceRules.keepsScreenAwake(takeInProgress: false, screen: .b1, dockBlocked: false, appActive: true))
        XCTAssertTrue(VoiceRules.keepsScreenAwake(takeInProgress: false, screen: .b8, dockBlocked: false, appActive: true))
        XCTAssertFalse(VoiceRules.keepsScreenAwake(takeInProgress: false, screen: .b1, dockBlocked: true, appActive: true),
                       "Type instead: nothing breathes")
        XCTAssertFalse(VoiceRules.keepsScreenAwake(takeInProgress: false, screen: .b1, dockBlocked: false, appActive: false))
        XCTAssertFalse(VoiceRules.keepsScreenAwake(takeInProgress: false, screen: .b3, dockBlocked: false, appActive: true),
                       "leaving B1 restores the idle timer")
    }

    // MARK: Recognition language

    func testRecognitionUsesThePreferredLanguage() {
        let supported = ["en-US", "en_GB", "fr-FR", "fr-CA", "de-DE", "de-CH", "pt-BR", "pt-PT", "zh-Hans-CN"]
        XCTAssertEqual(VoiceRules.recognitionLocale(preferred: ["fr-FR", "en-US"], supported: supported), "fr-FR")
        XCTAssertEqual(VoiceRules.recognitionLocale(preferred: ["en_GB"], supported: supported), "en-GB")
        XCTAssertEqual(VoiceRules.recognitionLocale(preferred: ["de-AT"], supported: supported), "de-DE", "the language's own region first")
        XCTAssertEqual(VoiceRules.recognitionLocale(preferred: ["fr-BE"], supported: supported), "fr-FR")
        XCTAssertEqual(VoiceRules.recognitionLocale(preferred: ["pt"], supported: supported), "pt-PT")
        XCTAssertEqual(VoiceRules.recognitionLocale(preferred: ["zh-Hans-CN"], supported: supported), "zh-Hans-CN")
    }

    func testNoRecogniserForTheLanguageIsNotEnglish() {
        let supported = ["en-US", "fr-FR"]
        XCTAssertNil(VoiceRules.recognitionLocale(preferred: ["is-IS", "en-US"], supported: supported),
                     "the user's first language has no recogniser: no guessing in English")
        XCTAssertNil(VoiceRules.recognitionLocale(preferred: [], supported: supported))
    }

    // MARK: Length cap

    func testTheLengthCapSaysWhy() {
        var d = SilenceDetector(maxDuration: 300)
        d.feed(level: 0.6, at: 0)
        d.heardWords(at: 1)
        XCTAssertNil(d.stopReason(at: 2, hasWords: true))
        XCTAssertEqual(d.stopReason(at: 4, hasWords: true), .silence)
        var long = SilenceDetector(maxDuration: 300)
        long.feed(level: 0.6, at: 0)
        for t in stride(from: 1.0, through: 300, by: 1) { long.feed(level: 0.6, at: t); long.heardWords(at: t) }
        XCTAssertEqual(long.stopReason(at: 300, hasWords: true), .timeLimit)
        XCTAssertEqual(long.shouldStop(at: 300, hasWords: true), true, "same decision as before")
        XCTAssertEqual(TakeEnd.timeLimit.noticeText, "Recordings stop at 5 minutes. What you said is kept.")
    }

    // MARK: Fakes simulate each failure

    func testFakeRecorderSimulatesEachFailure() async throws {
        let inUse = FakeAudioRecorder(microphoneInUse: true)
        do { try await inUse.start(); XCTFail("should throw") } catch {
            XCTAssertEqual(VoiceRules.problem(forStartError: error), .unavailable)
        }

        let recorder = FakeAudioRecorder()
        try await recorder.start()
        let levels = recorder.levels()
        recorder.endTakeBySystem()
        var count = 0
        for await _ in levels { count += 1 }
        XCTAssertEqual(count, FakeAudioRecorder.designLevels.count, "the stream finishes when the system ends the take")
        let kept = try await recorder.stop()
        XCTAssertEqual(kept.fileName, "fake.m4a", "what was said is handed to the next stop")
        do { _ = try await recorder.stop(); XCTFail("only once") } catch {
            XCTAssertEqual(error as? RecorderError, .notRecording)
        }
    }

    func testFakeTranscriberWithoutAModel() async {
        let t = FakeSpeechTranscriber(hasOnDeviceModel: false)
        XCTAssertFalse(t.canTranscribeOnDevice)
        do { _ = try await t.transcribe(Recording(duration: 1, fileName: "x.m4a", createdAt: Date())); XCTFail("should throw") } catch {
            XCTAssertEqual(error as? TranscriberError, .failed)
        }
        var failed = false
        do { for try await _ in t.live() {} } catch { failed = true }
        XCTAssertTrue(failed)
    }
}
