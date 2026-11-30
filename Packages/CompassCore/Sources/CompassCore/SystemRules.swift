import Foundation

// MARK: - Time zone (I3: the day follows you)

/// The device moved to a new time zone while the rhythm was following the device.
public struct TimeZoneChange: Hashable, Sendable {
    /// Zone the rhythm followed before ("Asia/Bangkok").
    public var previousID: String
    /// Zone the device is in now ("Asia/Tokyo").
    public var currentID: String

    public init(previousID: String, currentID: String) {
        self.previousID = previousID
        self.currentID = currentID
    }

    public var previousCity: String { TimeZoneRules.city(for: previousID) }
    public var currentCity: String { TimeZoneRules.city(for: currentID) }

    /// What the I3 notice calls the zones: the zone's own name ("Eastern Time"), never the city in its
    /// identifier, which is rarely where the user is (Boston is "America/New_York").
    public func previousName(locale: Locale) -> String { TimeZoneRules.zoneName(for: previousID, locale: locale) }
    public func currentName(locale: Locale) -> String { TimeZoneRules.zoneName(for: currentID, locale: locale) }
}

/// The I3 notice's words. The board names cities ("You’re in Tokyo … Keep Bangkok time"), but a zone
/// identifier names one city for a whole region, so Compass names the zone instead
/// (docs/DESIGN_DEVIATIONS.md, I3).
public struct TimeZoneNoticeCopy: Hashable, Sendable {
    /// "Your phone is on Japan Standard Time. Today and your 07:00 and 21:00 now follow it."
    public var text: String
    /// "OK"'s spoken label: "OK, follow Japan Standard Time".
    public var okLabel: String
    /// "Keep Indochina Time"
    public var keepTitle: String

    public init(change: TimeZoneChange, morning: String, evening: String, locale: Locale) {
        let current = change.currentName(locale: locale)
        let previous = change.previousName(locale: locale)
        text = "Your phone is on \(current). Today and your \(morning) and \(evening) now follow it."
        okLabel = "OK, follow \(current)"
        keepTitle = "Keep \(previous)"
    }
}

/// What to do after looking at the device's time zone.
public struct TimeZoneObservation: Hashable, Sendable {
    /// Show the I3 notice for this change (nil = nothing to say).
    public var change: TimeZoneChange?
    /// The zone to remember as "last seen on this device".
    public var lastSeenID: String
    /// The zone the rhythm should be pinned to (`Settings.timeZoneID`); nil follows the device.
    public var pinnedID: String?

    public init(change: TimeZoneChange?, lastSeenID: String, pinnedID: String?) {
        self.change = change
        self.lastSeenID = lastSeenID
        self.pinnedID = pinnedID
    }
}

/// Pure rules for following the device's time zone.
///
/// - By default (`Settings.timeZoneID == nil`) today and the 07:00 / 21:00 rhythm follow the device.
/// - When the device zone differs from the last one seen, the I3 notice appears in the notes row until
///   the user answers it: **OK** (`acknowledge`) keeps following the device; **Keep Bangkok time**
///   (`keepPrevious`) pins the rhythm to the old zone.
/// - A pinned zone is released automatically once the device is back in that zone.
public enum TimeZoneRules {
    /// "Asia/Tokyo" → "Tokyo", "America/New_York" → "New York".
    public static func city(for identifier: String) -> String {
        let last = identifier.split(separator: "/").last.map(String.init) ?? identifier
        return last.replacingOccurrences(of: "_", with: " ")
    }

    /// The zone's generic name in `locale`: "America/New_York" → "Eastern Time", "Asia/Kolkata" →
    /// "India Standard Time". Falls back to the identifier's city when the system has no name for it.
    public static func zoneName(for identifier: String, locale: Locale) -> String {
        guard let zone = TimeZone(identifier: identifier),
              let name = zone.localizedName(for: .generic, locale: locale) ?? zone.localizedName(for: .standard, locale: locale),
              !name.isEmpty
        else { return city(for: identifier) }
        return name
    }

    public static func observe(deviceZoneID: String, lastSeenID: String?, pinnedID: String?) -> TimeZoneObservation {
        if let pinnedID {
            // Back in the pinned zone: follow the device again, nothing to say.
            if pinnedID == deviceZoneID { return TimeZoneObservation(change: nil, lastSeenID: deviceZoneID, pinnedID: nil) }
            // The user chose to keep another zone's times; don't nag on every move.
            return TimeZoneObservation(change: nil, lastSeenID: deviceZoneID, pinnedID: pinnedID)
        }
        guard let lastSeenID, lastSeenID != deviceZoneID else {
            return TimeZoneObservation(change: nil, lastSeenID: deviceZoneID, pinnedID: nil)
        }
        // Keep `lastSeenID` until the user answers, so the notice survives relaunches.
        return TimeZoneObservation(change: TimeZoneChange(previousID: lastSeenID, currentID: deviceZoneID),
                                   lastSeenID: lastSeenID, pinnedID: nil)
    }

