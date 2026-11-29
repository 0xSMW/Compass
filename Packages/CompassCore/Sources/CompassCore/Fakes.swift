import Foundation

/// Deterministic recorder. Emits a fixed level pattern (the design's waveform heights / 40) and can simulate
/// each failure: permission, storage, the microphone held by a call, and the system ending a take.
// @unchecked Sendable: `isRecording`, the level streams and an ended take are guarded by `lock`; the other
// vars are configured before use (tests, fixtures).
public final class FakeAudioRecorder: AudioRecorder, @unchecked Sendable {
    private let lock = NSLock()
    public var permission: PermissionState
    public var storageFull: Bool
    /// The microphone is held elsewhere (a phone or FaceTime call): `start()` throws
    /// `FakeRecorderFailure.microphoneInUse`, which `VoiceCapture` reports as `.unavailable`.
    public var microphoneInUse: Bool
    public var duration: TimeInterval
    public private(set) var isRecording = false
    public var startedAt: Date
    private var levelContinuations: [AsyncStream<Float>.Continuation] = []
    /// A take the system ended (`endTakeBySystem`), handed out by the next `stop()` like the live recorder.
    private var endedTake: Recording?

    /// Bar heights from the design (kit PRELUDE `H`), normalised to 0...1.
    public static let designLevels: [Float] = [10,18,30,22,40,40,34,26,40,40,36,20,14,28,40,40,30,24,38,40,32,18,12,28,40,36,22,10,8,6,12,20,30,24,16,10,8,6,6,6].map { Float($0) / 40 }

    public init(permission: PermissionState = .granted, storageFull: Bool = false, microphoneInUse: Bool = false,
                duration: TimeInterval = 14, startedAt: Date = Fixtures.referenceDate) {
        self.permission = permission
        self.storageFull = storageFull
        self.microphoneInUse = microphoneInUse
        self.duration = duration
        self.startedAt = startedAt
    }

    public func requestPermission() async -> PermissionState { permission }

    public func start() async throws {
        if permission != .granted { throw RecorderError.permissionDenied }
        if storageFull { throw RecorderError.storageFull }
        if microphoneInUse { throw FakeRecorderFailure.microphoneInUse }
        lock.withLock {
            isRecording = true
            endedTake = nil
        }
    }

    /// The design's bars, then open until the take ends (`stop()` or `endTakeBySystem()`), as the live
    /// recorder's stream: a stream that finishes on its own means the system ended the take.
    public func levels() -> AsyncStream<Float> {
        AsyncStream { continuation in
            for level in Self.designLevels { continuation.yield(level) }
            let open = lock.withLock { () -> Bool in
                guard isRecording else { return false }
                levelContinuations.append(continuation)
                return true
            }
            if !open { continuation.finish() }
        }
    }

    /// Simulate a phone call or a lost headset: the take ends with what was said, the level stream
    /// finishes, and the next `stop()` hands back the recording.
    public func endTakeBySystem() {
        let continuations = lock.withLock { () -> [AsyncStream<Float>.Continuation] in
            guard isRecording else { return [] }
            isRecording = false
            endedTake = Recording(duration: duration, fileName: "fake.m4a", createdAt: startedAt)
            defer { levelContinuations = [] }
            return levelContinuations
        }
        continuations.forEach { $0.finish() }
    }

    public func stop() async throws -> Recording {
        let (wasRecording, ended, continuations) = lock.withLock { () -> (Bool, Recording?, [AsyncStream<Float>.Continuation]) in
            let was = isRecording
            isRecording = false
            defer {
                endedTake = nil
                levelContinuations = []
            }
            return (was, endedTake, levelContinuations)
        }
        continuations.forEach { $0.finish() }
        if let ended { return ended }
        guard wasRecording else { throw RecorderError.notRecording }
        return Recording(duration: duration, fileName: "fake.m4a", createdAt: startedAt)
    }
}

/// Failures only the fake raises (the live recorder throws AVFoundation's errors for these).
public enum FakeRecorderFailure: Error, Equatable, Sendable {
    case microphoneInUse
}

/// Deterministic transcriber: emits `script` word by word, last word pending until final.
// @unchecked Sendable: test double; its vars are set on the main actor before a take starts and only read after.
public final class FakeSpeechTranscriber: SpeechTranscriber, @unchecked Sendable {
    public var permission: PermissionState
    public var script: String
    public var fails: Bool
    /// False simulates a phone with no on-device model for the user's language.
    public var hasOnDeviceModel: Bool

