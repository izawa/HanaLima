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
        count > 0 && start < capacitySectors && count <= capacitySectors - start
    }

    /// In start order, adjacent and overlapping runs joined: what the table keeps of one entry.
    public static func merged(_ ranges: [SectorRange]) -> [SectorRange] {
        var result: [SectorRange] = []
        for range in ranges.sorted(by: { $0.start < $1.start }) { result.appendMerged(range) }
        return result
    }
}

private extension Array where Element == SectorRange {
    /// Append in start order, coalescing adjacent and overlapping runs.
    mutating func appendMerged(_ range: SectorRange) {
        if let last, last.end >= range.start {
            self[count - 1] = SectorRange(start: last.start, count: Swift.max(last.end, range.end) - last.start)
        } else {
            append(range)
        }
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
    public private(set) var entries: [BadSectorEntry] {
        didSet { rebuildIndex() }
    }

    private struct IndexedRange: Equatable, Sendable {
        let range: SectorRange
        let entry: Int
    }

    private var index: [IndexedRange] = []
    private enum CodingKeys: CodingKey { case version, diskID, revision, entries }

    private mutating func rebuildIndex() {
        index = entries.enumerated().flatMap { i, entry in
            entry.ranges.map { IndexedRange(range: $0, entry: i) }
        }.sorted { $0.range.start < $1.range.start }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        diskID = try container.decode(UUID.self, forKey: .diskID)
        revision = try container.decode(UInt64.self, forKey: .revision)
        entries = try container.decode([BadSectorEntry].self, forKey: .entries)
        rebuildIndex()
    }

    public init(diskID: UUID) {
        version = Self.formatVersion
        self.diskID = diskID
        revision = 0
        entries = []
    }

    /// For a file read from disk: version, disk, limits, ranges inside the disk, no overlaps.
    public func validate(diskID: UUID, capacitySectors: UInt64) throws {
        guard version == Self.formatVersion else { throw Failure("unsupported bad-sector table version \(version)") }
        guard self.diskID == diskID else { throw Failure("the bad-sector table belongs to another disk") }
        guard entries.count <= Self.maxEntries else { throw Failure("too many bad-sector entries") }
        var ids: Set<UUID> = []
        var remaining = UInt64(Self.maxRanges)
        for entry in entries {
            guard ids.insert(entry.id).inserted else { throw Failure("duplicate bad-sector entry ID") }
            guard (entry.label?.utf8.count ?? 0) <= BadSectorEntry.maxLabelBytes else { throw Failure("label too long") }
            guard !entry.ranges.isEmpty else { throw Failure("missing sector ranges") }
            // Repairs may have split a single entry beyond the input limit.
            guard entry.kind == .repairOnWrite || entry.ranges.count <= Self.maxRangesPerEntry else {
                throw Failure("too many ranges in one entry")
            }
            var previousEnd: UInt64?
            for range in entry.ranges {
                guard range.isValid(capacitySectors: capacitySectors) else { throw Failure("invalid sector range") }
                if let previousEnd, range.start <= previousEnd { throw Failure("sector ranges are not normalized") }
                previousEnd = range.end
                let cost = entry.kind == .repairOnWrite ? range.count / 2 + range.count % 2 : 1
                guard cost <= remaining else { throw Failure("too many ranges after possible repairs") }
                remaining -= cost
            }
        }
        for (left, right) in zip(index, index.dropFirst()) where left.range.end > right.range.start {
            throw Failure("overlapping bad-sector entries")
        }
    }

    /// Normalizes the entry's ranges (sort, merge adjacent), then refuses an empty entry, a
    /// duplicate ID, a label over the limit, a range outside the disk, an overlap with any entry,
    /// and the limits above. Changes nothing when it throws.
    public mutating func add(_ entry: BadSectorEntry, capacitySectors: UInt64) throws {
        guard entry.ranges.count <= Self.maxRangesPerEntry else { throw Failure("too many ranges in one entry") }
        guard entry.ranges.allSatisfy({ $0.isValid(capacitySectors: capacitySectors) }) else { throw Failure("invalid sector range") }
        var normalized = entry
        normalized.ranges = SectorRange.merged(entry.ranges)
        var next = self
        next.entries.append(normalized)
        try next.validate(diskID: diskID, capacitySectors: capacitySectors)
        next.revision &+= 1
        self = next
    }

    public mutating func remove(id: UUID) throws {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { throw Failure("unknown bad-sector entry ID") }
        entries.remove(at: i)
        revision &+= 1
    }

    public mutating func removeAll() {
        entries.removeAll()
        revision &+= 1
    }

    /// Non-overlapping runs are also sorted by end. Visit only those overlapping the request.
    private func hits(_ request: SectorRange, excluding kind: BadSectorEntry.Kind,
                      visit: (BadSectorEntry.Kind, SectorRange) -> Void) -> [UUID] {
        guard !index.isEmpty, request.isValid(capacitySectors: .max) else { return [] }
        var low = 0, high = index.count
        while low < high {
            let mid = (low + high) / 2
            if index[mid].range.end <= request.start { low = mid + 1 } else { high = mid }
        }
        var matched: Set<Int> = []
        for item in index[low...] {
            guard item.range.start < request.end else { break }
            let entry = entries[item.entry]
            guard entry.kind != kind else { continue }
            matched.insert(item.entry)
            let start = max(item.range.start, request.start)
            visit(entry.kind, SectorRange(start: start, count: min(item.range.end, request.end) - start))
        }
        guard !matched.isEmpty else { return [] }
        return matched.sorted().map { entries[$0].id }
    }

    /// Entries that fail a read of this run (unreadable and repairOnWrite), each once.
    public func readHits(_ range: SectorRange) -> [UUID] {
        hits(range, excluding: .writeLost) { _, _ in }
    }

    public func planWrite(_ range: SectorRange) -> WritePlan {
        var lost: [SectorRange] = [], repaired: [SectorRange] = []
        let ids = hits(range, excluding: .unreadable) { kind, intersection in
            if kind == .writeLost { lost.appendMerged(intersection) }
            else { repaired.appendMerged(intersection) }
        }
        return WritePlan(lost: lost, repaired: repaired, hits: ids)
    }

    /// Removes `plan.repaired` from repairOnWrite entries, splitting runs and dropping entries
    /// left empty. Bumps the revision only when something was removed.
    public mutating func apply(_ plan: WritePlan) {
        guard !plan.repaired.isEmpty, !index.isEmpty else { return }
        var repairs = plan.repaired[...]
        var kept = Array(repeating: [SectorRange](), count: entries.count)
        var changed = false
        for item in index where entries[item.entry].kind == .repairOnWrite {
            var start = item.range.start
            let end = item.range.end
            while let repair = repairs.first, repair.start < end {
                if !repair.isValid(capacitySectors: .max) || repair.end <= start {
                    repairs.removeFirst()
                    continue
                }
                changed = true
                if start < repair.start {
                    kept[item.entry].append(SectorRange(start: start, count: repair.start - start))
                }
                start = repair.end
                // A merged repair may continue into the next entry.
                if start >= end { break }
                repairs.removeFirst()
            }
            if start < end { kept[item.entry].append(SectorRange(start: start, count: end - start)) }
        }
        guard changed else { return }
        entries = entries.enumerated().compactMap { i, entry in
            guard entry.kind == .repairOnWrite else { return entry }
            guard !kept[i].isEmpty else { return nil }
            var updated = entry
            updated.ranges = kept[i]
            return updated
        }
        revision &+= 1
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
        guard !hits.isEmpty else { return [] }
        failedReads += 1
        return recordHits(hits)
    }

    public mutating func recordWrite(_ plan: BadSectorTable.WritePlan) -> [UUID] {
        if !plan.lost.isEmpty {
            lostWrites += 1
            for range in plan.lost { lostBytes += Int(range.count) * FaultDiskRequest.sectorSize }
        }
        return recordHits(plan.hits)
    }

    /// Separate from recordWrite: the driver counts a repair only once the table is saved.
    public mutating func recordRepair(_ plan: BadSectorTable.WritePlan) {
        for range in plan.repaired { repairedSectors += range.count }
    }

    private mutating func recordHits(_ ids: [UUID]) -> [UUID] {
        var seen: Set<UUID> = []
        var first: [UUID] = []
        for id in ids where seen.insert(id).inserted {
            let key = id.uuidString
            hits[key, default: 0] += 1
            if hits[key] == 1 { first.append(id) }
        }
        return first
    }
}

/// What `faultStatus` adds when the driver has a table. Older drivers omit it.
public struct BadSectorSummary: Codable, Equatable, Sendable {
    /// The disk attached this run, which the effective config may no longer name.
    public let diskID: UUID
    public let revision: UInt64
    public let entries: Int
    public let stats: BadSectorStats

