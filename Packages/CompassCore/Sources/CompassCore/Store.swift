import Foundation
import Synchronization

/// Persistence for the whole snapshot. The real app syncs the JSON file through iCloud;
/// the widget reads and writes the same file in the shared App Group container.
public protocol Store: AnyObject, Sendable {
    func load() throws -> CompassSnapshot
    func save(_ snapshot: CompassSnapshot) throws
    /// Load, mutate, save as one step. `JSONFileStore` does it under file coordination, so the widget's
    /// change and the app's save never interleave.
    @discardableResult
    func update(_ body: (inout CompassSnapshot) throws -> Void) throws -> CompassSnapshot
    /// The app's save as one step (`JSONFileStore`: one coordinated write). `body` gets what is stored now
    /// and when it last changed on disk, and leaves what to write. With `replacingUnreadable`, a damaged
    /// file (`StoreError.corrupt`, already copied aside at launch) reads as `.empty` and is replaced; a
    /// newer-schema file still throws. The result carries the modification date right after the write,
    /// read in the same step, so another process's write can't slip in between.
    func update(replacingUnreadable: Bool, _ body: (inout CompassSnapshot, _ storedModifiedAt: Date?) throws -> Void) throws -> StoreWrite
    /// The app's save as `SaveQueue` makes it, in one step like `update(replacingUnreadable:_:)`, except that
    /// what is stored is read only if `body` asks: `body` gets the stamp of what is stored now, a `read`
    /// that decodes it (with `replacingUnreadable`, a damaged file reads as `.empty`; a newer-schema file
    /// throws) and a `refuseNewer` that throws for a newer-schema file without decoding the rest, and
    /// returns what to write. `SaveQueue` skips the read when the stamp is the one it saw right after its own
    /// last write or read (nobody wrote since, so the file holds what it knows), and only refuses a newer
    /// file when it would throw away what it read anyway (`StoreReload.shouldRead` is false).
    func write(replacingUnreadable: Bool, _ body: (_ stored: StoreStamp?, _ read: () throws -> CompassSnapshot,
                                                  _ refuseNewer: () throws -> Void) throws -> CompassSnapshot) throws -> StoreWrite
    /// When the stored data last changed on disk (nil: unknown, or nothing stored).
    var modifiedAt: Date? { get }
    /// What is stored now, told apart from any other write (nil: nothing stored, or unknown).
    var stamp: StoreStamp? { get }
}

/// A stored file as `SaveQueue` tells writes apart: its modification date, size and file number. An atomic
/// write replaces the file, so the widget's write after the app's gives another stamp even within the same
/// second.
public struct StoreStamp: Hashable, Sendable {
    public var modifiedAt: Date
    /// The size in bytes (`InMemoryStore`: a count of writes).
    public var size: Int?
    /// The file system's file number (inode); nil where unknown.
    public var fileNumber: Int?

    public init(modifiedAt: Date, size: Int? = nil, fileNumber: Int? = nil) {
        self.modifiedAt = modifiedAt
        self.size = size
        self.fileNumber = fileNumber
    }
}

/// What `Store.update(replacingUnreadable:_:)` wrote.
public struct StoreWrite: Equatable, Sendable {
    public var snapshot: CompassSnapshot
    /// The store's modification date right after the write.
    public var modifiedAt: Date?
    /// The store's stamp right after the write, read in the same step.
    public var stamp: StoreStamp?

    public init(snapshot: CompassSnapshot, modifiedAt: Date?, stamp: StoreStamp? = nil) {
        self.snapshot = snapshot
        self.modifiedAt = modifiedAt
        self.stamp = stamp
    }
}

extension Store {
    /// Load, mutate, save. Returns the saved snapshot.
    @discardableResult
    public func update(_ body: (inout CompassSnapshot) throws -> Void) throws -> CompassSnapshot {
        var snapshot = try load()
        try body(&snapshot)
        try save(snapshot)
        return snapshot
    }

    /// Reads first, always, then lets `body` change what was read.
    public func update(replacingUnreadable: Bool, _ body: (inout CompassSnapshot, Date?) throws -> Void) throws -> StoreWrite {
        try write(replacingUnreadable: replacingUnreadable) { stamp, read, _ in
            var snapshot = try read()
            try body(&snapshot, stamp?.modifiedAt)
            return snapshot
        }
    }

