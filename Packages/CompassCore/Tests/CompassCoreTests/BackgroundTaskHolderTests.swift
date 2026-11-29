import Foundation
import XCTest
@testable import CompassCore

/// `BackgroundTaskHolder`: one task at a time, each ended exactly once, on release or on expiration.
///
/// The tests are `async`: Swift 6.2's Linux test discovery crashes casting a `@MainActor` class's
/// synchronous test methods (CI's `swift test`).
@MainActor
final class BackgroundTaskHolderTests: XCTestCase {
    func makeHolder(_ tasks: FakeBackgroundTasks) -> BackgroundTaskHolder {
        BackgroundTaskHolder(begin: { tasks.begin($0) }, end: { tasks.end($0) })
    }

    func testHoldsOneTaskAndEndsItOnRelease() async {
        let tasks = FakeBackgroundTasks()
        let holder = makeHolder(tasks)
        XCTAssertTrue(holder.hold())
        XCTAssertTrue(holder.hold(), "already held")
        XCTAssertEqual(tasks.begun.count, 1)
        holder.release()
        holder.release()
        XCTAssertFalse(holder.isHolding)
        XCTAssertEqual(tasks.ended, tasks.begun)
    }

    func testExpirationEndsTheTaskOnceAndALaterReleaseDoesNothing() async {
        let tasks = FakeBackgroundTasks()
        let holder = makeHolder(tasks)
        holder.hold()
        let id = tasks.begun[0]
        tasks.expire(id)
        XCTAssertFalse(holder.isHolding)
        holder.release()
        tasks.expire(id)
        XCTAssertEqual(tasks.ended, [id])
    }

    func testAnEarlierTasksExpirationDoesNotEndTheNextOne() async {
        let tasks = FakeBackgroundTasks()
        let holder = makeHolder(tasks)
        holder.hold()
        let first = tasks.begun[0]
        holder.release()
        holder.hold()
        tasks.expire(first)
        XCTAssertTrue(holder.isHolding)
        XCTAssertEqual(tasks.ended, [first])
    }

    func testExpiringBeforeBeginReturnsEndsAtOnce() async {
        let tasks = FakeBackgroundTasks()
        tasks.expireAtOnce = true
        let holder = makeHolder(tasks)
        XCTAssertFalse(holder.hold())
        XCTAssertFalse(holder.isHolding)
        XCTAssertEqual(tasks.ended, tasks.begun)
    }

    func testARefusedTaskIsNotHeld() async {
        let tasks = FakeBackgroundTasks()
        tasks.refuse = true
        let holder = makeHolder(tasks)
        XCTAssertFalse(holder.hold())
        holder.release()
        XCTAssertTrue(tasks.ended.isEmpty)
    }
}

/// `BackgroundWork`: sync's pushes and pulls keep the app running while they are in flight and the app is
/// not active, one task for all of them, ended when the last finishes or when iOS's time runs out.
@MainActor
final class BackgroundWorkTests: XCTestCase {
    final class AppState {
        var active: Bool
        init(active: Bool) { self.active = active }
    }

    func makeWork(_ tasks: FakeBackgroundTasks, _ app: AppState) -> BackgroundWork {
        BackgroundWork(isActive: { app.active }, begin: { tasks.begin($0) }, end: { tasks.end($0) })
    }

    func testWorkStartedWhileActiveHoldsNothing() async {
        let tasks = FakeBackgroundTasks()
        let work = makeWork(tasks, AppState(active: true))
        let push = work.start()
        XCTAssertFalse(work.isHolding)
        work.finish(push)
        XCTAssertTrue(tasks.begun.isEmpty)
    }

    /// Locking the phone right after an edit: the push begun on entering the background is held until done.
    func testAPushStartedInTheBackgroundIsHeldUntilItFinishes() async {
        let tasks = FakeBackgroundTasks()
        let work = makeWork(tasks, AppState(active: false))
        let push = work.start()
        XCTAssertTrue(work.isHolding)
        XCTAssertEqual(tasks.held, 1)
        work.finish(push)
        XCTAssertFalse(work.isHolding)
        XCTAssertEqual(tasks.ended, tasks.begun)
    }

    func testOneTaskForEverythingInFlightEndedWhenTheLastFinishes() async {
        let tasks = FakeBackgroundTasks()
        let work = makeWork(tasks, AppState(active: false))
        let pull = work.start()
        let push = work.start()
        XCTAssertEqual(tasks.begun.count, 1)
        work.finish(pull)
        XCTAssertTrue(work.isHolding, "the push is still in flight")
        work.finish(pull)
        XCTAssertTrue(work.isHolding, "finishing twice counts once")
        work.finish(push)
        XCTAssertFalse(work.isHolding)
        XCTAssertEqual(tasks.ended, tasks.begun)
        XCTAssertEqual(tasks.mostHeld, 1)
    }

    /// A pull started in the foreground and still in flight when the app leaves is held until applied.
    func testEnteringTheBackgroundHoldsWorkAlreadyInFlight() async {
        let tasks = FakeBackgroundTasks()
        let app = AppState(active: true)
        let work = makeWork(tasks, app)
        work.enteredBackground()
        XCTAssertTrue(tasks.begun.isEmpty, "nothing in flight")
        let pull = work.start()
        app.active = false
        work.enteredBackground()
        XCTAssertTrue(work.isHolding)
        work.finish(pull)
        XCTAssertEqual(tasks.ended, tasks.begun)
        XCTAssertEqual(tasks.begun.count, 1)
    }

    func testExpirationEndsTheTaskOnceAndFinishingLaterDoesNotEndItAgain() async {
        let tasks = FakeBackgroundTasks()
        let work = makeWork(tasks, AppState(active: false))
        let push = work.start()
        tasks.expire(tasks.begun[0])
        XCTAssertFalse(work.isHolding)
        work.finish(push)
        XCTAssertEqual(tasks.ended, tasks.begun)
        XCTAssertEqual(work.inFlightCount, 0)
        // The next push in the background gets a task of its own.
        let next = work.start()
        XCTAssertEqual(tasks.begun.count, 2)
        work.finish(next)
        XCTAssertEqual(tasks.ended, tasks.begun)
    }
}