    /// OK: follow the new zone.
    public static func acknowledge(_ change: TimeZoneChange) -> TimeZoneObservation {
        TimeZoneObservation(change: nil, lastSeenID: change.currentID, pinnedID: nil)
    }

    /// Keep <previous> time: pin the rhythm to the old zone.
    public static func keepPrevious(_ change: TimeZoneChange) -> TimeZoneObservation {
        TimeZoneObservation(change: nil, lastSeenID: change.currentID, pinnedID: change.previousID)
    }
}

// MARK: - Notifications (I5: morning shows the goal, evening shows the step)

public enum ReminderKind: String, Hashable, Sendable, Codable {
    case morning
    case evening
}

public struct PlannedReminder: Hashable, Sendable {
    public var kind: ReminderKind
    public var day: DayKey
    public var time: TimeOfDay
    /// Fire date in the rhythm's calendar.
    public var date: Date
    /// Notification body. The title is the app name ("Compass"), added by the system.
    public var body: String
    /// Repeats every week on `weekday` at `time` (a repeating calendar trigger), so reminders keep
    /// coming while the app isn't opened. `date` is then the first fire date.
    public var repeatsWeekly: Bool
    /// Gregorian weekday (1 = Sunday … 7 = Saturday) of `day`.
    public var weekday: Int

    /// Stable identifier: "compass.morning.2026-11-10" for a one-off, "compass.morning.weekly.3" for a
    /// weekly repeat (one per weekday, so re-planning replaces it in place).
    public var identifier: String {
        repeatsWeekly
            ? "\(NotificationPlanner.identifierPrefix)\(kind.rawValue).weekly.\(weekday)"
            : "\(NotificationPlanner.identifierPrefix)\(kind.rawValue).\(day)"
    }

    public init(kind: ReminderKind, day: DayKey, time: TimeOfDay, date: Date, body: String,
                repeatsWeekly: Bool = false, weekday: Int = 0) {
        self.kind = kind
        self.day = day
        self.time = time
        self.date = date
        self.body = body
        self.repeatsWeekly = repeatsWeekly
        self.weekday = weekday
    }
}

/// Plans the 07:00 and 21:00 reminders for the next few days. Pure; the app hands the result to
/// UNUserNotificationCenter and re-plans whenever the data, the rhythm or the time zone changes.
public struct NotificationPlanner: Sendable {
    public static let identifierPrefix = "compass."
    /// Evening fallback when the day has no step (same question as D2).
    public static let noStepEveningBody = "Did you move toward it today?"

    public var calendar: Calendar
    public var daysAhead: Int

    public init(calendar: Calendar, daysAhead: Int = 7) {
        self.calendar = calendar
        self.daysAhead = daysAhead
    }

    /// Morning: the goal. Evening: the day's step (or the D2 question when there is none).
    public static func body(for kind: ReminderKind, goal: Goal?, day: Day?) -> String? {
        guard let goal else { return nil }
        switch kind {
        case .morning: return goal.text
        case .evening: return day?.step?.title ?? noStepEveningBody
        }
    }

    public func plan(snapshot: CompassSnapshot, now: Date) -> [PlannedReminder] {
        guard snapshot.settings.notificationsEnabled, let goal = snapshot.goal, goal.status == .active else { return [] }
        let rhythm = snapshot.settings.rhythm.clamped
        let today = DayKey(now, calendar: calendar)
        var result: [PlannedReminder] = []
        for offset in 0..<max(0, daysAhead) {
            let key = today.adding(days: offset, calendar: calendar)
            let day = snapshot.day(key)
            let morning = key.date(in: calendar, hour: rhythm.morning.hour, minute: rhythm.morning.minute)
            if morning > now, !(day?.morningHandled ?? false), let body = Self.body(for: .morning, goal: goal, day: day) {
                result.append(PlannedReminder(kind: .morning, day: key, time: rhythm.morning, date: morning, body: body))
            }
            let evening = key.date(in: calendar, hour: rhythm.evening.hour, minute: rhythm.evening.minute)
            if evening > now, day?.reflection == nil, let body = Self.body(for: .evening, goal: goal, day: day) {
                result.append(PlannedReminder(kind: .evening, day: key, time: rhythm.evening, date: evening, body: body))
            }
        }
        return result
    }

