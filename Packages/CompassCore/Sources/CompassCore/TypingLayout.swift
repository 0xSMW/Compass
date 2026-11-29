import Foundation

/// Layout arithmetic for typing states (keyboard up), in points on the current screen. The design
/// system's fields and sheets wire it; it lives here so the budgets are tested on Linux.
///
/// The spec ("4 · Sheets and keyboard"): the field stays at its normal anchor, the keyboard lifts the
/// action to 16 above the keys (436–492 on 844; 335–391 on iPhone SE), and typed text that would land
/// under the keyboard rides on it instead (Today's notes, sheets).
public enum TypingLayout {
    /// Least gap between a growing field (and whatever sits under it) and the lifted action. B5 on
    /// iPhone SE (two title lines, underline 13.5 above "Add step") is the tightest board-derived case.
    public static let leastGap: Double = 8

    /// The visible lines a growing field may use so that its bottom, plus `below` (the underline and its
    /// gap, and anything stacked under the field such as B5's part chip), stays `gap` above `actionTop`.
    /// Never fewer than one line; never more than the field's own upper bound. Beyond the result the field
    /// scrolls inside, caret in view.
    public static func visibleLines(_ lines: ClosedRange<Int>, fieldTop: Double, lineHeight: Double, below: Double,
                                    actionTop: Double, gap: Double = leastGap) -> ClosedRange<Int> {
        guard lineHeight > 0 else { return lines }
        let room = actionTop - gap - below - fieldTop
        // Half a point of slack: layout reports fractional positions.
        let fit = Int(((room + 0.5) / lineHeight).rounded(.down))
        let upper = max(1, min(lines.upperBound, fit))
        return min(lines.lowerBound, upper)...upper
    }

    /// How far a bottom-anchored sheet rises while the keyboard is up. The sheet's bottom margin (under its
    /// Cancel link: 52 on the design frame) tucks behind the keys, so Cancel sits right on the keyboard
    /// and Save stays above it. Zero when the keyboard is down or doesn't reach the sheet.
    public static func sheetLift(containerBottom: Double, keyboardTop: Double?, margin: Double) -> Double {
        guard let keyboardTop, keyboardTop < containerBottom else { return 0 }
        return max(0, containerBottom - keyboardTop - margin)
    }

    /// The tallest a sheet may be: from `safeTop` to the container's bottom, less the lift.
    public static func sheetMaxHeight(containerHeight: Double, safeTop: Double, lift: Double) -> Double {
        max(0, containerHeight - safeTop - lift)
    }

    /// Today's note and "Change step" field (C10): one line as drawn, growing up to this many lines as the
    /// words wrap, then scrolling inside. Four body lines take a 100-character step title whole.
    public static let todayFieldLines: ClosedRange<Int> = 1...4
}

/// What typing into a Compass field means. Fields never hold line breaks: Return submits.
public enum TextEntryRules {
    /// Only a lone newline is the Return key. Pasted or dictated text that contains a newline is text.
    public static func isReturn(_ replacement: String) -> Bool {
        replacement == "\n" || replacement == "\r"
    }

    /// Inserted text as the field keeps it: every line break becomes a space.
    public static func flattened(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for character in text {
            out.append(character.isNewline ? " " : character)
        }
        return out
    }
}
