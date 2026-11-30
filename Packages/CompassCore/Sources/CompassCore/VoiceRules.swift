import Foundation

// MARK: - Speech to text availability

/// Whether spoken words can become text on this phone right now.
public enum SpeechStatus: Hashable, Sendable {
    case available
    /// iOS hasn't asked yet; the first take asks.
    case notDetermined
    /// Speech Recognition is off for Compass (denied or restricted).
    case denied
    /// No on-device model for the user's language (Dictation off, or a language without one).
    case noOnDeviceModel

    /// Words can't come out of a take.
    public var isUnavailable: Bool { self == .denied || self == .noOnDeviceModel }
}

// MARK: - Problems (why a take can't start, or can't become words)

/// Why a take can't start. The rituals show it in the I1 pattern (notice above the dock, "Type instead" on
/// 712, the fix as a link under it); Today shows it in the notes row.
public enum VoiceProblem: Error, Hashable, Sendable {
    /// I1: microphone permission denied.
    case microphoneOff
    /// I4: not enough room to save audio.
    case storageFull
    /// Speech Recognition is off for Compass: words can't come out, so typing takes the dock.
    case speechOff
    /// No on-device speech model for the user's language: typing takes the dock.
    case noSpeechModel
    /// The microphone is busy (a phone or FaceTime call holds it) or failed to start. Transient: the mic
    /// stays and "Try again" is offered; never a Settings link.
    case unavailable

    /// The dock becomes "Type instead". `.unavailable` keeps the microphone ("Try again").
    public var blocksRecording: Bool { self != .unavailable }

    /// The fix is in Compass's page in the Settings app (a permission the user turned off).
    public var opensSettings: Bool { self == .microphoneOff || self == .speechOff || self == .storageFull }

    /// The notice's words (I1 / I4 copy where the boards have it).
    public var noticeText: String {
        switch self {
        case .microphoneOff: "The microphone is off for Compass."
        case .storageFull: "Your iPhone is full, so audio can’t be saved. Typing still works, and nothing you saved before is affected."
        case .speechOff: "Speech recognition is off for Compass, so your words can’t become text."
        case .noSpeechModel: "This iPhone can’t turn speech into text in your language yet, so Compass uses typing."
        case .unavailable: "The microphone isn’t available right now."
        }
    }

    /// The link under "Type instead" (or the notice's action on Today). nil: nothing to fix in Settings.
    public var fixTitle: String? {
        switch self {
        case .microphoneOff: "Turn on the microphone"
        case .storageFull: "Manage storage"
        case .speechOff: "Turn on speech recognition"
        case .noSpeechModel: nil
        case .unavailable: "Try again"
        }
    }

    /// Today, while a note records without words (speech off or no model): what is kept instead.
    public var wordlessNoteText: String? {
        switch self {
        case .speechOff: "Speech recognition is off for Compass, so this note is saved as audio."
        case .noSpeechModel: "This iPhone can’t turn speech into text in your language, so this note is saved as audio."
        default: nil
        }
    }
}

// MARK: - How a take ended without the user

/// The system (or the length cap) ended a take. What was said is kept and the screen says so.
public enum TakeEnd: Hashable, Sendable {
    /// A call, Siri, an alarm or a headset change took the microphone.
    case interrupted
    /// Compass left the screen (the phone locked, another app opened).
    case backgrounded
    /// The take reached `SilenceDetector.maxDuration` (5 minutes).
    case timeLimit

    public var noticeText: String {
        switch self {
        case .interrupted: "Recording stopped for a call or a change of microphone. What you said up to then is kept."
        case .backgrounded: "Recording stopped when Compass left the screen. What you said up to then is kept."
        case .timeLimit: "Recordings stop at 5 minutes. What you said is kept."
        }
    }
}

// MARK: - Rules

/// Pure voice decisions: what blocks a take, what a failure maps to, when the screen stays awake and
/// which language recognition listens in. The app (`VoiceCapture`, the ritual docks, Today) wires them.
public enum VoiceRules {
    /// Speech-to-text state from the permission and whether an on-device recogniser exists.
    public static func speechStatus(permission: PermissionState, hasOnDeviceModel: Bool) -> SpeechStatus {
        switch permission {
        case .denied: return .denied
        case .notDetermined: return hasOnDeviceModel ? .notDetermined : .noOnDeviceModel
        case .granted: return hasOnDeviceModel ? .available : .noOnDeviceModel
        }
    }

