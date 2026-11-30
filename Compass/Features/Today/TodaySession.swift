import Foundation
import Observation

/// What Today is typing, held by the model so it outlives the view: Today is rebuilt whenever another
/// screen is pushed over it and popped (History, Settings), and a half-typed note used to vanish with it.
/// The note and "Change step" have separate drafts, so cancelling a step change never leaves the step's
/// title in the note field.
@MainActor
@Observable
final class TodaySession {
    /// The typed note (C10), kept across Cancel, a dismissed keyboard and a rebuilt Today until saved.
    var noteDraft = ""
    /// "Change step": seeded with the step's title each time it opens; cleared on save.
    var stepDraft = ""
}
