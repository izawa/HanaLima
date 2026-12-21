import Darwin
import Foundation

// Bad sectors on the fault disk (docs/27 chapter 9). Value types only: the driver applies the
// decisions to VZ requests, and the app edits the table while the VM is stopped.

/// A half-open run of 512-byte sectors, `start..<start + count`.
public struct SectorRange: Codable, Hashable, Sendable {
    public let start: UInt64
    public let count: UInt64

    public init(start: UInt64, count: UInt64) {
        self.start = start
        self.count = count
    }

    /// Only meaningful after `isValid(capacitySectors:)`.
    public var end: UInt64 { start + count }

    /// Count at least one, and the whole run inside the disk, checked without overflow.
    public func isValid(capacitySectors: UInt64) -> Bool {
        fatalError("TODO")
    }
}

/// One user action: a kind and one or more ranges that share an ID.
public struct BadSectorEntry: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// Reads that overlap fail.
        case unreadable
        /// Overlapping sectors of a write are discarded; the write succeeds.
        case writeLost
        /// Reads fail until a write covers the sector, which removes it from the table.
        case repairOnWrite
    }

    public static let maxLabelBytes = 1024

    public let id: UUID
    public let kind: Kind
    /// Sorted by start, non-empty, no overlaps; adjacent runs are merged.
    public internal(set) var ranges: [SectorRange]
    /// Shown in the GUI only, such as the guest path the ranges were picked from.
    public let label: String?

    public init(id: UUID = UUID(), kind: Kind, ranges: [SectorRange], label: String? = nil) {
        self.id = id
        self.kind = kind
        self.ranges = ranges
        self.label = label
    }

    public var sectors: UInt64 { ranges.reduce(0) { $0 + $1.count } }
}

public struct BadSectorTable: Codable, Equatable, Sendable {
    public struct Failure: Error, Equatable, CustomStringConvertible {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    /// What a guest write does. Ranges are absolute sectors inside the request.
    public struct WritePlan: Equatable, Sendable {
        /// Sectors whose new data is discarded (writeLost).
        public let lost: [SectorRange]
        /// Sectors removed from the table once the write is accepted (repairOnWrite).
        public let repaired: [SectorRange]
        /// Entries that changed the outcome, each once.
        public let hits: [UUID]

        public init(lost: [SectorRange], repaired: [SectorRange], hits: [UUID]) {
            self.lost = lost
            self.repaired = repaired
            self.hits = hits
        }
    }

    public static let formatVersion = 1
    public static let maxEntries = 256
    public static let maxRangesPerEntry = 256
    /// Counts each repairOnWrite run of N sectors as ceil(N / 2), the most it can split into.
    public static let maxRanges = 8192

    public let version: Int
    public let diskID: UUID
    /// One more after every add, remove, removeAll and repair.
    public private(set) var revision: UInt64
    public private(set) var entries: [BadSectorEntry]

    public init(diskID: UUID) {
        version = Self.formatVersion
        self.diskID = diskID
        revision = 0
        entries = []
    }

    /// For a file read from disk: version, disk, limits, ranges inside the disk, no overlaps.
    public func validate(diskID: UUID, capacitySectors: UInt64) throws {
        fatalError("TODO")
    }

    /// Normalizes the entry's ranges (sort, merge adjacent), then refuses an empty entry, a
    /// duplicate ID, a label over the limit, a range outside the disk, an overlap with any entry,
    /// and the limits above. Changes nothing when it throws.
    public mutating func add(_ entry: BadSectorEntry, capacitySectors: UInt64) throws {
        fatalError("TODO")
    }

    public mutating func remove(id: UUID) throws {
        fatalError("TODO")
    }

    public mutating func removeAll() {
        fatalError("TODO")
    }

    /// Entries that fail a read of this run (unreadable and repairOnWrite), each once.
    public func readHits(_ range: SectorRange) -> [UUID] {
        fatalError("TODO")
    }

    public func planWrite(_ range: SectorRange) -> WritePlan {
        fatalError("TODO")
    }