    /// What the app hands to UNUserNotificationCenter: reminders that keep firing while the app is
    /// closed. One weekly repeating reminder per weekday and kind (at most 16 requests, well under 64):
    /// - Morning: the goal, every day.
    /// - Evening: the D2 question, every day; tonight, a one-off with today's step instead (the text
    ///   changes daily, so it can't repeat), and nothing once reflected.
    /// A repeating calendar trigger always fires at its next match, so today's weekday can't repeat
    /// while tonight is special (handled morning, step, reflection): that weekday gets a one-off a week
    /// from today instead, which the next re-plan turns back into the weekly repeat. The app re-plans on
    /// every change, on each foreground and from a background refresh, so the step text and handled
    /// days stay current; when it can't, every weekday still gets its reminders for the next week.
    /// Times use the clamped rhythm, like `plan` and `DayEngine`.
    public func schedule(snapshot: CompassSnapshot, now: Date) -> [PlannedReminder] {
        guard snapshot.settings.notificationsEnabled, let goal = snapshot.goal, goal.status == .active else { return [] }
        let rhythm = snapshot.settings.rhythm.clamped
        let today = DayKey(now, calendar: calendar)
        var result: [PlannedReminder] = []
        for offset in 0..<7 {
            let key = today.adding(days: offset, calendar: calendar)
            let day = snapshot.day(key)
            let weekday = calendar.component(.weekday, from: key.date(in: calendar, hour: 12, minute: 0))

            func firstFire(_ time: TimeOfDay) -> Date {
                let date = key.date(in: calendar, hour: time.hour, minute: time.minute)
                return date > now ? date : key.adding(days: 7, calendar: calendar).date(in: calendar, hour: time.hour, minute: time.minute)
            }

            /// Today's weekday while tonight is special: the same reminder a week from today, as a one-off.
            func nextWeek(_ kind: ReminderKind, _ time: TimeOfDay, body: String) -> PlannedReminder {
                let later = key.adding(days: 7, calendar: calendar)
                return PlannedReminder(kind: kind, day: later, time: time,
                                       date: later.date(in: calendar, hour: time.hour, minute: time.minute),
                                       body: body, weekday: weekday)
            }

            let morning = key.date(in: calendar, hour: rhythm.morning.hour, minute: rhythm.morning.minute)
            let handledEarly = offset == 0 && morning > now && (day?.morningHandled ?? false)
            if handledEarly {
                result.append(nextWeek(.morning, rhythm.morning, body: goal.text))
            } else {
                result.append(PlannedReminder(kind: .morning, day: key, time: rhythm.morning, date: firstFire(rhythm.morning),
                                              body: goal.text, repeatsWeekly: true, weekday: weekday))
            }

            let evening = key.date(in: calendar, hour: rhythm.evening.hour, minute: rhythm.evening.minute)
            if offset == 0, evening > now, day?.reflection != nil || day?.step != nil {
                if day?.reflection == nil, let title = day?.step?.title {
                    result.append(PlannedReminder(kind: .evening, day: key, time: rhythm.evening, date: evening,
                                                  body: title, weekday: weekday))
                }
                result.append(nextWeek(.evening, rhythm.evening, body: Self.noStepEveningBody))
                continue
            }
            result.append(PlannedReminder(kind: .evening, day: key, time: rhythm.evening, date: firstFire(rhythm.evening),
                                          body: Self.noStepEveningBody, repeatsWeekly: true, weekday: weekday))
        }
        return result
    }
}

/// The date components a reminder's calendar trigger matches.
///
/// - Rhythm following the device (`Settings.timeZoneID == nil`): **floating**. No time zone is set and the
///   calendar follows the device's zone (`TimeZone.autoupdatingCurrent`), so after a flight 07:00 fires at
///   07:00 where the phone is now, even before Compass is opened again.
/// - Rhythm pinned by I3 "Keep … time": the pinned zone travels with the trigger, so 07:00 stays 07:00 in
///   that zone.
public enum ReminderTrigger {
    /// - Parameters:
    ///   - calendar: the rhythm's calendar (`SharedStorage.calendar(for:)`: the pinned zone, else the device's).
    ///   - pinnedZoneID: `Settings.timeZoneID`.
    public static func components(for reminder: PlannedReminder, calendar: Calendar, pinnedZoneID: String?) -> DateComponents {
        var components: DateComponents
        if reminder.repeatsWeekly {
            components = DateComponents(hour: reminder.time.hour, minute: reminder.time.minute, weekday: reminder.weekday)
        } else {
            // Wall-clock fields in the rhythm's calendar: a floating one-off keeps its time of day if the
            // phone changes zone before it fires.
            components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.date)
        }
        var gregorian = Calendar(identifier: .gregorian)
        if let pinnedZoneID, let zone = TimeZone(identifier: pinnedZoneID) {
            gregorian.timeZone = zone
            components.calendar = gregorian
            components.timeZone = zone
        } else {
            gregorian.timeZone = .autoupdatingCurrent
            components.calendar = gregorian
            components.timeZone = nil
        }
        return components
    }
}