    public func write(replacingUnreadable: Bool, _ body: (StoreStamp?, () throws -> CompassSnapshot, () throws -> Void) throws -> CompassSnapshot) throws -> StoreWrite {
        let snapshot = try body(stamp, {
            do {
                return try load()
            } catch StoreError.corrupt where replacingUnreadable {
                return .empty
            }
        }, {})
        try save(snapshot)
        return StoreWrite(snapshot: snapshot, modifiedAt: modifiedAt, stamp: stamp)
    }

    public var modifiedAt: Date? { nil }
    public var stamp: StoreStamp? { modifiedAt.map { StoreStamp(modifiedAt: $0) } }

    /// Mark the step for `key` done (or undo). No-op if there is no step. Stamps the completion
    /// (`completionChangedAt`, not `updatedAt`) so sync keeps this change over an older copy on another
    /// device without undoing a title edit made there (the widget calls this from its own process).
    @discardableResult
    public func setStepDone(_ done: Bool, on key: DayKey, at date: Date) throws -> CompassSnapshot {
        try update { snap in
            snap.updateDay(key) { day in
                guard day.step != nil else { return }
                day.step?.completedAt = done ? date : nil
                day.step?.completionChangedAt = date
            }
        }
    }
}

public final class InMemoryStore: Store, Sendable {
    private struct State {
        var snapshot: CompassSnapshot
        var saveCount = 0
        var loadCount = 0
        var revision = 0
        var modifiedAt: Date?
        var failsSaving = false
    }
    private let state: Mutex<State>

    /// How many times `save` ran (tests).
    public var saveCount: Int { state.withLock { $0.saveCount } }
    /// How many times what is stored was read: `load`, and a `write` whose body read it (tests).
    public var loadCount: Int { state.withLock { $0.loadCount } }

    public init(_ snapshot: CompassSnapshot = .empty) {
        state = Mutex(State(snapshot: snapshot))
    }

    public func load() throws -> CompassSnapshot {
        state.withLock {
            $0.loadCount += 1
            return $0.snapshot
        }
    }

    public func save(_ snapshot: CompassSnapshot) throws {
        try state.withLock { try Self.save(snapshot, into: &$0) }
    }

    private static func save(_ snapshot: CompassSnapshot, into state: inout State) throws {
        if state.failsSaving { throw CocoaError(.fileWriteOutOfSpace) }
        state.snapshot = snapshot
        state.saveCount += 1
        state.revision += 1
        state.modifiedAt = Date()
    }

    /// One step under the lock, as `JSONFileStore` does it under file coordination.
    /// An in-memory store holds no other schema: `refuseNewer` never throws and isn't counted as a read.
    public func write(replacingUnreadable: Bool, _ body: (StoreStamp?, () throws -> CompassSnapshot, () throws -> Void) throws -> CompassSnapshot) throws -> StoreWrite {
        try state.withLock { s in
            let current = s.snapshot
            var reads = 0
            let snapshot = try body(Self.stamp(of: s), {
                reads += 1
                return current
            }, {})
            s.loadCount += reads
            try Self.save(snapshot, into: &s)
            return StoreWrite(snapshot: snapshot, modifiedAt: s.modifiedAt, stamp: Self.stamp(of: s))
        }
    }

    public var modifiedAt: Date? { state.withLock { $0.modifiedAt } }
    public var stamp: StoreStamp? { state.withLock { Self.stamp(of: $0) } }

    private static func stamp(of state: State) -> StoreStamp? {
        state.modifiedAt.map { StoreStamp(modifiedAt: $0, size: state.revision) }
    }

    /// Tests: make every save fail (a full disk), or work again.
    public var failsSaving: Bool {
        get { state.withLock { $0.failsSaving } }
        set { state.withLock { $0.failsSaving = newValue } }
    }

    /// Tests: another process (the widget) writes the store.
    public func writeExternally(_ snapshot: CompassSnapshot, at date: Date) {
        state.withLock {
            $0.snapshot = snapshot
            $0.revision += 1
            $0.modifiedAt = date
        }
    }
}

public enum StoreError: Error, Equatable {
    /// The file isn't a snapshot this version can read (truncated, damaged, hand-edited).
    case corrupt(String)
    /// Written by a newer version of Compass (`schemaVersion` above `CompassSnapshot.currentSchema`).
    case newerSchema(Int)
}