    /// Removes `plan.repaired` from repairOnWrite entries, splitting runs and dropping entries
    /// left empty. Bumps the revision only when something was removed.
    public mutating func apply(_ plan: WritePlan) {
        fatalError("TODO")
    }
}

/// Per-run counters of the driver. Not saved; a reboot of the guest keeps them.
public struct BadSectorStats: Codable, Equatable, Sendable {
    public internal(set) var failedReads = 0
    public internal(set) var lostWrites = 0
    public internal(set) var lostBytes = 0
    public internal(set) var repairedSectors: UInt64 = 0
    /// Keyed by the entry's UUID string.
    public internal(set) var hits: [String: Int] = [:]

    public init() {}

    /// Returns the entries hit for the first time this run, for the event log.
    public mutating func recordRead(hits: [UUID]) -> [UUID] {
        fatalError("TODO")
    }

    public mutating func recordWrite(_ plan: BadSectorTable.WritePlan) -> [UUID] {
        fatalError("TODO")
    }
}

/// What `faultStatus` adds when the driver has a table. Older drivers omit it.
public struct BadSectorSummary: Codable, Equatable, Sendable {
    public let revision: UInt64
    public let entries: Int
    public let stats: BadSectorStats

    public init(revision: UInt64, entries: Int, stats: BadSectorStats) {
        self.revision = revision
        self.entries = entries
        self.stats = stats
    }
}

/// `faultEditSectors`: exactly one of add, remove and removeAll.
public struct FaultSectorsEdit: Codable, Equatable, Sendable {
    public let runID: String
    public let requestID: String
    public let diskID: UUID
    public let expectedRevision: UInt64
    public let add: BadSectorEntry?
    public let remove: UUID?
    public let removeAll: Bool?

    public init(runID: String, requestID: String, diskID: UUID, expectedRevision: UInt64,
                add: BadSectorEntry? = nil, remove: UUID? = nil, removeAll: Bool? = nil) {
        self.runID = runID
        self.requestID = requestID
        self.diskID = diskID
        self.expectedRevision = expectedRevision
        self.add = add
        self.remove = remove
        self.removeAll = removeAll
    }

    /// Checks run, disk, revision and that exactly one action is set, then applies it.
    public func apply(to table: inout BadSectorTable, runID: String, capacitySectors: UInt64) throws {
        fatalError("TODO")
    }
}

/// `hanalima-fault-<uuid>.bad-sectors.json` next to the raw file.
public enum BadSectorStore {
    public static let maxFileBytes = 1 << 20

    public static func url(instanceDir: URL, id: UUID) -> URL {
        instanceDir.appending(path: "hanalima-fault-\(id.uuidString.lowercased()).bad-sectors.json")
    }

    /// A missing file is an empty table. Anything else that isn't a regular file with one link,
    /// at most 1 MiB, that validates for this disk and capacity, throws.
    public static func load(instanceDir: URL, id: UUID, capacitySectors: UInt64) throws -> BadSectorTable {
        fatalError("TODO")
    }

    /// Writes `<name>.<random>.tmp` with O_EXCL, O_NOFOLLOW and 0600, fsyncs it, and renames it
    /// over the table. The old table stays if any step fails.
    public static func save(_ table: BadSectorTable, instanceDir: URL) throws {
        fatalError("TODO")
    }

    /// Ignores a missing file.
    public static func delete(instanceDir: URL, id: UUID) throws {
        fatalError("TODO")
    }

    /// Opens the raw file and takes `flock(LOCK_EX | LOCK_NB)`. The driver holds it for the whole
    /// run; the app takes it to edit a stopped VM's table or delete the disk. Throws EWOULDBLOCK
    /// when someone else holds it. Closing the descriptor releases the lock.
    public static func lockRawFile(instanceDir: URL, id: UUID) throws -> Int32 {
        fatalError("TODO")
    }

    /// Lock, load, change, save, unlock: for the app while the VM is stopped.
    public static func edit(instanceDir: URL, id: UUID, capacitySectors: UInt64,
                            _ change: (inout BadSectorTable) throws -> Void) throws -> BadSectorTable {
        fatalError("TODO")
    }
}

/// Which bad-sector actions the GUI offers. The driver checks again.
public enum BadSectorAccess {
    public enum VMState: Sendable { case stopped, running, paused, busy, unreachable }

    public static func canAdd(_ state: VMState) -> Bool {
        state == .stopped || state == .running
    }

    public static func canRemove(_ state: VMState) -> Bool {
        state == .stopped || state == .running || state == .paused
    }
}
