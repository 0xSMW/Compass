import Foundation

/// Today's frame on short phones (iPhone SE, 375×667). The boards are drawn on 844, where the header
/// (goal + intention, from 128), the notes row, the card (bottom 656) and the dock (680–744) fit with the
/// goal never clipped at rest. On 667 the same lines leave the header about 70pt, so a three-line goal
/// was cut to one line under the fade. The spec doesn't draw short screens; the smallest change that
/// keeps its rule ("at rest the goal starts at 128 and is never clipped"):
///
/// 1. The bottom of the frame moves down into the home-indicator margin the design keeps on 844 (100pt
///    under the dock there; a Home-button phone has no indicator): the dock sits 16 above the bottom edge,
///    the card 24 above the dock, as on 844.
/// 2. The notes row joins the header's scroll region (still bottom-anchored above the card when there is
///    room), so a long notice scrolls with the header instead of pushing the goal out of sight.
///
/// 390×844 and taller phones keep the boards' layout exactly.
public enum TodayLayout {
    /// Screens shorter than this use the compact frame. 844 and 812 (mini) keep the boards'.
    public static let compactBelowHeight: Double = 740

    public static func isCompact(screenHeight: Double) -> Bool {
        screenHeight < compactBelowHeight
    }

    /// Margin under the dock on a compact screen.
    public static let compactBottomMargin: Double = 16

    /// How far the card and dock move down (in design points: the bottom half of the frame is measured
    /// from the bottom edge). The design keeps 100 under the dock (744 → 844), counting a 34pt home
    /// indicator; a compact screen keeps `compactBottomMargin` plus whatever its own safe area needs.
    public static func bottomShift(screenHeight: Double, safeBottom: Double) -> Double {
        guard isCompact(screenHeight: screenHeight) else { return 0 }
        return max(0, (844 - 744) - compactBottomMargin - safeBottom)
    }
}
