import SwiftUI
import UIKit
import CompassCore

/// What an `AppModel` runs on when the launch harness (`-screen`, `-tapthrough`) replaces the live
/// store and services. Built by `LaunchHarness.setup(for:)`, which is Debug only; Release never has one.
struct HarnessSetup {
    var fixture: ScreenFixture?
    var snapshot: CompassSnapshot
    var conditions: SystemConditions
    var calendar: Calendar
    var clock: () -> Date
    /// The tap-through clock's setter (`-tapthrough` only).
    var moveClock: ((Date) -> Void)?
    var store: Store
    var recorder: AudioRecorder
    var transcriber: SpeechTranscriber
    var cloud: CloudAssist
    var path: [ScreenID]
}

#if DEBUG
/// The fixture and fake wiring behind `-screen` and `-tapthrough`. Debug only: a Release build has no
/// `LaunchHarness`, so a shipped app always opens on the live store (CI checks the Release binary).
@MainActor
enum LaunchHarness {
    static func setup(for launch: LaunchOptions) -> HarnessSetup? {
        if launch.tapThrough {
            // UI tap-through (`-tapthrough`): the live flow from A1 on an empty in-memory store, with the
            // fakes, the fixtures' calendar and a clock the test moves (`advanceTapThroughClock`). No
            // fixture, so every screen behaves as on a phone; nothing touches iCloud, the store file,
            // permissions or notifications.
            let movable = MovableClock(Fixtures.date(Fixtures.todayKey, 8))
            return HarnessSetup(
                fixture: nil, snapshot: .empty, conditions: .normal, calendar: Fixtures.calendar,
                clock: { movable.now }, moveClock: { movable.now = $0 },
                store: InMemoryStore(.empty), recorder: FakeAudioRecorder(), transcriber: FakeSpeechTranscriber(),
                cloud: FakeCloudAssist(isEnabled: true), path: [.a1])
        }
        guard let id = launch.screen else { return nil }
        var f = Fixtures.fixture(for: id)
        if launch.variant == .remindersOff {
            f.conditions.notifications = .denied
            f.snapshot.settings.notificationsEnabled = false
        }
        switch launch.variant {
        case .longReflection?:
            f.snapshot = Fixtures.withLongReflection(f.snapshot, on: f.selectedDay ?? f.todayKey)
            // G2: the last step is a day with no step, moved by its reflection ("What did you do?").
            if id == .g2 { f.snapshot.updateDay(f.todayKey) { $0.step = nil } }
        case .nothingSaid?: f.transcript = nil
        case .lookBack?: f.now = Fixtures.date(Fixtures.todayKey, 21, 10)
        case .speechOff?: f.conditions.speech = .denied
        case .speechUnsupported?: f.conditions.speechOnDevice = false
        default: break
        }
        applyText(launch.variant, to: &f)
        let fixedNow = f.now
        return HarnessSetup(
            fixture: f, snapshot: f.snapshot, conditions: f.conditions, calendar: f.calendar,
            clock: { fixedNow }, moveClock: nil,
            store: InMemoryStore(f.snapshot),
            recorder: FakeAudioRecorder(permission: f.conditions.microphone, storageFull: f.conditions.storageFull),
            transcriber: FakeSpeechTranscriber(permission: f.conditions.speech, fails: f.conditions.transcriptionFails,
                                               hasOnDeviceModel: f.conditions.speechOnDevice),
            cloud: FakeCloudAssist(isEnabled: f.snapshot.settings.cloudAssist, isOnline: f.conditions.online),
            path: [id])
    }

    /// The data side of the typing and long-text variants (`ScreenVariant`).
    private static func applyText(_ variant: ScreenVariant?, to f: inout ScreenFixture) {
        let key = Fixtures.todayKey
        switch variant {
        case .longText:
            f.snapshot.goal?.text = "Build a calm, profitable studio that pays everyone fairly, stay strong enough to run with my kids every weekend, and keep close friends close even in the busy months."
            if f.snapshot.day(key)?.intention != nil {
                f.snapshot.updateDay(key) {
                    $0.intention?.text = "Patient with the team, calm when the numbers come in, honest with Lena about the pilot, and home by seven so the kids get a proper evening with me."
                }
            }
        case .addWords:
            // A voice note whose words didn't come through (speech off): it opens on "Add words".
            let note = Fixtures.note
            f.snapshot.updateDay(key) { $0.notes = [Note(id: note.id, text: "", duration: note.duration, createdAt: note.createdAt)] }
        case .noteUnderNotice:
            f.snapshot.updateDay(key) { $0.notes = [Fixtures.note] }
        default:
            break
        }
    }

