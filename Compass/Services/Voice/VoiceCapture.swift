import Foundation
import Observation
import UIKit
import CompassCore

/// One spoken answer at a time (intention, step, why, reflection), across the screens that draw it.
///
/// Turn-taking replaces the screen (B1 → B2, D1 → D3), so the take lives here rather than in a view:
/// the view that starts it and the view that shows the live words read the same object.
/// Works with any `AudioRecorder` + `SpeechTranscriber` (live services in the app, fakes in tests).
///
/// - Words land as said (`settled` ink, `pending` dim).
/// - Levels feed the waveform (`levels`, newest last) or the level bar (Reduce Motion).
/// - Stops on silence once words have landed (`onSilence`), or when the view taps stop.
/// - Checks before recording: no take starts when its words can't come out (speech recognition off, no
///   on-device model) unless the answer keeps its audio alone (a Today note); see `VoiceRules`.
/// - When the system ends a take (a call, a lost headset, Compass leaving the screen) or it reaches the
///   5-minute cap, what was said is saved through `onSilence` and `endNotice` says why.
/// - A light haptic marks the start, played before the microphone opens. No VoiceOver "Listening": spoken
///   while the microphone is live it lands in the transcript. The caller announces "Saved" once saved.
@MainActor
@Observable
final class VoiceCapture {
    enum State: Equatable { case idle, starting, listening, stopping }

    /// Why a recording couldn't start (`VoiceProblem`, CompassCore). A blocking problem turns the dock into
    /// "Type instead" (I1 / I4 pattern); `.unavailable` keeps the microphone with "Try again".
    typealias StartError = VoiceProblem

    /// What was said: the saved audio (always kept) and the words, if speech-to-text worked.
    struct Take {
        var recording: Recording?
        var transcript: String
        /// No words came out (on-device recognition failed, unavailable, or heard nothing).
        var transcriptionFailed: Bool
    }

    static let barCount = 38

    private(set) var state: State = .idle
    private(set) var settled = ""
    private(set) var pending = ""
    private(set) var levels: [Float] = []
    /// The last take was ended by the system or the length cap, not the user. Shown as a notice where
    /// the user lands (Today's notes row, or above the dock) until dismissed or the next take starts.
    var endNotice: TakeEnd?

    /// Called once when the speaker goes quiet after talking. The view saves, as if stop was tapped.
    @ObservationIgnored var onSilence: (() -> Void)?

    @ObservationIgnored private var recorder: AudioRecorder?
    @ObservationIgnored private var transcriptTask: Task<Void, Never>?
    @ObservationIgnored private var levelTask: Task<Void, Never>?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    /// The length cap for one take (5 minutes; tests shorten it). Hitting it sets `endNotice = .timeLimit`.
    private let maxDuration: TimeInterval
    @ObservationIgnored private var silence = SilenceDetector()
    @ObservationIgnored private var startedAt = Date()
    /// Bumped by every start and by a stop during `.starting`. A start that finds the generation
    /// changed after one of its awaits was cancelled: it stops its own recorder and returns false,
    /// so no take keeps listening without an owner.
    @ObservationIgnored private var generation = 0

    init(maxDuration: TimeInterval = SilenceDetector().maxDuration) {
        self.maxDuration = maxDuration
    }

    var text: String { TranscriptUpdate(settled: settled, pending: pending).text }
    var isListening: Bool { state == .listening }
    var isBusy: Bool { state != .idle }

    private var elapsed: TimeInterval { Date().timeIntervalSince(startedAt) }

