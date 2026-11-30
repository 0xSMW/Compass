import SwiftUI
import CompassCore

// Notices about the day take the notes row above the Today card, so the card never moves (system.html).
// All of them are the design system's `Notice`.

/// I2 · "07:00 and 21:00 can’t reach you." · Turn on · ×. One notice until dismissed.
struct SystemNotificationsNotice: View {
    var rhythm: Rhythm
    var onTurnOn: () -> Void
    var onDismiss: () -> Void
    @Environment(\.timeLocale) private var timeLocale

    var body: some View {
        Notice(icon: .bell, text: "\(rhythm.morning.text(locale: timeLocale)) and \(rhythm.evening.text(locale: timeLocale)) can’t reach you.",
               actions: [NoticeAction(title: "Turn on", label: "Turn on notifications", action: onTurnOn)],
               layout: .inline, onDismiss: onDismiss)
    }
}

/// I3 · "Your phone is on Japan Standard Time. Today and your 07:00 and 21:00 now follow it." · OK ·
/// Keep Indochina Time. The board names cities ("You’re in Tokyo"), but a zone identifier's city is rarely
/// where the user is (Boston is America/New_York), so the notice names the zone (`TimeZoneNoticeCopy`,
/// docs/DESIGN_DEVIATIONS.md).
struct SystemTimeZoneNotice: View {
    var change: TimeZoneChange
    var rhythm: Rhythm
    var onOK: () -> Void
    var onKeep: () -> Void
    @Environment(\.timeLocale) private var timeLocale

    var body: some View {
        let copy = TimeZoneNoticeCopy(change: change, morning: rhythm.morning.text(locale: timeLocale),
                                      evening: rhythm.evening.text(locale: timeLocale), locale: timeLocale)
        Notice(icon: .globe, text: copy.text,
               actions: [NoticeAction(title: "OK", label: copy.okLabel, action: onOK),
                         NoticeAction(title: copy.keepTitle, action: onKeep)])
    }
}

/// Recording can't start (microphone off, storage full), in Today's notes row after tapping Note, with
/// the fix as a link inside the notice. The rituals put the fix under "Type instead" (`TypeInsteadDock`).
struct SystemRecordingNotice: View {
    var block: RecordingBlock
    var showsAction: Bool = false
    var onAction: () -> Void = {}

    var body: some View {
        switch block {
        case .microphoneOff:
            Notice(icon: .micoff, text: "The microphone is off for Compass.",
                   actionTitle: showsAction ? "Turn on the microphone" : nil, action: onAction)
        case .storageFull:
            Notice(icon: .disk, text: "Your iPhone is full, so audio can’t be saved. Typing still works, and nothing you saved before is affected.",
                   actionTitle: showsAction ? "Manage storage" : nil, action: onAction)
        }
    }
}

/// Saving failed (the disk is full): what was added is still on screen, and saving is retried. I4's
/// language and icon, in Today's notes row.
struct SystemSaveNotice: View {
    var onAction: () -> Void

    var body: some View {
        Notice(icon: .disk, text: "Your iPhone is full, so Compass can’t save. What you add stays here and saves when there’s room.",
               actionTitle: "Manage storage", action: onAction)
    }
}
