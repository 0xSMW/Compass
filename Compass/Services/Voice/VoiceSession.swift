import SwiftUI
import UIKit
import CompassCore

// What every voice screen shares around a take: the conditions the docks read, the phone kept awake,
// the take ended when Compass leaves the screen, and the notice that says a take was ended for the user.

extension AppModel {
    /// Microphone permission for the docks: denied if iOS or the last check says so.
    var voiceMicrophone: PermissionState {
        recorder.permission == .denied || conditions.microphone == .denied ? .denied : conditions.microphone
    }

    /// Whether speech can become text, for the docks. Reads the conditions (refreshed on each foreground and
    /// after a failed start, so a screen redraws after Settings) and the transcriber's permission. The
    /// on-device model comes from `conditions.speechOnDevice` only: looking up a recogniser is too costly for
    /// a view body, and `VoiceCapture.start` checks it again before every take.
    var voiceSpeechStatus: SpeechStatus {
        let permission: PermissionState = transcriber.permission == .denied || conditions.speech == .denied
            ? .denied : transcriber.permission
        return VoiceRules.speechStatus(permission: permission, hasOnDeviceModel: conditions.speechOnDevice)
    }

    /// A take failed to start: remember what the take found in the conditions, so every dock shows it
    /// (and drops it once a foreground refresh finds it fixed).
    func noteVoiceProblem(_ problem: VoiceProblem) {
        switch problem {
        case .microphoneOff: if conditions.microphone != .denied { conditions.microphone = .denied }
        case .storageFull: if !conditions.storageFull { conditions.storageFull = true }
        case .speechOff: if conditions.speech != .denied { conditions.speech = .denied }
        case .noSpeechModel: if conditions.speechOnDevice { conditions.speechOnDevice = false }
        case .unavailable: break
        }
    }

    /// Keep the phone from auto-locking now (`VoiceRules.keepsScreenAwake`).
    func keepsScreenAwake(appActive: Bool) -> Bool {
        let blocked = ritualMicProblem(self, morningSession.micProblem)?.blocksRecording ?? false
        return VoiceRules.keepsScreenAwake(takeInProgress: voice.isBusy, screen: current, dockBlocked: blocked,
                                           appActive: appActive)
    }
}

/// Installed once at the root (`RootView`):
/// - the idle timer is off while a take runs and on B1's breathing screen, and back on whenever that
///   ends: saved, failed, interrupted, the screen left, Compass in the background, or this view gone;
/// - Compass leaving the screen ends a take and saves what was said (the app has no background audio, so
///   iOS would otherwise suspend the microphone mid-sentence), with a short background task for the save;
/// - a take the system ended gets its notice (`TakeEndNotice`) on the screen the user lands on. Today
///   draws it in its notes row; every other screen gets it here, above the dock.
struct VoiceSessionModifier: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        let awake = model.keepsScreenAwake(appActive: scenePhase == .active)
        content
            .overlay {
                if let end = model.voice.endNotice, model.current.flow != .today {
                    TakeEndOverlay(end: end) { model.voice.endNotice = nil }
                }
            }
            .onChange(of: awake, initial: true) { _, on in IdleTimer.set(on) }
            .onDisappear { IdleTimer.set(false) }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background, model.voice.isBusy { endTakeInBackground() }
            }
    }

    private func endTakeInBackground() {
        let voice = model.voice
        // One background task while the take stops and its screen saves (the store's own save guard then
        // holds the write). Ended exactly once, here or when iOS's time runs out (`BackgroundTaskHolder`).
        let holder = BackgroundTaskHolder(
            begin: { expired in
                let id = UIApplication.shared.beginBackgroundTask(withName: "Compass take") { expired() }
                return id == .invalid ? nil : id.rawValue
            },
            end: { id in UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: id)) }
        )
        holder.hold()
        voice.systemEnded(.backgrounded)
        Task { @MainActor in
            // The screen's save runs from `onSilence`; wait for the take to finish stopping (a few seconds
            // at most: the recogniser's last words are capped at 3 s), then let iOS suspend.
            for _ in 0..<50 where voice.isBusy { try? await Task.sleep(for: .milliseconds(100)) }
            holder.release()
        }
    }

}

extension View {
    /// Idle timer, background end and the take-ended notice for every voice screen (`VoiceSessionModifier`).
    func voiceSession() -> some View { modifier(VoiceSessionModifier()) }
}

/// `UIApplication.isIdleTimerDisabled`, written only when it changes.
@MainActor
enum IdleTimer {
    static func set(_ disabled: Bool) {
        if UIApplication.shared.isIdleTimerDisabled != disabled { UIApplication.shared.isIdleTimerDisabled = disabled }
    }
}

/// "Recording stopped …. What you said up to then is kept." The design system's `Notice`, inline with ×
/// (the I2 shape), in the notes row on Today and above the dock elsewhere.
struct TakeEndNotice: View {
    let end: TakeEnd
    let onDismiss: () -> Void

    var body: some View {
        Notice(icon: .mic, text: end.noticeText, layout: .inline, onDismiss: onDismiss)
            .accessibilityIdentifier("take-ended")
    }
}

/// The notice on the screen a take ended on or moved to: the slot above the dock (grows up from 660),
/// or above the lifted action while the keyboard is up (typing after a take that had no words).
private struct TakeEndOverlay: View {
    let end: TakeEnd
    let onDismiss: () -> Void

    var body: some View {
        FlowScreen(background: .clear) {
            ScreenMetricsReader { metrics in
                TakeEndNotice(end: end, onDismiss: onDismiss)
                    .region(.growsUp(bottom: metrics.keyboardTop == nil ? 660 : 428))
            }
        }
        .onAppear { Feedback.announce(end.noticeText) }
    }
}

/// A voice problem in Today's notes row: the I1 notice shape with its fix as the action.
/// - `.unavailable`: "The microphone isn’t available right now." · Try again (a call holds it).
/// - `wordlessNote` (speech off, no model, while a note records): the note is kept as audio; the Settings
///   link only when speech recognition was turned off.
struct VoiceProblemNotice: View {
    let problem: VoiceProblem
    var wordlessNote = false
    let onAction: () -> Void

    var body: some View {
        let text = wordlessNote ? (problem.wordlessNoteText ?? problem.noticeText) : problem.noticeText
        let action = problem == .unavailable || problem.opensSettings ? problem.fixTitle : nil
        Notice(icon: .micoff, text: text, actionTitle: action, action: onAction)
            .accessibilityIdentifier("voice-problem")
    }
}