    /// Ask for the microphone (and speech) if needed, then record and transcribe.
    /// Speech is checked before recording: when words can't come out (permission denied, no on-device
    /// model) the take doesn't start (`.speechOff`, `.noSpeechModel`) and the dock offers typing, unless
    /// `keepsAudioWithoutWords` (a Today note), which records and is saved as audio without words.
    /// Returns false (and does nothing) when a take is already starting or running.
    @discardableResult
    /// - pause: the quiet that ends the take once words have landed (`SilenceDetector.reflectionPause` for
    ///   the evening, the short-answer pause otherwise).
    func start(recorder: AudioRecorder, transcriber: SpeechTranscriber,
               pause: TimeInterval = SilenceDetector.answerPause,
               keepsAudioWithoutWords: Bool = false) async throws -> Bool {
        guard state == .idle else { return false }
        state = .starting
        endNotice = nil
        generation += 1
        let mine = generation
        /// Still this start's turn (no stop or newer start came in during an await).
        var current: Bool { self.generation == mine && self.state == .starting }
        VoicePlayback.shared.stop()

        var mic = recorder.permission
        if mic == .notDetermined { mic = await recorder.requestPermission() }
        guard current else { return false }
        guard mic == .granted else {
            state = .idle
            throw StartError.microphoneOff
        }
        var speech = transcriber.permission
        if speech == .notDetermined { speech = await transcriber.requestPermission() }
        guard current else { return false }
        let words = VoiceRules.speechStatus(permission: speech, hasOnDeviceModel: transcriber.canTranscribeOnDevice)
        if let problem = VoiceRules.startProblem(microphone: mic, speech: words, storageFull: false,
                                                 keepsAudioWithoutWords: keepsAudioWithoutWords) {
            state = .idle
            throw problem
        }

        settled = ""
        pending = ""
        levels = []
        silence = SilenceDetector(silence: pause, maxDuration: maxDuration)
        startedAt = Date()
        self.recorder = recorder

        // Subscribe to words before the first buffer arrives.
        if words == .available {
            let stream = transcriber.live()
            transcriptTask = Task { [weak self] in
                do {
                    for try await update in stream {
                        self?.apply(update)
                    }
                } catch {
                    // Failure shows up as an empty transcript at stop (D6b / typing).
                }
            }
        }

        // The start cue: before the microphone opens (iOS mutes haptics while recording, and a spoken
        // "Listening" would be picked up by the live microphone).
        if Feedback.enabled { UIImpactFeedbackGenerator(style: .light).impactOccurred() }

        do {
            try await recorder.start()
        } catch {
            guard current else { return false }
            transcriptTask?.cancel()
            transcriptTask = nil
            self.recorder = nil
            state = .idle
            // Denied → I1, full → I4, anything else (a call holds the microphone) → "Try again".
            throw VoiceRules.problem(forStartError: error)
        }

        guard current else {
            // Stopped (Close, Back) while the recorder was starting: nothing to keep. `stop()` already
            // reset the state; end this recorder's take and remove its file, unless a newer start
            // has the recorder by now.
            if self.generation == mine + 1, self.state == .idle {
                let orphan = try? await recorder.stop()
                VoiceStorage.shared.delete(orphan?.fileName)
            }
            return false
        }
        state = .listening

        let levelStream = recorder.levels()
        levelTask = Task { [weak self] in
            for await level in levelStream {
                self?.feed(level)
            }
            // The level stream only ends on its own when the recorder ended the take (a phone call, the
            // headset unplugged). Save what was said, exactly as after a pause, and say why it stopped.
            guard !Task.isCancelled, let self, self.state == .listening else { return }
            self.endNotice = .interrupted
            self.onSilence?()
        }
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, self.state == .listening else { return }
                if let reason = self.silence.stopReason(at: self.elapsed, hasWords: !self.text.isEmpty) {
                    // The 5-minute cap is the only stop the user didn't cause: say so.
                    if reason == .timeLimit { self.endNotice = .timeLimit }
                    self.onSilence?()
                    return
                }
            }
        }
        return true
    }

    /// Stop recording, wait briefly for the last words, and hand back the take.
    func stop() async -> Take {
        if state == .starting {
            // The recorder isn't running yet. Cancel the start (it cleans up after its await) and
            // hand back an empty take; nothing was recorded.
            generation += 1
            transcriptTask?.cancel()
            transcriptTask = nil
            recorder = nil
            state = .idle
            return Take(recording: nil, transcript: "", transcriptionFailed: true)
        }
        guard state == .listening else {
            return Take(recording: nil, transcript: text, transcriptionFailed: text.isEmpty)
        }
        state = .stopping
        watchTask?.cancel()
        watchTask = nil
        let recording = try? await recorder?.stop()
        levelTask?.cancel()
        levelTask = nil
        if let words = transcriptTask {
            // The recogniser finalises after endAudio(); don't wait forever for it.
            let timeout = Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                words.cancel()
            }
            await words.value
            timeout.cancel()
        }
        transcriptTask = nil
        recorder = nil
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        state = .idle
        return Take(recording: recording, transcript: words, transcriptionFailed: words.isEmpty)
    }

    /// The system ended the take from outside the recorder (Compass left the screen): save what was said
    /// through `onSilence`, as after a pause, and say why. A take still starting is cancelled (nothing
    /// was recorded yet).
    func systemEnded(_ reason: TakeEnd) {
        switch state {
        case .listening:
            endNotice = reason
            if let onSilence {
                onSilence()
            } else {
                // No screen is waiting to save (every listening screen sets `onSilence`): at least close the
                // microphone, so it never stays open in the background.
                Task { _ = await stop() }
            }
        case .starting:
            Task { _ = await stop() }
        case .idle, .stopping:
            break
        }
    }

    /// Stop and throw the audio away (leaving a flow without keeping anything).
    func discard() async {
        let take = await stop()
        VoiceStorage.shared.delete(take.recording?.fileName)
        settled = ""
        pending = ""
        levels = []
    }

    private func apply(_ update: TranscriptUpdate) {
        let changed = update.text != text
        settled = update.settled
        pending = update.pending
        if changed, !update.text.isEmpty { silence.heardWords(at: elapsed) }
    }

    private func feed(_ level: Float) {
        levels.append(level)
        if levels.count > Self.barCount { levels.removeFirst(levels.count - Self.barCount) }
        silence.feed(level: level, at: elapsed)
    }
}
