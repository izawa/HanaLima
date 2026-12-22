import Foundation

/// One entry in hanalima-fault-events.jsonl. Only counters and control metadata leave the device.
public struct DiskFaultEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case armed, fired, cleared, expired, endedByReset, powerCut, hostIOError
        /// Bad sectors: table edits, repairs, a failed save, and an entry's first hit in a run.
        case sectorsAdded, sectorsRemoved, sectorsCleared, sectorsRepaired, sectorsSaveFailed, sectorsFirstHit
        /// A scenario (docs/27 chapter 11) began or ended.
        case scenarioStarted, scenarioEnded
        /// The disk was kept after a cut, or couldn't be (docs/28). Only ever in the log, with the VM
        /// off: apps that don't know it skip the line, but could not read a status with it.
        case cutImage
    }

    /// The scenario step an event belongs to. `step` counts from 1; 0 before the first step.
    public struct ScenarioInfo: Codable, Equatable, Sendable {
        public let id: String
        public let step: Int
        public let total: Int
        /// Only on `scenarioEnded`.
        public var result: FaultScenarioRun.Result?
        public init(id: String, step: Int, total: Int, result: FaultScenarioRun.Result? = nil) {
            self.id = id
            self.step = step
            self.total = total
            self.result = result
        }
    }

    /// For the sectors* kinds. Never guest data or paths.
    public struct BadSectorInfo: Codable, Equatable, Sendable {
        public let entryID: UUID?
        public let kind: BadSectorEntry.Kind?
        public let sectors: UInt64
        public let revision: UInt64
        public init(entryID: UUID?, kind: BadSectorEntry.Kind?, sectors: UInt64, revision: UInt64) {
            self.entryID = entryID
            self.kind = kind
            self.sectors = sectors
            self.revision = revision
        }
    }

    public struct Counts: Codable, Equatable, Sendable {
        /// Request numbers start at one and cover the entire run.
        public internal(set) var requests = 0
        public internal(set) var successfulWrites = 0
        public internal(set) var successfulFlushes = 0
        public internal(set) var lastSuccessfulFlush: Int?
        /// These two counts start over when a fault is armed.
        public internal(set) var errors = 0
        public internal(set) var held = 0
        public internal(set) var delayed = 0
        /// Flushes answered without writing back, since the lying power cut was armed (docs/27 chapter 13).
        public internal(set) var liedFlushes = 0
        /// The last guest flush whose write-back and fsync succeeded. Write-backs for a full cache
        /// or a stop have no request number and don't count.
        public internal(set) var lastSyncedFlush: Int?

        public init() {}

        /// Lines written before the delay fault have no `delayed`.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            requests = try c.decode(Int.self, forKey: .requests)
            successfulWrites = try c.decode(Int.self, forKey: .successfulWrites)
            successfulFlushes = try c.decode(Int.self, forKey: .successfulFlushes)
            lastSuccessfulFlush = try c.decodeIfPresent(Int.self, forKey: .lastSuccessfulFlush)
            errors = try c.decode(Int.self, forKey: .errors)
            held = try c.decode(Int.self, forKey: .held)
            delayed = try c.decodeIfPresent(Int.self, forKey: .delayed) ?? 0
            liedFlushes = try c.decodeIfPresent(Int.self, forKey: .liedFlushes) ?? 0
            lastSyncedFlush = try c.decodeIfPresent(Int.self, forKey: .lastSyncedFlush)
        }
    }

    /// The cache when a lying power cut was armed. Writes back for a full cache after this kept
    /// some of the writes the flushes lied about.
    public struct ArmedCache: Codable, Equatable, Sendable {
        public let dirtyBytes: Int
        public let pressureFlushes: Int
        public init(dirtyBytes: Int, pressureFlushes: Int) {
            self.dirtyBytes = dirtyBytes
            self.pressureFlushes = pressureFlushes
        }
    }

    public struct HostError: Codable, Equatable, Sendable {
        public enum Operation: String, Codable, Sendable { case read, write, sync }

        public let operation: Operation
        public let errno: Int32
    }

    public let runID: String
    public let date: Date
    public let kind: Kind
    /// Only the keys every version knows: the rest goes beside it, so older apps can read the line.
    public let fault: DiskFaultSpec?
    public let counts: Counts
    public let droppedBytes: Int?
    public let pressureFlushes: Int?
    public let hostError: HostError?
    public var badSectors: BadSectorInfo? = nil
    public var scenario: ScenarioInfo? = nil
    /// Not for `discardBlocks`, which older apps would read as dropping everything.
    public var lieOnFlush: DiskFaultSpec.LieOnFlush? = nil
    public var armedCache: ArmedCache? = nil
    /// On the `powerCut` of a lying or recorded cut.
    public var cut: FaultDiskCutResult? = nil
    /// Only for a recorded cut, or one called off (`cleared` with `mismatch`).
    public var cutInfo: FaultCutInfo? = nil

    /// The fault as it was armed.
    public var armedFault: FaultSummary? { .init(fault, lieOnFlush: lieOnFlush, cutInfo: cutInfo) }
}

extension DiskFaultEvent {
    static let logName = "hanalima-fault-events.jsonl"

    /// Whether something is recorded: `read` gives nothing also when it can't read the file.
    public static func hasLog(instanceDir: URL) -> Bool {
        var info = stat()
        return lstat(instanceDir.appending(path: logName).path, &info) == 0 ? info.st_size > 0 : errno != ENOENT
    }

    /// The newest record of a scenario by its ID, when the driver no longer answers for it: its
    /// end (with `result`), or only that it began. Reads the whole file, so not for polling.
    public static func lastRecord(ofScenario id: String, instanceDir: URL) -> ScenarioInfo? {
        let records = read(instanceDir: instanceDir, limit: .max).compactMap(\.scenario).filter { $0.id == id }
        return records.first { $0.result != nil } ?? records.first
    }

    /// The power cut that ended a scenario. Reads the whole file, so not for polling.
    public static func powerCut(ofScenario id: String, instanceDir: URL) -> DiskFaultEvent? {
        read(instanceDir: instanceDir, limit: .max).first { $0.kind == .powerCut && $0.scenario?.id == id }
    }

    /// What became of the disk a cut was to keep, written once the VM is off. A run has one cut at most.
    public static func cutImage(ofRun id: String, instanceDir: URL) -> DiskFaultEvent? {
        read(instanceDir: instanceDir, limit: .max).first { $0.kind == .cutImage && $0.runID == id }
    }

    /// Only newline-terminated records have been completely written by the driver.
    public static func read(instanceDir: URL, limit: Int) -> [DiskFaultEvent] {
        guard limit > 0 else { return [] }
        let fd = open(instanceDir.appending(path: logName).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return [] }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let data = try? handle.readToEnd(), let end = data.lastIndex(of: 10) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return Array(data[..<end].split(separator: 10).reversed().lazy.compactMap {
            try? decoder.decode(DiskFaultEvent.self, from: $0)
        }.prefix(limit))
    }
}
