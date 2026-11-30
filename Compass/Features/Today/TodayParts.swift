import SwiftUI
import CompassCore

/// C10 · the note field that rides on the keyboard: 56 tall pill, 1.5pt ink border, surface fill,
/// with the save circle (ink, check) beside it. One line as drawn; longer words wrap and the field grows
/// upward, away from the keys, to `TypingLayout.todayFieldLines` (4) and then scrolls inside, so a typed
/// note is never cut off with "…" and "Change step" opens a long title whole. The save circle stays on
/// the bottom line, beside the caret's usual place.
struct TodayNoteField: View {
    @Binding var text: String
    var prompt: String = "Note"
    var label: String = "Note"
    var saveLabel: String = "Save note"
    var focus: Binding<Bool>
    let onSave: () -> Void

    /// Wrapped past one line: the board's capsule becomes a box with the same 28 corners.
    @State private var grown = false

    var body: some View {
        // A 56-tall row in layout (the board's slot above the keys); taller text grows up out of it.
        HStack(alignment: .bottom, spacing: Space.s) {
            CompassTextEditor(text: $text, prompt: prompt, style: .body, lines: TypingLayout.todayFieldLines,
                              focused: focus, label: label, onSubmit: onSave)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, minHeight: 56)
                .onGeometryChange(for: Bool.self) { $0.size.height > 57 } action: { grown = $0 }
                .background {
                    if grown {
                        RoundedRectangle(cornerRadius: 28, style: .circular).fill(Color.surface)
                            .overlay(RoundedRectangle(cornerRadius: 28, style: .circular).strokeBorder(Color.ink, lineWidth: 1.5))
                    } else {
                        Capsule().fill(Color.surface)
                            .overlay(Capsule().strokeBorder(Color.ink, lineWidth: 1.5))
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 28, style: .circular))
            CircleButton(.ok, label: saveLabel, style: .fill, action: onSave)
        }
        // The goal can run behind a grown field on a short phone: back the row with the ground, 16 above and below it (down to the keys).
        .background(Color.ground.padding(.horizontal, -Space.inset).padding(.vertical, -Space.s))
        // Its own height (one to four lines), drawn up out of the 56pt slot.
        .fixedSize(horizontal: false, vertical: true)
        .frame(height: 56, alignment: .bottom)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// C6 · Step options sheet content: Change step · Counts toward: <part> › · Delete step. The sheet adds
/// Cancel on 744–792.
struct TodayStepOptions: View {
    let part: GoalPart?
    let onChange: () -> Void
    let onMove: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ListRow(icon: .mic, title: "Change step", showsTopLine: false, action: { onChange() })
            ListRow(icon: part.map { CompassIcon($0.symbol) } ?? .flag,
                    title: part.map { "Counts toward: \($0.title)" } ?? "Counts toward: the whole goal",
                    action: { onMove() }) {
                RowChevron()
            }
            .accessibilityHint("Choose the part of your goal this step counts toward")
            ListRow(icon: .trash, title: "Delete step", action: { onDelete() })
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    /// 24 above the rows, 56 per row, 16 to the actions, then Cancel at 744–792 and 52 to the bottom edge.
    static func sheetHeight(rows: Int) -> CGFloat { 24 + 56 * CGFloat(rows) + 16 + 4 + 48 + 52 }
}

/// All of today's notes (tap the notes row when there's more than one), newest first.
struct TodayNotesList: View {
    let notes: [Note]
    /// A row opens that note.
    var onSelect: (Note) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(notes.reversed().enumerated()), id: \.element.id) { i, note in
                NoteRow(note: note) { onSelect(note) }
                    .frame(minHeight: 56)
                    .overlay(alignment: .top) {
                        if i > 0 { Rectangle().fill(Color.line).frame(height: 1) }
                    }
            }
        }
    }
}
