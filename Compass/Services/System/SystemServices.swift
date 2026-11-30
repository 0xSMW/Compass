import Foundation
import Observation
import UIKit
import UserNotifications
import CompassCore

/// Keeps the live app in step with the phone: permissions and storage feed `model.conditions`, the
/// device time zone drives the I3 notice and the rhythm's calendar, the 07:00 / 21:00 reminders are
/// re-planned on every change, and changes the widget made to the shared store are picked up when the
/// app becomes active. Owned by `AppModel` (`model.system`) and started once from `RootView`
/// (`.systemServices()`); never runs with `-screen` or for a unit test's model.
@MainActor
@Observable
final class SystemServices {
    /// I2 was dismissed (per device). Shown again once notifications have worked and been lost.
    private(set) var notificationsNoticeDismissed: Bool

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let scheduler = NotificationScheduler()
    @ObservationIgnored private var tapHandler: NotificationTapHandler?
    @ObservationIgnored private let network = NetworkMonitor()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var rescheduleTask: Task<Void, Never>?
    /// Fires at the next noon / evening time / midnight (or shortly after an answer that was in progress).
    @ObservationIgnored private var entryTimer: Task<Void, Never>?
    @ObservationIgnored private var started = false
    /// Keeps the app running while the model's save queue has work and the app is not active.
    @ObservationIgnored private var saveTasks: SaveBackgroundGuard?
    @ObservationIgnored private let defaults = UserDefaults.standard

    private enum Key {
        static let lastSeenZone = "compass.system.lastSeenTimeZone"
        static let noticeDismissed = "compass.system.notificationsNoticeDismissed"
    }

    init() {
        notificationsNoticeDismissed = UserDefaults.standard.bool(forKey: Key.noticeDismissed)
    }

    var isLive: Bool { started }

    // MARK: Lifecycle

