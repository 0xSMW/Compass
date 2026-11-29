import Foundation

/// Holds at most one platform background task (UIKit's `beginBackgroundTask`) and ends each one exactly
/// once: when its owner releases it, or when iOS's time runs out (the expiration handler), whichever comes
/// first. A release or an expiration for a task already ended does nothing, and an expiration handler that
/// runs before `begin` returns ends the task at once instead of holding it.
///
/// The begin/end-once rules shared by `SaveBackgroundGuard` (the store's save queue) and `BackgroundWork`
/// (sync's iCloud pushes and pulls). The app passes UIKit's calls (`SystemServices`); tests pass fakes.
@MainActor
public final class BackgroundTaskHolder {
    /// Begins a task and returns its identifier, or nil if iOS gave none. `expired` must be called if iOS's
    /// time runs out (UIKit's expiration handler); it ends the task.
    public typealias Begin = @MainActor (_ expired: @escaping @MainActor @Sendable () -> Void) -> Int?
    public typealias End = @MainActor (_ id: Int) -> Void

    private let begin: Begin
    private let end: End
    /// The task held now, and which turn it belongs to (an expiration for an earlier turn is ignored).
    private var held: (turn: UInt64, id: Int)?
    private var turns: UInt64 = 0
    /// Set while `begin` runs, so an expiration handler called from inside it is not lost.
    private var beginning: (turn: UInt64, expired: Bool)?

    public init(begin: @escaping Begin, end: @escaping End) {
        self.begin = begin
        self.end = end
    }

    /// A task is held now.
    public var isHolding: Bool { held != nil }

    /// Begin a task unless one is held (or being begun). Returns whether one is held afterwards: false if
    /// iOS gave none, or its time ran out before `begin` returned.
    @discardableResult
    public func hold() -> Bool {
        guard held == nil, beginning == nil else { return held != nil }
        turns += 1
        let turn = turns
        beginning = (turn, false)
        let id = begin { [weak self] in self?.expired(turn) }
        let expiredAlready = beginning?.expired ?? false
        beginning = nil
        guard let id else { return false }
        if expiredAlready {
            end(id)
            return false
        }
        held = (turn, id)
        return true
    }

    /// End the task held now, if any.
    public func release() {
        guard let task = held else { return }
        held = nil
        end(task.id)
    }

    private func expired(_ turn: UInt64) {
        if beginning?.turn == turn { beginning?.expired = true }
        guard held?.turn == turn else { return }
        release()
    }
}

/// Keeps the app running while some piece of work it started is in flight and the app is not active: sync's
/// push to iCloud (the envelope write, then the audio upload) and a pull until its merge is applied. Locking
/// the phone right after an edit otherwise suspends the app before the envelope reaches iCloud Drive.
///
/// - **Begin:** when work starts while the app is not active, or the app enters the background with work in
///   flight (`enteredBackground`). Never while it is active.
/// - **One at a time:** however much work is in flight, one task (`BackgroundTaskHolder`).
/// - **End:** when the last piece of work in flight finishes, or when iOS's time runs out. Each piece of
///   work finishes once: finishing a ticket again does nothing.
@MainActor
public final class BackgroundWork {
    /// One piece of work, handed back to `finish` when it is done (from any thread, by hopping to the main
    /// actor).
    public struct Ticket: Hashable, Sendable {
        let id: UInt64
    }

    private let isActive: @MainActor () -> Bool
    private let holder: BackgroundTaskHolder
    private var inFlight: Set<Ticket> = []
    private var next: UInt64 = 0

    public init(isActive: @escaping @MainActor () -> Bool,
                begin: @escaping BackgroundTaskHolder.Begin, end: @escaping BackgroundTaskHolder.End) {
        self.isActive = isActive
        holder = BackgroundTaskHolder(begin: begin, end: end)
    }

    /// A task is held now.
    public var isHolding: Bool { holder.isHolding }
    /// Work started and not finished yet.
    public var inFlightCount: Int { inFlight.count }

    /// Work starts now; pass the ticket to `finish` when it is done.
    public func start() -> Ticket {
        next += 1
        let ticket = Ticket(id: next)
        inFlight.insert(ticket)
        if !isActive() { holder.hold() }
        return ticket
    }

    /// The work for `ticket` is done. The task ends once nothing is in flight.
    public func finish(_ ticket: Ticket) {
        guard inFlight.remove(ticket) != nil else { return }
        if inFlight.isEmpty { holder.release() }
    }

    /// The app entered the background: hold a task while work started in the foreground finishes.
    public func enteredBackground() {
        guard !inFlight.isEmpty, !isActive() else { return }
        holder.hold()
    }
}
