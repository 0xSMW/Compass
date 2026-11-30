import Foundation
import CompassCore

/// Launch-argument harness (Debug builds only; a Release build ignores every argument and runs live).
///
/// - `-screen <ID>`: open straight into that screen's fixture state (`Fixtures.fixture(for:)`), with an
///   in-memory store and fake services. IDs are the board IDs: `A4k`, `C11b`, `D1L` (case-insensitive).
/// - `-variant <name>`: with `-screen`, a state the boards don't draw (`ScreenVariant`): the A1 restore
///   question, the H1 "Reminders" row, "Update Compass", A7 without iCloud, H1 exporting / export failed.
///   Screenshot extras only.
/// - `-ax5`: force the largest accessibility text size. Implied for the "largest" states
///   (A8, B8, C11, C11b, D7, D8, E6).
/// - `-uitest`: deterministic rendering for screenshots (motion reduced, no persistence).
/// - `-tapthrough`: the live flow from A1 on fakes, an in-memory store and a movable clock, for the
///   tap-through UI test (`TapThroughTests`). Implies `-uitest`.
///
/// As the host of the `CompassTests` unit tests (no `-screen`), the app opens on a fixture so it never
/// touches the real store, iCloud or notifications; the tests build their own `AppModel`s.
///
/// The fields exist in every configuration (views read them), but only Debug can set them: in Release
/// `parse()` returns the defaults, and `LaunchHarness` (the fixture and fake wiring), the tap-through
/// clock and its control are compiled out. CI builds Release and checks the binary for them.
struct LaunchOptions: Equatable {
    var screen: ScreenID?
    var forceAX5: Bool = false
    var uiTest: Bool = false
    var tapThrough: Bool = false
    var variant: ScreenVariant?

    static func parse(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> LaunchOptions {
        #if DEBUG
        var options = LaunchOptions()
        var i = 0
        while i < arguments.count {
            switch arguments[i] {
            case "-screen":
                if i + 1 < arguments.count {
                    options.screen = ScreenID(argument: arguments[i + 1])
                    if options.screen == nil { print("Compass launch harness: unknown -screen ID \(arguments[i + 1])") }
                    i += 1
                }
            case "-variant":
                if i + 1 < arguments.count { options.variant = ScreenVariant(rawValue: arguments[i + 1]); i += 1 }
            case "-ax5":
                options.forceAX5 = true
            case "-uitest":
                options.uiTest = true
            case "-tapthrough":
                options.tapThrough = true
                options.uiTest = true
            default:
                break
            }
            i += 1
        }
        if options.tapThrough { options.screen = nil }
        if options.screen == nil, !options.tapThrough, isUnitTestHost {
            options.screen = .c1
            options.uiTest = true
        }
        if options.screen == nil { options.variant = nil }
        if options.screen?.isLargestText == true { options.forceAX5 = true }
        return options
        #else
        return LaunchOptions()
        #endif
    }

    #if DEBUG
    /// True when XCTest injected a unit-test bundle into this process (hosted `CompassTests`).
    static var isUnitTestHost: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }
    #endif
}

/// `-variant`: a fixture screen in a state no board draws, for the screenshot extras
/// (`renders/ios/extra/`). Applied by `LaunchHarness` (Debug only).
enum ScreenVariant: String, Equatable {
    /// A1 with "Restore from iCloud?" up (a backup was found and Begin was tapped).
    case restoreChoice = "restore-choice"
    /// H1 with the "Reminders · Off" row (reminders off after "Not now", or not allowed by iOS).
    case remindersOff = "reminders-off"
    /// The store came from a newer Compass: "Update Compass" instead of any screen (with `-screen A1`).
    case updateRequired = "update-required"
    /// A7 when iCloud isn't in use on this device ("History stays on this iPhone…").
    case iCloudOff = "icloud-off"
    /// H1 while the export is being prepared ("Export everything · Preparing…", row disabled).
    case exporting = "exporting"
    /// H1 after an export failed (the line under the list).
    case exportFailed = "export-failed"
    /// D5 / E2 / G2 with a 120-word reflection and no summary (no cloud help): a short title, the rest scrolls
    /// (G2: on the last step, a day with no step).
    case longReflection = "long-reflection"
    /// D3 listening before anything is said: "Back" to the question beside Close.
    case nothingSaid = "nothing-said"
    /// C3 at 21:10 after the evening question was closed: Today's "Look back" notice.
    case lookBack = "look-back"
    /// D3 typing a reflection with the keyboard up (with `-ax5` the question takes two lines on any phone).
    case typing = "typing"

    // Keyboard and long-text states (DesignSystem typing layout; renders/ios/extra and renders/ios-se).
    /// C3 with today's note open in "Edit note", keyboard up.
    case editNote = "edit-note"
    /// C3 with a voice note saved without words, opened on "Add words", keyboard up.
    case addWords = "add-words"
    /// C3 with today's note asking "Delete this note?".
    case deleteNote = "delete-note"
    /// G1 with "Add a part" open, keyboard up.
    case addPart = "add-part"
    /// G1 with "Edit part" open on the first part, keyboard up.
    case editPart = "edit-part"
    /// G1 with "Remove this part?" up.
    case removePart = "remove-part"
    /// Long words where the boards have short ones: the goal and intention (subject lines, B1), the typed
    /// step (B5) and the typed note (C10).
    case longText = "long-text"
    /// C10 typing "Change step" on a long step title.
    case changeStep = "change-step"
    /// I2 with a note saved today: the notice, then the note row under it.
    case noteUnderNotice = "note-under-notice"

    /// The harness draws a keyboard and lays the screen out as if it were up (sheets ride on it).
    var simulatesKeyboard: Bool {
        switch self {
        case .editNote, .addWords, .addPart, .editPart: true
        default: false
        }
    }
    /// Speech Recognition off for Compass: B1 "Type instead" with the Settings link; C5 a note kept as audio.
    case speechOff = "speech-off"
    /// No on-device speech model for the user's language: B1 "Type instead", no link.
    case speechUnsupported = "speech-unsupported"
    /// The microphone was busy (a call): B1 "Try again"; C1 the notes-row notice.
    case micUnavailable = "mic-unavailable"
    /// The system ended the last take (a call): the notice above the dock (D5).
    case takeEnded = "take-ended"
    /// The last take hit the 5-minute cap: the notice in Today's notes row (C1).
    case timeLimit = "time-limit"

}