    /// After the model is built: the parts of a `-variant` that live in session state.
    static func prepare(_ model: AppModel) {
        switch model.launch.variant {
        case .micUnavailable?:
            model.morningSession.micProblem = .unavailable
        case .takeEnded?:
            model.voice.endNotice = .interrupted
        case .timeLimit?:
            model.voice.endNotice = .timeLimit
        case .restoreChoice?:
            model.restoreRouting.foundSummary = BackupSummary(snapshot: Fixtures.restorableSnapshot)
            model.restoreRouting.choosing = true
        case .updateRequired?:
            model.storeProblem = StoreProblem(kind: .newerSchema(CompassSnapshot.currentSchema + 1), quarantinedCopy: nil)
        case .exporting?:
            ExportSession.shared.state = .preparing
        case .exportFailed?:
            ExportSession.shared.state = .failed
        case .typing?:
            // D3 typed: a reflection being typed under the question, keyboard up (drawn by the screen).
            model.eveningSession.typing = true
            model.eveningSession.draft = "Sam called back, so we moved dinner to Friday and I booked the table"
        // Data-only variants (`setup`), or ones the screens read themselves.
        default:
            break
        }
        if model.launch.variant == .lookBack { model.eveningClosedOn = model.todayKey }
    }
}

/// `-variant` keyboard states: CI's simulator shows no software keyboard, so the harness draws one where
/// the system's would be (`ScreenMetrics.estimatedKeyboardHeight`) and tells `KeyboardFrame` it is up, so
/// sheets ride on it and lifted actions sit above it exactly as with the real keys.
struct SimulatedKeyboard: View {
    var body: some View {
        GeometryReader { outer in
            // The window's own safe area: the outer reader's shrinks while a real keyboard is up (a focused
            // field brings it up on simulators without a hardware keyboard), which made an SE look like a
            // Face ID phone.
            let metrics = ScreenMetrics(size: outer.size, safeArea: EdgeInsets(top: 0, leading: 0, bottom: Self.windowBottomInset, trailing: 0))
            GeometryReader { inner in
                let height = metrics.estimatedKeyboardHeight
                KeyboardPlaceholder()
                    .frame(height: height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .onAppear {
                        let frame = inner.frame(in: .global)
                        KeyboardFrame.shared.simulate(top: frame.maxY - height)
                    }
            }
            .ignoresSafeArea()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @MainActor private static var windowBottomInset: CGFloat {
        UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }
            .compactMap { $0.windows.first?.safeAreaInsets.bottom }.first ?? 0
    }
}

/// A clock the tap-through UI test moves (`AppModel.advanceTapThroughClock`).
final class MovableClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

extension AppModel {
    /// `-tapthrough` only: move the clock to `hour:minute` today and judge the screen, as the boundary
    /// timer would on a phone.
    func advanceTapThroughClock(hour: Int, minute: Int) {
        guard let moveHarnessClock else { return }
        if entryCheckedAt == nil { entryCheckedAt = now }
        moveHarnessClock(todayKey.date(in: calendar, hour: hour, minute: minute))
        refreshEntryForClock()
    }
}

/// `-tapthrough` only: a small control on the left edge (clear of the status bar and the nav row) the UI
/// test taps to move the clock to 21:05, so the evening comes in the way the boundary timer brings it on
/// a phone. Its value counts the taps, so a failing test can tell a missed tap from a screen that stayed.
struct TapThroughClockControl: View {
    @Environment(AppModel.self) private var model
    @State private var taps = 0

    var body: some View {
        Button {
            taps += 1
            model.advanceTapThroughClock(hour: 21, minute: 5)
        } label: {
            Color.white.opacity(0.05).frame(width: 24, height: 24)
        }
        .accessibilityLabel("Move the clock to the evening")
        .accessibilityValue("\(taps)")
        .accessibilityIdentifier("tapthrough-evening")
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
#endif