    func start(model: AppModel) {
        guard !started, model.fixture == nil, !model.launch.tapThrough else { return }
        started = true
        self.model = model

        // A reminder opens the screen for the moment, but waits for an answer being said or typed (F3).
        let handler = NotificationTapHandler { [weak self] in self?.openFromReminder() }
        tapHandler = handler
        UNUserNotificationCenter.current().delegate = handler

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.deviceClockChanged() }
        })
        observers.append(center.addObserver(forName: UIApplication.significantTimeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.deviceClockChanged() }
        })
        // Store writes run on the model's save worker: let them finish before iOS suspends the app, whether
        // they were queued before it left the foreground or while it is in the background.
        saveTasks = Self.saveBackgroundGuard(for: model.saves)
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveTasks?.check() }
        })
        observers.append(center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model?.flushSaves() }
        })
        DataExport.cleanUp() // an export left behind by a killed share sheet
        network.onChange = { [weak self] online in self?.networkChanged(online) }
        network.start()
        Task { await refresh() }
    }

    /// Re-read everything (launch, and each time the app becomes active).
    func refresh() async {
        guard let model else { return }
        reloadFromStore(model)
        NSTimeZone.resetSystemTimeZone()
        observeTimeZone(model)

        var c = model.conditions
        c.microphone = PermissionMonitor.microphone
        c.speech = PermissionMonitor.speech
        c.speechOnDevice = model.transcriber.canTranscribeOnDevice
        c.notifications = await PermissionMonitor.notifications()
        c.storageFull = StorageMonitor.isFull
        if c != model.conditions { model.conditions = c }
        // Reminders work again: a later loss shows the notice again.
        if c.notifications == .granted, model.settings.notificationsEnabled, notificationsNoticeDismissed { setNoticeDismissed(false) }

        applyClock(model)
        scheduleReminders()
        if network.isOnline { await model.retryCloudWorkAfterReconnect() }
    }

    /// Reachability flipped: keep `conditions.online` true to the phone and retry what waited (D6).
    private func networkChanged(_ online: Bool) {
        guard let model else { return }
        if model.conditions.online != online { model.conditions.online = online }
        if online { Task { await model.retryCloudWorkAfterReconnect() } }
    }

    private func deviceClockChanged() {
        guard let model else { return }
        NSTimeZone.resetSystemTimeZone()
        observeTimeZone(model)
        applyClock(model)
        scheduleReminders()
    }

    /// While the save queue has work (the store, then sync's state) and the app is not active, one background
    /// task runs until the queue is idle or iOS's time runs out: begun when the app enters the background with
    /// writes queued, or when a write is queued while it is in the background (an evening summary, a sync
    /// pull, a notification action). The rules are CompassCore's `SaveBackgroundGuard`.
    private static func saveBackgroundGuard(for saves: SaveQueue) -> SaveBackgroundGuard {
        let tasks = backgroundTasks(named: "Compass save")
        return SaveBackgroundGuard(queue: saves, isActive: { UIApplication.shared.applicationState == .active },
                                   begin: tasks.begin, end: tasks.end)
    }

    /// UIKit's background tasks for CompassCore's `BackgroundTaskHolder` (the save guard here, sync's
    /// `BackgroundWork` in `SyncCoordinator`), which ends each one exactly once.
    static func backgroundTasks(named name: String) -> (begin: BackgroundTaskHolder.Begin, end: BackgroundTaskHolder.End) {
        let begin: BackgroundTaskHolder.Begin = { expired in
            let id = UIApplication.shared.beginBackgroundTask(withName: name) { expired() }
            return id == .invalid ? nil : id.rawValue
        }
        let end: BackgroundTaskHolder.End = { id in UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: id)) }
        return (begin, end)
    }

    /// The widget completes steps in its own process; take its change in (`AppModel.reloadFromStore`).
    private func reloadFromStore(_ model: AppModel) {
        model.reloadFromStore()
    }

    // MARK: Clock (the entry screen follows the day, from any screen)

    /// Judge the screen against the clock (AppModel+Clock.swift), then arm the timer for the next
    /// boundary, or look again when an answer was in progress: every few seconds while a tapped
    /// reminder or a merge waits (`pendingEntryMove`), else in a minute.
    private func applyClock(_ model: AppModel) {
        let result = model.refreshEntryForClock()
        scheduleEntryTimer(retryIn: result == .deferred ? Self.retryDelay(model) : nil)
    }

    private static func retryDelay(_ model: AppModel) -> TimeInterval {
        model.pendingEntryMove == nil ? 60 : 3
    }

    private func openFromReminder() {
        guard let model else { return }
        if model.openFromReminder() == .deferred { scheduleEntryTimer(retryIn: Self.retryDelay(model)) }
    }

    /// A merge from another device changed the snapshot (SyncCoordinator): re-judge the screen (F2).
    func mergeApplied(phaseBefore: DayPhase) {
        guard let model else { return }
        if model.refreshEntryAfterMerge(phaseBefore: phaseBefore) == .deferred { scheduleEntryTimer(retryIn: Self.retryDelay(model)) }
    }

    /// Re-arm the boundary timer (also after the rhythm changes).
    func scheduleEntryTimer(retryIn: TimeInterval? = nil) {
        guard let model else { return }
        entryTimer?.cancel()
        let now = model.now
        let fire = retryIn.map { now.addingTimeInterval($0) } ?? model.nextEntryBoundary.addingTimeInterval(1)
        let delay = max(1, fire.timeIntervalSince(now))
        entryTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, let model = self.model else { return }
            self.applyClock(model)
        }
    }

    // MARK: Time zone (I3)

    private func observeTimeZone(_ model: AppModel) {
        let observation = TimeZoneRules.observe(deviceZoneID: TimeZone.current.identifier,
                                                lastSeenID: defaults.string(forKey: Key.lastSeenZone),
                                                pinnedID: model.settings.timeZoneID)
        apply(observation, to: model)
    }

    /// OK (follow the device) or Keep <old> time (pin the rhythm to the old zone).
    func answerTimeZone(keepPrevious: Bool) {
        guard let model, let previous = model.conditions.previousTimeZoneID else { return }
        let change = TimeZoneChange(previousID: previous, currentID: TimeZone.current.identifier)
        apply(keepPrevious ? TimeZoneRules.keepPrevious(change) : TimeZoneRules.acknowledge(change), to: model)
        applyClock(model)
        scheduleReminders()
    }

    private func apply(_ observation: TimeZoneObservation, to model: AppModel) {
        defaults.set(observation.lastSeenID, forKey: Key.lastSeenZone)
        if model.settings.timeZoneID != observation.pinnedID {
            model.updateSettings { $0.timeZoneID = observation.pinnedID }
        }
        if model.conditions.previousTimeZoneID != observation.change?.previousID {
            model.conditions.previousTimeZoneID = observation.change?.previousID
        }
        let calendar = SharedStorage.calendar(for: model.settings)
        if calendar.timeZone != model.calendar.timeZone { model.calendar = calendar }
    }

    // MARK: Notifications (I2, I5)

    func scheduleReminders() {
        // Data from a newer Compass: the model holds nothing, and re-planning from it would remove the
        // reminders that version scheduled.
        guard let model, !(model.storeProblem?.blocksSaving ?? false) else { return }
        let snapshot = model.snapshot, calendar = model.calendar, now = model.now
        rescheduleTask?.cancel()
        rescheduleTask = Task { [scheduler] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await scheduler.reschedule(snapshot: snapshot, calendar: calendar, now: now)
        }
    }

    /// Ask for notification permission (A6, I2 "Turn on" before iOS has asked). Returns the new state.
    func requestNotifications() async -> PermissionState {
        let state = await scheduler.requestAuthorization()
        model?.conditions.notifications = state
        scheduleReminders()
        return state
    }

    /// I2 "Turn on": switch reminders on and ask iOS, or open Compass's notification settings once denied.
    func turnOnNotifications() async {
        guard let model else { return }
        if !model.settings.notificationsEnabled { model.updateSettings { $0.notificationsEnabled = true } }
        switch await PermissionMonitor.notifications() {
        case .notDetermined:
            _ = await requestNotifications()
        case .denied:
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { _ = await UIApplication.shared.open(url) }
        case .granted:
            model.conditions.notifications = .granted
            scheduleReminders()
        }
    }

    func setNoticeDismissed(_ dismissed: Bool) {
        notificationsNoticeDismissed = dismissed
        if started { defaults.set(dismissed, forKey: Key.noticeDismissed) }
    }

    // MARK: Recording checks (I1, I4, speech)

    /// Before a recording: ask for the microphone and speech if iOS hasn't yet, record whether speech can
    /// become text on this phone (`conditions.speech`, `speechOnDevice`), then report what blocks a note.
    /// Speech being unavailable doesn't block a note (it is kept as audio, `VoiceRules.startProblem`).
    func prepareToRecord() async -> RecordingBlock? {
        guard let model else { return nil }
        if PermissionMonitor.microphone == .notDetermined { _ = await model.recorder.requestPermission() }
        if PermissionMonitor.microphone == .notDetermined { _ = await PermissionMonitor.requestMicrophone() }
        if PermissionMonitor.speech == .notDetermined { _ = await model.transcriber.requestPermission() }
        model.conditions.microphone = PermissionMonitor.microphone
        model.conditions.speech = PermissionMonitor.speech
        model.conditions.speechOnDevice = model.transcriber.canTranscribeOnDevice
        model.conditions.storageFull = StorageMonitor.isFull
        return RecordingBlock(model.conditions)
    }
}

/// Why a Today note can't start recording (the notes-row notice). The rule is CompassCore's
/// `VoiceRules.startProblem` for an answer that keeps its audio without words.
enum RecordingBlock: Equatable {
    /// I1: "The microphone is off for Compass."
    case microphoneOff
    /// I4: "Your iPhone is full, so audio can’t be saved."
    case storageFull

    init?(_ conditions: SystemConditions) {
        switch VoiceRules.startProblem(microphone: conditions.microphone, speech: conditions.speechStatus,
                                       storageFull: conditions.storageFull, keepsAudioWithoutWords: true) {
        case .microphoneOff?: self = .microphoneOff
        case .storageFull?: self = .storageFull
        default: return nil
        }
    }
}