/// Why the store couldn't be read at launch, and where the unreadable file was copied.
public struct StoreProblem: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// Unreadable. A copy is kept; Compass starts empty (sync brings iCloud data back) and later saves
        /// replace the damaged file.
        case corrupt
        /// From a newer Compass. A copy is kept and the file is never overwritten: saves are refused
        /// until Compass is updated.
        case newerSchema(Int)
    }

    public var kind: Kind
    /// The copy set aside next to the store ("compass.unreadable-20261110-153000.json"). nil if copying failed.
    public var quarantinedCopy: URL?

    public init(kind: Kind, quarantinedCopy: URL?) {
        self.kind = kind
        self.quarantinedCopy = quarantinedCopy
    }

    /// Saving would overwrite data this version can't read.
    public var blocksSaving: Bool {
        if case .newerSchema = kind { return true }
        return false
    }
}

/// What `JSONFileStore.storedChange(_:against:)` gives: the new snapshot in stored form and how it differs
/// from the old one, found in the same pass over the days.
public struct StoredChange: Sendable {
    /// `asStored(new)`.
    public var snapshot: CompassSnapshot
    /// Indexes into `snapshot.days` of the days that differ from `old`'s day under the same key (or that
    /// `old` doesn't have). Every other day equals that day of `old`.
    public var changedDays: [Int]
    /// `snapshot.days == old.days`: no day changed and none moved, came or went.
    public var daysUnchanged: Bool
    /// Something outside `days` differs from `old` (goal, past goals, settings).
    public var outsideDaysChanged: Bool

    /// `snapshot == old`.
    public var isUnchanged: Bool { daysUnchanged && !outsideDaysChanged }

    /// The recordings `snapshot` uses that `old` might not have: those of the changed days and of the goals.
    /// Together with `old.referencedAudioFiles` it covers `snapshot.referencedAudioFiles`, so a caller that
    /// noted every snapshot before notes the same set without walking the whole history.
    public var referencedAudioFiles: Set<String> {
        var names = Set<String>()
        for i in changedDays { snapshot.days[i].addReferencedAudioFiles(to: &names) }
        snapshot.addGoalAudioFiles(to: &names)
        return names
    }
}

/// What `JSONFileStore.loadAtLaunch` read: the snapshot (or `.empty` and the problem), and the file's stamp
/// taken before the read, so it never describes a later write than the one read.
public struct LaunchLoad: Sendable {
    public var snapshot: CompassSnapshot
    public var problem: StoreProblem?
    public var stamp: StoreStamp?
}

/// JSON file store. A missing file loads as `.empty`. Writes are atomic, and reads and writes are
/// coordinated (`NSFileCoordinator`) because the widget's process reads and writes the same file.
public final class JSONFileStore: Store, Sendable {
    public let url: URL
    private let lock = NSLock()
    /// Set by `loadRecovering` when the file on disk is from a newer schema: saves are refused.
    private let blockedBy = Mutex<Int?>(nil)

    public init(url: URL) {
        self.url = url
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// `value` exactly as it reads back from a file written with `encoder()` (the store, a sync envelope,
    /// the sync state): dates lose their fractions of a second. Whatever is compared with another device's
    /// decoded data, or keyed by a date (an evening entry's `createdAt`), must be held in this form, or this
    /// device sees 21:00:00.7 where every other device sees 21:00:00. Returns `value` unchanged if it
    /// doesn't encode.
    public static func asStored<T: Codable>(_ value: T) -> T {
        guard let data = try? encoder().encode(value), let back = try? decoder().decode(T.self, from: data) else { return value }
        return back
    }

    /// `asStored(new)` at the cost of what changed since `old`, which must already be in stored form (the
    /// app's snapshot always is: it comes from a file, from an earlier call, or is `.empty` or a fixture).
    /// A day equal to the day of `old` with the same key is already stored and is kept as it is; every other
    /// day, and everything outside `days` (goal, past goals, settings, any field added later), goes through
    /// one round trip together. A full round trip of a year of days takes tens of milliseconds; this takes
    /// about one. Equal to `asStored(new)` (`StoredFormTests`).
    public static func asStored(_ new: CompassSnapshot, against old: CompassSnapshot) -> CompassSnapshot {
        storedChange(new, against: old).snapshot
    }

    /// `asStored(_:against:)`, with what the one pass over the days found out: which days differ from `old`,
    /// and whether the result equals `old`. `AppModel.commit` uses it for its no-op check and for the
    /// recordings it notes, so neither walks the whole history again (`StoredFormTests`: equal to the full
    /// computation over random edits).
    public static func storedChange(_ new: CompassSnapshot, against old: CompassSnapshot) -> StoredChange {
        var changed: [Int] = []
        var oldByKey: [DayKey: Day]?
        // Every day sits where `old` has its key, and there are as many: then `days` equal `old.days` exactly
        // when no day changed. Otherwise some position holds a different day, so they differ.
        var sameOrder = new.days.count == old.days.count
        for (i, day) in new.days.enumerated() {
            let before: Day?
            if i < old.days.count, old.days[i].key == day.key {
                before = old.days[i] // the usual case: same order, so no lookup
            } else {
                sameOrder = false
                if oldByKey == nil { oldByKey = Dictionary(old.days.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first }) }
                before = oldByKey?[day.key]
            }
            if before != day { changed.append(i) }
        }
        var rest = new
        rest.days = changed.map { new.days[$0] }
        let stored = asStored(rest)
        // Decoding keeps the count and order of `days`; if `rest` didn't encode it came back unchanged,
        // exactly as `asStored(new)` would return `new`.
        var outside = stored
        outside.days = []
        var oldOutside = old
        oldOutside.days = []
        var out = stored
        out.days = new.days
        for (j, i) in changed.enumerated() { out.days[i] = stored.days[j] }
        return StoredChange(snapshot: out, changedDays: changed, daysUnchanged: sameOrder && changed.isEmpty,
                            outsideDaysChanged: outside != oldOutside)
    }