// MARK: - Storage (I4)

// MARK: - Times on screen (12- or 24-hour)

/// Times follow the user's 12/24-hour setting. The boards draw 24-hour (en_GB, as the fixtures use), so
/// screenshots keep "07:00"; a 12-hour locale (or the iOS 24-Hour Time switch off) reads "7:00 AM".
public enum TimeFormatRules {
    /// True when `locale` (which carries the iOS 24-Hour Time setting live) writes hours 0–23.
    public static func uses24Hour(locale: Locale) -> Bool {
        let pattern = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale) ?? "HH"
        // Ignore quoted literals ("HH 'Uhr'").
        var inQuote = false
        for ch in pattern {
            if ch == "'" { inQuote.toggle(); continue }
            if !inQuote, ch == "h" || ch == "K" { return false }
        }
        return true
    }

    /// The locale's AM / PM symbols ("AM", "PM" in English).
    public static func dayPeriodSymbols(locale: Locale) -> (am: String, pm: String) {
        let f = DateFormatter()
        f.locale = locale
        return (f.amSymbol, f.pmSymbol)
    }
}

extension TimeOfDay {
    /// "07:00" (24-hour) or "7:00 AM" (12-hour).
    public func text(uses24Hour: Bool, am: String = "AM", pm: String = "PM") -> String {
        if uses24Hour { return description }
        let h12 = hour % 12 == 0 ? 12 : hour % 12
        return String(format: "%d:%02d", h12, minute) + " " + (hour < 12 ? am : pm)
    }

    /// In `locale`'s format.
    public func text(locale: Locale) -> String {
        let symbols = TimeFormatRules.dayPeriodSymbols(locale: locale)
        return text(uses24Hour: TimeFormatRules.uses24Hour(locale: locale), am: symbols.am, pm: symbols.pm)
    }
}

// MARK: - Store problems at launch

/// How the app presents a store it couldn't read at launch (`StoreProblem`).
public enum StoreProblemPresentation: Hashable, Sendable {
    /// Nothing wrong: the app opens as usual.
    case none
    /// Unreadable file, copied aside: one alert, then the app runs (it starts empty; iCloud brings data back).
    case alertOnce
    /// Data from a newer Compass: saving is blocked, so the app shows only "Update Compass". No onboarding,
    /// no Today: anything made there could never be saved, and the quarantined copy must stay untouched.
    case blockingUpdateScreen

    public static func of(_ problem: StoreProblem?) -> StoreProblemPresentation {
        guard let problem else { return .none }
        return problem.blocksSaving ? .blockingUpdateScreen : .alertOnce
    }
}

// MARK: - Export (H1 "Export everything", H2 "Export first")

/// The export's progress, shared by H1 and H2 so a second tap can't start a second export whose clean-up
/// would delete the first one's files mid-zip.
public enum ExportState: Hashable, Sendable {
    case idle
    /// Building the zip; the row is disabled and says so.
    case preparing
    /// Files ready for the share sheet (never empty).
    case ready([URL])
    /// Nothing could be written; said under the row. Tapping again tries again.
    case failed

    public var isPreparing: Bool { self == .preparing }

    /// A tap on an export row: start only from idle or after a failure.
    public func start() -> ExportState? {
        switch self {
        case .idle, .failed: return .preparing
        case .preparing, .ready: return nil
        }
    }

    /// The export finished with `urls`: an empty result is a failure, never an empty share sheet.
    public static func finished(_ urls: [URL]) -> ExportState {
        urls.isEmpty ? .failed : .ready(urls)
    }

    public var readyURLs: [URL]? {
        if case .ready(let urls) = self { return urls }
        return nil
    }
}

public enum StorageRules {
    /// Below this many free bytes a recording can't start ("Your iPhone is full").
    public static let minimumFreeBytesForRecording: Int64 = 50 * 1024 * 1024

    public static func isFull(availableBytes: Int64?) -> Bool {
        guard let availableBytes else { return false }
        return availableBytes < minimumFreeBytesForRecording
    }
}
