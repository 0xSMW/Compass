import SwiftUI
import UIKit
import CompassCore

// Pieces shared by the Morning (B) and Evening (D) rituals, built only from design-system components.

/// The question greys and the words land under it (B2, D3, D3L, D4). Place with `.region(.focal)`:
/// the transcript fills to 592, then older lines scroll up under a 72pt fade.
struct ListeningFocal: View {
    let question: String
    let settled: String
    var pending: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            CompassText(question, style: .title, color: .ink2)
            TranscriptScroll(settled: settled, pending: pending)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

struct TranscriptScroll: View {
    let settled: String
    var pending: String = ""

    @State private var overflowing = false

    var body: some View {
        ScrollView {
            LiveTranscript(settled: settled, pending: pending)
                .fixedSize(horizontal: false, vertical: true)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.top, for: .alignment)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .onScrollGeometryChange(for: Bool.self) { geo in
            geo.contentSize.height > geo.containerSize.height + 1
        } action: { _, isOverflowing in
            overflowing = isOverflowing
        }
        .mask {
            if overflowing {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 72)
                    Color.black
                }
            } else {
                Color.black
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// I1 / I4: recording can't start, so the notice sits just above the dock (grows up from 660), "Type
/// instead" takes the 712 line and the fix is a link under it. The one implementation for the live
/// rituals (B1, B4, B7, D3) and the I1/I4 screens, which are those rituals with the microphone off or
/// storage full. Speech recognition off and no on-device model use the same pattern (typing is the way
/// in; only a denied permission gets the Settings link). A microphone that wasn't available (a call holds
/// it) isn't a setting: the microphone stays on 712 as "Try again" and typing is the link.
struct TypeInsteadDock: View {
    let reason: VoiceCapture.StartError
    var onRetry: (() -> Void)?
    let onType: () -> Void

    init(reason: VoiceCapture.StartError, onRetry: (() -> Void)? = nil, onType: @escaping () -> Void) {
        self.reason = reason
        self.onRetry = onRetry
        self.onType = onType
    }

    var body: some View {
        Group {
            Notice(icon: reason == .storageFull ? .disk : .micoff, text: reason.noticeText,
                   centred: reason == .microphoneOff || reason == .unavailable)
                .region(.growsUp(bottom: 660))
            if reason == .unavailable, let onRetry {
                PrimaryButton("Try again", icon: .mic, action: onRetry)
                    .region(.buttonDock)
                LinkButton("Type instead", action: onType)
                    .frame(maxWidth: .infinity)
                    .region(.linkDock)
            } else {
                PrimaryButton("Type instead", icon: .kb, action: onType)
                    .region(.buttonDock)
                if reason.opensSettings, let fix = reason.fixTitle {
                    LinkButton(fix) { Self.openSettings() }
                        .frame(maxWidth: .infinity)
                        .region(.linkDock)
                }
            }
        }
    }

    @MainActor static func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}
/// Typing in a ritual: the action rides above the keyboard at 436–492. With `drawsKeyboard` (fixture
/// screenshots) the keyboard is drawn; in the app the real keyboard rises underneath. `leading` shares
/// the action's row (B5's part chip on small phones, where it can't fit under the field).
struct AboveKeyboardAction<Leading: View>: View {
    let title: String
    var enabled: Bool = true
    var drawsKeyboard: Bool = false
    let action: () -> Void
    @ViewBuilder var leading: Leading

    var body: some View {
        Group {
            HStack(spacing: Space.s) {
                // The leading view takes what it needs first; the action keeps room for its label.
                leading.layoutPriority(1)
                PrimaryButton(title, action: action)
                    .frame(minWidth: Leading.self == EmptyView.self ? nil : 128)
                    .disabled(!enabled)
            }
            .region(.aboveKeyboard)
            if drawsKeyboard {
                KeyboardPlaceholder().region(.keyboard)
            }
        }
    }
}

extension AboveKeyboardAction where Leading == EmptyView {
    init(title: String, enabled: Bool = true, drawsKeyboard: Bool = false, action: @escaping () -> Void) {
        self.init(title: title, enabled: enabled, drawsKeyboard: drawsKeyboard, action: action, leading: { EmptyView() })
    }
}

/// The current recording situation for a ritual dock: nil when recording can start. The live
/// conditions (microphone, speech recognition, on-device model, storage) first, then the last failed
/// start; a permission turned back on in Settings clears it (`VoiceRules.dockProblem`).
@MainActor
func ritualMicProblem(_ model: AppModel, _ last: VoiceCapture.StartError?) -> VoiceCapture.StartError? {
    VoiceRules.dockProblem(lastFailure: last, microphone: model.voiceMicrophone, speech: model.voiceSpeechStatus,
                           storageFull: model.conditions.storageFull)
}