    public init(script: String = Fixtures.reflectionTranscript, permission: PermissionState = .granted, fails: Bool = false,
                hasOnDeviceModel: Bool = true) {
        self.script = script
        self.permission = permission
        self.fails = fails
        self.hasOnDeviceModel = hasOnDeviceModel
    }

    public var canTranscribeOnDevice: Bool { hasOnDeviceModel }

    public func requestPermission() async -> PermissionState { permission }

    /// All updates for `script`, in order (useful for previews and tests).
    public static func updates(for script: String) -> [TranscriptUpdate] {
        let words = script.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [TranscriptUpdate(settled: "", isFinal: true)] }
        var result: [TranscriptUpdate] = []
        for i in 0..<words.count {
            result.append(TranscriptUpdate(settled: words[..<i].joined(separator: " "), pending: words[i]))
        }
        result.append(TranscriptUpdate(settled: words.joined(separator: " "), isFinal: true))
        return result
    }

    public func live() -> AsyncThrowingStream<TranscriptUpdate, Error> {
        let script = self.script, fails = self.fails, permission = self.permission, hasOnDeviceModel = self.hasOnDeviceModel
        return AsyncThrowingStream { continuation in
            if permission != .granted { continuation.finish(throwing: TranscriberError.permissionDenied); return }
            if fails || !hasOnDeviceModel { continuation.finish(throwing: TranscriberError.failed); return }
            for u in Self.updates(for: script) { continuation.yield(u) }
            continuation.finish()
        }
    }

    public func transcribe(_ recording: Recording) async throws -> String {
        if permission != .granted { throw TranscriberError.permissionDenied }
        if fails || !hasOnDeviceModel { throw TranscriberError.failed }
        return script
    }
}

/// Deterministic cloud assist. Summaries and ideas come from `Fixtures`.
// @unchecked Sendable: test double; its switches are flipped on the main actor between calls, never during one.
public final class FakeCloudAssist: CloudAssist, @unchecked Sendable {
    public var isEnabled: Bool
    public var isOnline: Bool
    public var summaries: [String: String]
    /// How long a step idea takes (a slow network, tests of late replies). Cancelling the waiting task
    /// ends it early with `CancellationError`, like a cancelled URL request.
    public var suggestionDelay: TimeInterval
    /// Step ideas asked for so far.
    public private(set) var suggestionRequests = 0

    public init(isEnabled: Bool = true, isOnline: Bool = true, summaries: [String: String] = Fixtures.summaries,
                suggestionDelay: TimeInterval = 0) {
        self.isEnabled = isEnabled
        self.isOnline = isOnline
        self.summaries = summaries
        self.suggestionDelay = suggestionDelay
    }

    private func check() throws {
        if !isEnabled { throw CloudAssistError.disabled }
        if !isOnline { throw CloudAssistError.offline }
    }

    public func summarize(transcript: String, goal: Goal?) async throws -> String {
        try check()
        if let s = summaries[transcript] { return s }
        // First sentence, trimmed: deterministic and short.
        let first = transcript.split(whereSeparator: { ".!?".contains($0) }).first.map(String.init) ?? transcript
        return first.trimmingCharacters(in: .whitespaces) + "."
    }

    public func suggestStep(goal: Goal, part: GoalPart?, size: StepSize, recent: [Day]) async throws -> StepIdea {
        suggestionRequests += 1
        if suggestionDelay > 0 { try await Task.sleep(nanoseconds: UInt64(suggestionDelay * 1_000_000_000)) }
        try check()
        switch (part?.symbol, size) {
        case (_, .smaller): return StepIdea(title: Fixtures.smallerStepTitle, partID: part?.id, size: .smaller)
        case (.friends?, _): return StepIdea(title: Fixtures.stepTitle, partID: part?.id)
        case (.strength?, _): return StepIdea(title: "Run 5 km", partID: part?.id)
        default: return StepIdea(title: Fixtures.workStepTitle, partID: part?.id)
        }
    }

    public func clarifyingQuestion(for goalText: String) async throws -> String? {
        try check()
        let words = goalText.split(separator: " ")
        return words.count <= 3 ? "What would happier look like a year from now?" : nil
    }

    public func proposeParts(for goalText: String) async throws -> [GoalPart] {
        try check()
        return Fixtures.parts
    }
}