    /// `asStored(envelope)` for an envelope whose snapshot is already in stored form (the app's snapshot
    /// always is, see `asStored(_:against:)`): only the rest (`savedAt`, tombstones, the wipe, audio
    /// tombstones) goes through a round trip; the snapshot is put back as it is. Equal to `asStored(envelope)`.
    public static func asStored(_ envelope: SyncEnvelope, snapshotIsStored: Bool) -> SyncEnvelope {
        guard snapshotIsStored else { return asStored(envelope) }
        var rest = envelope
        rest.snapshot = .empty
        var out = asStored(rest)
        out.snapshot = envelope.snapshot
        return out
    }

    /// Throws `StoreError.newerSchema` for a file from a newer Compass (never misread as empty) and
    /// `StoreError.corrupt` for one that doesn't decode.
    public func load() throws -> CompassSnapshot {
        lock.lock(); defer { lock.unlock() }
        return try coordinated(.reading) { try readFile(at: $0) }
    }

    /// Load, change and save under one coordinated write, so another process can't write in between.
    @discardableResult
    public func update(_ body: (inout CompassSnapshot) throws -> Void) throws -> CompassSnapshot {
        try update(replacingUnreadable: false) { snapshot, _ in try body(&snapshot) }.snapshot
    }

    /// One coordinated write: the stamp, the read or the schema check (only if `body` asks), the atomic write
    /// and the stamp after it, so another process can't write in between.
    public func write(replacingUnreadable: Bool, _ body: (StoreStamp?, () throws -> CompassSnapshot, () throws -> Void) throws -> CompassSnapshot) throws -> StoreWrite {
        lock.lock(); defer { lock.unlock() }
        if let blocked = blockedBy.withLock({ $0 }) { throw StoreError.newerSchema(blocked) }
        return try coordinated(.writing) { file in
            let snapshot = try body(Self.stamp(of: file), {
                do {
                    return try readFile(at: file)
                } catch StoreError.corrupt where replacingUnreadable {
                    return .empty
                }
            }, {
                // The file's bytes and its schema header only (about a tenth of a decode); a damaged file
                // passes, as `read` with `replacingUnreadable` would replace it.
                _ = try fileData(at: file)
            })
            try writeFile(snapshot, to: file)
            let after = Self.stamp(of: file)
            return StoreWrite(snapshot: snapshot, modifiedAt: after?.modifiedAt, stamp: after)
        }
    }

    public var modifiedAt: Date? { Self.stamp(of: url)?.modifiedAt }
    public var stamp: StoreStamp? { Self.stamp(of: url) }