    /// The problem that stops a take from starting, nil to go ahead.
    /// - `keepsAudioWithoutWords`: the answer is worth keeping as audio alone (a Today note), so speech
    ///   being unavailable doesn't stop it; the note is saved without words (`NoteRules.needsWords`).
    ///   Everywhere else the words are the answer (goal, intention, step, why, reflection): typing.
    public static func startProblem(microphone: PermissionState, speech: SpeechStatus, storageFull: Bool,
                                    keepsAudioWithoutWords: Bool) -> VoiceProblem? {
        if microphone == .denied { return .microphoneOff }
        if storageFull { return .storageFull }
        if !keepsAudioWithoutWords {
            if speech == .denied { return .speechOff }
            if speech == .noOnDeviceModel { return .noSpeechModel }
        }
        return nil
    }

    /// What a ritual dock shows: the live conditions first, then the last failed start.
    /// A failure the conditions no longer confirm (the permission was turned back on in Settings) is
    /// dropped, so one failure never locks the dock for the session; storage and `.unavailable` stay
    /// until the next start (the conditions can't see them).
    public static func dockProblem(lastFailure: VoiceProblem?, microphone: PermissionState, speech: SpeechStatus,
                                   storageFull: Bool) -> VoiceProblem? {
        if let current = startProblem(microphone: microphone, speech: speech, storageFull: storageFull,
                                      keepsAudioWithoutWords: false) {
            return current
        }
        switch lastFailure {
        case .microphoneOff?:
            return microphone == .granted ? nil : .microphoneOff
        case .speechOff?:
            return speech == .available ? nil : .speechOff
        case .noSpeechModel?:
            return speech == .available || speech == .notDetermined ? nil : .noSpeechModel
        default:
            return lastFailure
        }
    }

    /// A recorder that failed to start: denied and full map to their notices; anything else (the
    /// microphone held by a call, no input route) is `.unavailable`.
    public static func problem(forStartError error: Error) -> VoiceProblem {
        if let problem = error as? VoiceProblem { return problem }
        switch error as? RecorderError {
        case .permissionDenied?: return .microphoneOff
        case .storageFull?: return .storageFull
        default: return .unavailable
        }
    }

    // MARK: Screen awake

    /// Screens that breathe while waiting for the user to speak (B1, and B8 its largest-text board).
    public static let breathingScreens: Set<ScreenID> = [.b1, .b8]

    /// Keep the phone from auto-locking: while a take is starting, listening or saving, and on the
    /// breathing screen while its voice dock is up (not "Type instead"). Never while Compass isn't the
    /// active app; the app restores the idle timer whenever this turns false.
    public static func keepsScreenAwake(takeInProgress: Bool, screen: ScreenID, dockBlocked: Bool, appActive: Bool) -> Bool {
        guard appActive else { return false }
        if takeInProgress { return true }
        return breathingScreens.contains(screen) && !dockBlocked
    }

    // MARK: Recognition language

    /// The recogniser locale for the user's preferred language (first entry of
    /// `Locale.preferredLanguages`), from the identifiers that have a recogniser. An exact match wins,
    /// then the same language in another region (preferring the language's own region, "de-DE" for
    /// "de-AT"), then the first of that language. nil: no recogniser for the user's language; recognition
    /// is then unavailable (`.noOnDeviceModel`) rather than guessing English.
    public static func recognitionLocale(preferred: [String], supported: [String]) -> String? {
        guard let first = preferred.first else { return nil }
        let want = normalize(first)
        let options = supported.map(normalize).sorted()
        if options.contains(want) { return want }
        let language = languageCode(want)
        let sameLanguage = options.filter { languageCode($0) == language }
        if let own = sameLanguage.first(where: { $0 == "\(language)-\(language.uppercased())" }) { return own }
        return sameLanguage.first
    }

    /// "en_US" → "en-US"; script subtags are kept ("zh-Hans-CN").
    static func normalize(_ identifier: String) -> String {
        identifier.replacingOccurrences(of: "_", with: "-")
    }

    static func languageCode(_ identifier: String) -> String {
        String(identifier.split(separator: "-").first ?? Substring(identifier)).lowercased()
    }
}

// MARK: - Why a take stopped on its own

/// What ended a take that the user didn't stop (`SilenceDetector.stopReason`).
public enum AutoStop: Hashable, Sendable {
    /// A pause after words: save as if stop was tapped.
    case silence
    /// The length cap: save and say why (`TakeEnd.timeLimit`).
    case timeLimit
}

extension SilenceDetector {
    /// Why the take should stop now, or nil to keep listening. Same decision as `shouldStop`, with
    /// the reason, so the length cap can be explained.
    public func stopReason(at t: TimeInterval, hasWords: Bool) -> AutoStop? {
        guard shouldStop(at: t, hasWords: hasWords) else { return nil }
        if let startedAt, t - startedAt >= maxDuration { return .timeLimit }
        return .silence
    }
}
