import Foundation

// Rules for one past day in History (E2, E4, E6).

public enum HistoryDayRules {
    /// The goal whose parts a past day is edited against (E4 "Counts toward"): the goal that holds the
    /// day's part, looking first at the goal History is showing, then the current goal, then past goals.
    /// A day with no part uses the goal History is showing.
    public static func partsGoal(for day: Day?, showing: Goal?, current: Goal?, past: [Goal]) -> Goal? {
        let partID = day?.reflection?.partID ?? day?.step?.partID
        if let partID {
            for goal in [showing, current].compactMap({ $0 }) + past where goal.part(partID) != nil {
                return goal
            }
        }
        return showing ?? current
    }
}