    private static func stamp(of file: URL) -> StoreStamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let date = attributes[.modificationDate] as? Date else { return nil }
        return StoreStamp(modifiedAt: date, size: (attributes[.size] as? NSNumber)?.intValue,
                          fileNumber: (attributes[.systemFileNumber] as? NSNumber)?.intValue)
    }

    private enum Access { case reading, writing, deleting }

    /// Runs `body` while holding file coordination for the store (other processes wait), with the URL the
    /// coordinator hands back (the one to use inside the block). On platforms without `NSFileCoordinator`
    /// (Linux tests) the in-process lock is all there is.
    private func coordinated<T>(_ access: Access, _ body: (URL) throws -> T) throws -> T {
        #if canImport(Darwin)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<T, Error>?
        switch access {
        case .reading:
            coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
                result = Result { try body(file) }
            }
        case .writing:
            coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError) { file in
                result = Result { try body(file) }
            }
        case .deleting:
            coordinator.coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { file in
                result = Result { try body(file) }
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
        #else
        return try body(url)
        #endif
    }

    /// The file's bytes, refused if a newer Compass wrote them; nil when there is no file.
    private func fileData(at file: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try Data(contentsOf: file)
        if let version = CompassSnapshot.schemaVersion(of: data), version > CompassSnapshot.currentSchema {
            throw StoreError.newerSchema(version)
        }
        return data
    }

    private func readFile(at file: URL) throws -> CompassSnapshot {
        guard let data = try fileData(at: file) else { return .empty }
        do {
            return try Self.decoder().decode(CompassSnapshot.self, from: data)
        } catch {
            throw StoreError.corrupt(String(describing: error))
        }
    }

    /// Launch-time load that never loses data: an unreadable or newer file is copied aside (never
    /// overwriting an earlier copy) and reported; the app starts from `.empty`. A newer-schema file also
    /// blocks saving through this store, so it is never overwritten.
    public func loadRecovering(now: Date = Date()) -> (snapshot: CompassSnapshot, problem: StoreProblem?) {
        do {
            return (try load(), nil)
        } catch StoreError.newerSchema(let version) {
            let copy = quarantine(label: "newer-schema", now: now)
            blockedBy.withLock { $0 = version }
            return (.empty, StoreProblem(kind: .newerSchema(version), quarantinedCopy: copy))
        } catch {
            let copy = quarantine(label: "unreadable", now: now)
            return (.empty, StoreProblem(kind: .corrupt, quarantinedCopy: copy))
        }
    }

    /// The app's launch read: `loadRecovering`, with the file's stamp read before it. The stamp seeds
    /// `SaveQueue` (and `lastSavedAt`) as "what memory holds". Read after the file, a widget write landing
    /// between the two reads would be taken for the one memory holds: becoming active would not read it and
    /// the first save would overwrite it. Read before, that write changes the stamp and is taken in.
    public func loadAtLaunch(now: Date = Date()) -> LaunchLoad {
        loadAtLaunch(now: now, afterLoad: {})
    }

    /// `loadAtLaunch`, with `afterLoad` run right after the file is read (tests: another process writes there).
    func loadAtLaunch(now: Date, afterLoad: () -> Void) -> LaunchLoad {
        let stamp = self.stamp
        let (snapshot, problem) = loadRecovering(now: now)
        afterLoad()
        return LaunchLoad(snapshot: snapshot, problem: problem, stamp: stamp)
    }

    /// Copy the store file next to itself under a new name. Returns the copy, or nil if nothing was copied.
    @discardableResult
    public func quarantine(label: String, now: Date = Date()) -> URL? {
        lock.lock(); defer { lock.unlock() }
        // A coordinated read, so the widget can't be halfway through writing the file being copied.
        return try? coordinated(.reading) { file in copyAside(file, label: label, now: now) }
    }

    private func copyAside(_ file: URL, label: String, now: Date) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let stem = url.deletingPathExtension().lastPathComponent + ".\(label)-\(f.string(from: now))"
        let dir = url.deletingLastPathComponent()
        for n in 0..<1000 {
            let name = n == 0 ? "\(stem).json" : "\(stem)-\(n).json"
            let target = dir.appendingPathComponent(name)
            if fm.fileExists(atPath: target.path) { continue }
            do {
                try fm.copyItem(at: file, to: target)
                return target
            } catch {
                return nil
            }
        }
        return nil
    }

    public func save(_ snapshot: CompassSnapshot) throws {
        lock.lock(); defer { lock.unlock() }
        if let blocked = blockedBy.withLock({ $0 }) { throw StoreError.newerSchema(blocked) }
        try coordinated(.writing) { try writeFile(snapshot, to: $0) }
    }

    private func writeFile(_ snapshot: CompassSnapshot, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try Self.encoder().encode(snapshot)
        try data.write(to: file, options: .atomic)
    }

    /// Remove the file (H2 Delete everything), coordinated like every write. Refused for a newer-schema file.
    public func deleteAll() throws {
        lock.lock(); defer { lock.unlock() }
        if let blocked = blockedBy.withLock({ $0 }) { throw StoreError.newerSchema(blocked) }
        try coordinated(.deleting) { file in
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }
}