    public init(diskID: UUID, revision: UInt64, entries: Int, stats: BadSectorStats) {
        self.diskID = diskID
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
        guard self.runID == runID else { throw BadSectorTable.Failure("the VM run has changed") }
        guard diskID == table.diskID else { throw BadSectorTable.Failure("the fault disk has changed") }
        guard expectedRevision == table.revision else { throw BadSectorTable.Failure("the bad-sector table has changed") }
        switch (add, remove, removeAll) {
        case (let entry?, nil, nil): try table.add(entry, capacitySectors: capacitySectors)
        case (nil, let id?, nil): try table.remove(id: id)
        case (nil, nil, true): table.removeAll()
        default: throw BadSectorTable.Failure("expected exactly one bad-sector edit")
        }
    }
}

/// `hanalima-fault-<uuid>.bad-sectors.json` next to the raw file.
public enum BadSectorStore {
    public static let maxFileBytes = 1 << 20

    private static func systemError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    public static func url(instanceDir: URL, id: UUID) -> URL {
        instanceDir.appending(path: "hanalima-fault-\(id.uuidString.lowercased()).bad-sectors.json")
    }

    /// A missing file is an empty table. Anything else that isn't a regular file with one link,
    /// at most 1 MiB, that validates for this disk and capacity, throws.
    public static func load(instanceDir: URL, id: UUID, capacitySectors: UInt64) throws -> BadSectorTable {
        let file = url(instanceDir: instanceDir, id: id)
        do {
            // A FIFO must not block the type check.
            let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            if fd < 0 && errno == ENOENT { return BadSectorTable(diskID: id) }
            guard fd >= 0 else { throw systemError() }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw systemError() }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
                throw BadSectorTable.Failure("expected a regular file with one link")
            }
            guard info.st_size <= maxFileBytes else { throw BadSectorTable.Failure("file exceeds 1 MiB") }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            let data = try handle.read(upToCount: maxFileBytes + 1) ?? Data()
            guard data.count == info.st_size else { throw BadSectorTable.Failure("file size changed while reading") }
            let table = try JSONDecoder().decode(BadSectorTable.self, from: data)
            try table.validate(diskID: id, capacitySectors: capacitySectors)
            return table
        } catch {
            throw BadSectorTable.Failure("\(file.lastPathComponent): \(error)")
        }
    }

    /// Writes `<name>.<random>.tmp` with O_EXCL, O_NOFOLLOW and 0600, fsyncs it, and renames it
    /// over the table. The old table stays if any step fails.
    public static func save(_ table: BadSectorTable, instanceDir: URL) throws {
        let data = try encoded(table)
        let path = url(instanceDir: instanceDir, id: table.diskID).path
        let temp = "\(path).\(UUID().uuidString.prefix(8).lowercased()).tmp"
        let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw systemError() }
        do {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            guard fsync(fd) == 0 else { throw systemError() }
            try handle.close()
            guard rename(temp, path) == 0 else { throw systemError() }
        } catch {
            unlink(temp)
            throw error
        }
    }

    /// The file's bytes; refuses a table over the file limit.
    public static func encoded(_ table: BadSectorTable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(table)
        guard data.count <= maxFileBytes else { throw BadSectorTable.Failure("bad-sector table exceeds 1 MiB") }
        return data
    }

    /// Ignores a missing file.
    public static func delete(instanceDir: URL, id: UUID) throws {
        if unlink(url(instanceDir: instanceDir, id: id).path) != 0 && errno != ENOENT { throw systemError() }
    }

    /// Opens the raw file and takes `flock(LOCK_EX | LOCK_NB)`. The driver holds it for the whole
    /// run; the app takes it to edit a stopped VM's table or delete the disk. Throws EWOULDBLOCK
    /// when someone else holds it. Closing the descriptor releases the lock.
    public static func lockRawFile(instanceDir: URL, id: UUID) throws -> Int32 {
        let path = FaultDiskImage.url(instanceDir: instanceDir, id: id).path
        let fd = open(path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw systemError() }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let error = systemError()
            close(fd)
            throw error
        }
        return fd
    }

    /// Lock, load, change, save, unlock: for the app while the VM is stopped.
    public static func edit(instanceDir: URL, id: UUID, capacitySectors: UInt64,
                            _ change: (inout BadSectorTable) throws -> Void) throws -> BadSectorTable {
        let fd = try lockRawFile(instanceDir: instanceDir, id: id)
        defer { close(fd) }
        let original = try load(instanceDir: instanceDir, id: id, capacitySectors: capacitySectors)
        var updated = original
        try change(&updated)
        if updated != original {
            try updated.validate(diskID: id, capacitySectors: capacitySectors)
            try save(updated, instanceDir: instanceDir)
        }
        return updated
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
