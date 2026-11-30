import Foundation

/// Holds one background task while the save queue has work and the app is not active, so a write queued
/// while the app is in the background (an evening summary or transcript arriving, a sync pull, a
/// notification action) is not suspended halfway, and neither is one in progress when the app leaves.
///
/// - **Begin:** when the queue goes from idle to busy (`SaveQueue.setActivity`) or the app enters the
///   background (`check()`), if the queue has work and the app is not active. Never while it is active.
/// - **One at a time:** nothing more begins while a task is held, however much is queued.
/// - **End:** when the queue reports it went idle and still is idle on the main actor (work queued in the
///   meantime is waited for: it reports idle again when done), or when iOS's time runs out (the expiration
///   handler). Each task is ended exactly once; a call for a task already ended does nothing.
///
/// The begin/end-once rules are `BackgroundTaskHolder`'s, shared with sync's `BackgroundWork`. The app passes
/// UIKit's `beginBackgroundTask` / `endBackgroundTask` (`SystemServices`); tests pass fakes.
@MainActor
public final class SaveBackgroundGuard {
    public typealias Begin = BackgroundTaskHolder.Begin
    public typealias End = BackgroundTaskHolder.End

    private let queue: SaveQueue
    private let isActive: @MainActor () -> Bool
    /// The one task, ended exactly once (on idle or on expiration).
    private let holder: BackgroundTaskHolder

    /// Starts watching `queue` (replacing any earlier `setActivity` observer).
    public init(queue: SaveQueue, isActive: @escaping @MainActor () -> Bool, begin: @escaping Begin, end: @escaping End) {
        self.queue = queue
        self.isActive = isActive
        holder = BackgroundTaskHolder(begin: begin, end: end)
        queue.setActivity { [weak self] busy in
            // Busy is reported on the queuing thread (the main actor, in the app); idle on the save worker.
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.queueChanged(busy: busy) }
            } else {
                Task { @MainActor [weak self] in self?.queueChanged(busy: busy) }
            }
        }
    }

    /// A task is held now.
    public var isHolding: Bool { holder.isHolding }

    /// Begin a task if the queue has work, the app is not active and none is held: when the queue becomes
    /// busy, and when the app enters the background.
    public func check() {
        guard !holder.isHolding, !queue.isIdle, !isActive() else { return }
        guard holder.hold() else { return }
        // The queue may have gone idle while the task began; its report is on its way, but look now.
        if queue.isIdle { holder.release() }
    }

    private func queueChanged(busy: Bool) {
        if busy {
            check()
        } else if queue.isIdle {
            holder.release()
        }
        // Reported idle but busy again: that work reports idle in turn when it is done.
    }
}
