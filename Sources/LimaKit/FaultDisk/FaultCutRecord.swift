import Foundation

/// One 4 KiB block with writes in the cache at a power cut (docs/28). Never guest data.
public struct FaultCutEntry: Codable, Equatable, Sendable {
    public static let blockSize = 4096
    public static let sectorsPerBlock = blockSize / FaultDiskRequest.sectorSize

    /// From the start of the disk, in 4 KiB blocks.
    public let block: Int64
    /// The 512-byte sectors written; bit 0 is the first one of the block.
    public let dirtyMask: UInt8
    /// Written back (true) or dropped (false). Nil when the cut was called off, so nothing was decided.
    public let keep: Bool?

    public init(block: Int64, dirtyMask: UInt8, keep: Bool? = nil) {
        self.block = block
        self.dirtyMask = dirtyMask
        self.keep = keep
    }

    func deciding(_ keep: Bool) -> Self { Self(block: block, dirtyMask: dirtyMask, keep: keep) }

    public var sectors: Int { dirtyMask.nonzeroBitCount }
    public var bytes: Int { sectors * FaultDiskRequest.sectorSize }
}

/// Beside `fault` in the status and the event log, for a recorded cut.
public struct FaultCutInfo: Codable, Equatable, Sendable {
    /// The first few of `discardBlockCount` blocks named.
    public var discardBlocks: [Int64]?
    public var discardBlockCount: Int?
    /// With the first few of `fileBlockCount` blocks.
    public var fileBlocks: DiskFaultSpec.LieOnFlush.FileBlocks?
    public var fileBlockCount: Int?
    public var replay: DiskFaultSpec.ReplayCut?
    /// The cached sectors weren't those asked for, so the power stayed on.
    public var mismatch: FaultCutMismatch?
    /// The saved record, and the SHA-256 of its file.
    public var recordID: UUID?
    public var sha256: String?
    /// Why the record could not be saved. The cut happened all the same.
    public var saveError: String?
    /// The disk as the cut leaves it is to be kept.
    public var keepImage: Bool?
    /// On `cutImage`: the image, and why it could not be made.
    public var imageID: UUID?
    public var imageError: String?

    public init() {}
}

/// What one power cut did with every cached block (docs/28 chapter 3). One JSON file per cut.
public struct FaultCutRecord: Codable, Equatable, Sendable {
    public static let currentFormat = 1
    public static let maxEntries = FaultDiskCache.capacity / FaultCutEntry.blockSize

    public enum Flush: String, Codable, Sendable { case normal, lie }

    /// How the cut chose what to keep, with the parameters of that method only.
    public struct Selection: Codable, Equatable, Sendable {
        public enum Method: String, Codable, Sendable { case discardAll, percentage, fileBlocks, discardBlocks, replay }
        public let method: Method
        public var keepPercent: Int?
        public var seed: UInt32?
        public var discardBlocks: [Int64]?
        /// Whole, so the decisions can be worked out again.
        public var fileBlocks: DiskFaultSpec.LieOnFlush.FileBlocks?
        /// The record replayed.
        public var source: UUID?
    }

    /// With neither trigger the cut was immediate.
    public struct Condition: Codable, Equatable, Sendable {
        public let afterWrites: Int?
        public let afterFlushes: Int?
        public let flush: Flush
        public let selection: Selection
        public private(set) var blockSize = FaultCutEntry.blockSize
        public private(set) var sectorSize = FaultDiskRequest.sectorSize

        public init(_ spec: DiskFaultSpec) {
            switch spec.trigger {
            case .immediate: (afterWrites, afterFlushes) = (nil, nil)
            case .afterWrites(let n): (afterWrites, afterFlushes) = (n, nil)
            case .afterFlushes(let n): (afterWrites, afterFlushes) = (nil, n)
            }
            flush = spec.liesOnFlush ? .lie : .normal
            selection = if let replay = spec.replayCut {
                .init(method: .replay, source: replay.source)
            } else if let blocks = spec.lieOnFlush?.discardBlocks {
                .init(method: .discardBlocks, discardBlocks: blocks)
            } else if let lie = spec.lieOnFlush, lie.keepPercent > 0 {
                .init(method: lie.fileBlocks == nil ? .percentage : .fileBlocks, keepPercent: lie.keepPercent, seed: lie.seed,
                      fileBlocks: lie.fileBlocks)
            } else {
                .init(method: .discardAll)
            }
        }

        public var trigger: DiskFaultSpec.Trigger {
            afterWrites.map { .afterWrites($0) } ?? afterFlushes.map { .afterFlushes($0) } ?? .immediate
        }

        /// The fault this describes, checked like any other.
        public func spec() throws -> DiskFaultSpec {
            let lie: DiskFaultSpec.LieOnFlush?, replay: DiskFaultSpec.ReplayCut?
            switch selection.method {
            case .discardAll: (lie, replay) = (flush == .lie ? .init() : nil, nil)
            case .percentage: (lie, replay) = (.init(keepPercent: selection.keepPercent ?? 0, seed: selection.seed), nil)
            case .fileBlocks:
                (lie, replay) = (.init(keepPercent: selection.keepPercent ?? 0, seed: selection.seed, fileBlocks: selection.fileBlocks), nil)
            case .discardBlocks: (lie, replay) = (.init(discardBlocks: selection.discardBlocks ?? []), nil)
            case .replay:
                guard let source = selection.source else { throw Failure("a replay without a source") }
                (lie, replay) = (nil, .init(source: source, flush: flush))
            }
            let spec = try DiskFaultSpec(kind: .powerCut, trigger: trigger, lieOnFlush: lie, recordCut: true, replayCut: replay).validated()
            guard Condition(spec) == self else { throw Failure("the selection's parameters don't fit its method") }
            return spec
        }
    }

    /// What had happened by the cut, for telling two runs apart.
    public struct Situation: Codable, Equatable, Sendable {
        /// Unsaved when the cut was armed.
        public let armedDirtyBytes: Int
        /// Write-backs for a full cache since then.
        public let pressureFlushes: Int
        public let liedFlushes: Int
        public let lastSyncedFlush: Int?
        public let badSectorRevision: UInt64

        public init(armedDirtyBytes: Int, pressureFlushes: Int, liedFlushes: Int, lastSyncedFlush: Int?, badSectorRevision: UInt64) {
            self.armedDirtyBytes = armedDirtyBytes
            self.pressureFlushes = pressureFlushes
            self.liedFlushes = liedFlushes
            self.lastSyncedFlush = lastSyncedFlush
            self.badSectorRevision = badSectorRevision
        }

        /// What a replay doesn't check and only mentions (docs/28 chapter 5).
        public func differs(from other: Self) -> Bool {
            armedDirtyBytes != other.armedDirtyBytes || pressureFlushes != other.pressureFlushes || badSectorRevision != other.badSectorRevision
        }
    }

    public private(set) var formatVersion = currentFormat
    public let driverVersion: String
    public let cutID: UUID
    public let runID: String
    public let diskID: UUID
    public let capacitySectors: UInt64
    public let date: Date
    /// The scenario's step that cut the power.
    public let scenario: DiskFaultEvent.ScenarioInfo?
    public let condition: Condition
    public let situation: Situation
    /// That of the record replayed, as it was when the replay was armed.
    public let sourceSituation: Situation?
    public let entries: [FaultCutEntry]
    /// Exactly one of these: the cut happened, or it was called off and `entries` have no decision.
    public let result: FaultDiskCutResult?
    public let mismatch: FaultCutMismatch?
    /// Nil when the cut was called off, and when the amount is unknown (see `FaultDiskCutResult.persistedBytes`).
    public let droppedBytes: Int?

    public init(driverVersion: String, cutID: UUID = UUID(), runID: String, diskID: UUID, capacitySectors: UInt64, date: Date,
                scenario: DiskFaultEvent.ScenarioInfo?, condition: Condition, situation: Situation, sourceSituation: Situation? = nil,
                entries: [FaultCutEntry], result: FaultDiskCutResult?, mismatch: FaultCutMismatch? = nil) {
        self.driverVersion = driverVersion
        self.cutID = cutID
        self.runID = runID
        self.diskID = diskID
        self.capacitySectors = capacitySectors
        self.date = date
        self.scenario = scenario
        self.condition = condition
        self.situation = situation
        self.sourceSituation = sourceSituation
        self.entries = entries
        self.result = result
        self.mismatch = mismatch
        droppedBytes = result?.droppedBytes
    }

    public struct Failure: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }

    /// A record can come from someone else: nothing in it is trusted until its parts agree.
    public func validate() throws {
        func check(_ condition: Bool, _ message: String) throws {
            if !condition { throw Failure(message) }
        }
        try check(formatVersion == Self.currentFormat, "format \(formatVersion) is not supported")
        try check(condition.blockSize == FaultCutEntry.blockSize && condition.sectorSize == FaultDiskRequest.sectorSize, "unknown block or sector size")
        try check((1...UInt64(Int64.max) / UInt64(FaultDiskRequest.sectorSize)).contains(capacitySectors), "invalid capacity")
        try check(condition.afterWrites == nil || condition.afterFlushes == nil, "two triggers")
        try check((result == nil) != (mismatch == nil), "neither a cut nor one called off")
        let spec = try condition.spec()
        try spec.checkBlocks(capacitySectors: capacitySectors)
        try check((sourceSituation != nil) == (spec.replayCut != nil), "the replayed record's situation is for a replay")
        for it in [situation, sourceSituation].compactMap(\.self) {
            try check([it.armedDirtyBytes, it.pressureFlushes, it.liedFlushes, it.lastSyncedFlush ?? 0].allSatisfy { $0 >= 0 }, "a negative count")
        }
        try check(entries.count <= Self.maxEntries, "too many entries")
        var previous: Int64 = -1
        for entry in entries {
            try check(entry.block > previous, "the blocks are not in ascending order")
            try check(entry.dirtyMask != 0, "block \(entry.block) has no written sector")
            try check((entry.keep != nil) == (result != nil), "block \(entry.block): a decision only if the cut happened")
            // The last written sector has to be on the disk; dividing keeps this from overflowing.
            let last = UInt64(FaultCutEntry.sectorsPerBlock - 1 - entry.dirtyMask.leadingZeroBitCount)
            try check(last < capacitySectors && UInt64(entry.block) <= (capacitySectors - 1 - last) / UInt64(FaultCutEntry.sectorsPerBlock),
                      "block \(entry.block) is outside the disk")
            previous = entry.block
        }
        guard let result else {
            try check(droppedBytes == nil, "called off, yet something was dropped")
            if spec.replayCut != nil { return try check(mismatch?.isPossible(with: entries) == true, "the mismatch doesn't fit the entries") }
            return try check(mismatch.map { spec.decide(entries) == .callOff(entries, $0) } == true, "the mismatch doesn't follow from the selection")
        }
        try check(condition.flush == .lie || entries.allSatisfy { $0.keep == false }, "a normal power cut keeps nothing")
        // A replay's decisions are its source's, which isn't here.
        if spec.replayCut == nil { try check(spec.decide(entries) == .cut(entries), "the decisions don't follow from the selection") }
        try check((result.writeBack == .none) == (result.selectedBlocks == 0), "the write-back doesn't match the entries")
        // Recomputed, so the totals and digests can't disagree with the entries.
        try check(result.writeBackMilliseconds ?? 0 >= 0, "a negative duration")
        var expected = FaultDiskCutResult(entries, algorithm: spec.cutAlgorithm, writeBack: result.writeBack,
                                          amountKnown: result.persistedBytes != nil)
        expected.writeBackMilliseconds = result.writeBackMilliseconds
        try check(result == expected && droppedBytes == expected.droppedBytes, "the totals don't match the entries")
    }
}

/// Cut records as files directly in the VM's folder: `limactl clone` and `limactl rename` fail
/// on a subfolder (docs/28 chapter 6).
public enum FaultCutStore {
    /// `maxEntries` entries are well under this (tested).
    public static let maxFileBytes = 2 << 20

    /// `imported`: brought in by the person, under a new ID; it may be of another disk or another VM.
    public enum Origin: String, CaseIterable, Sendable {
        case recorded = "hanalima-fault-cut-", imported = "hanalima-fault-import-"
    }

    public struct Loaded: Equatable, Sendable {
        public let record: FaultCutRecord
        /// Of the whole file.
        public let sha256: String
        public let origin: Origin
    }

    public struct File: Equatable, Identifiable, Sendable {
        public let id: UUID
        public let origin: Origin
        public let bytes: Int
        public let modified: Date
    }

    public static func url(instanceDir: URL, id: UUID, origin: Origin = .recorded) -> URL {
        instanceDir.appending(path: "\(origin.rawValue)\(id.uuidString.lowercased()).json")
    }

    /// Never over an existing record. Returns the SHA-256 of the file.
    public static func save(_ record: FaultCutRecord, instanceDir: URL) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(record)
        guard data.count <= maxFileBytes else { throw FaultCutRecord.Failure("the record exceeds 2 MiB") }
        try CheckedFile.write(data, to: url(instanceDir: instanceDir, id: record.cutID), replacing: false)
        return CheckedFile.sha256(data)
    }

    public static func load(instanceDir: URL, id: UUID) throws -> Loaded {
        let (data, origin) = try read(instanceDir: instanceDir, id: id)
        let record = try decode(data)
        guard origin == .imported || record.cutID == id else { throw FaultCutRecord.Failure("the record's ID doesn't match its file name") }
        return Loaded(record: record, sha256: CheckedFile.sha256(data), origin: origin)
    }

    private static func read(instanceDir: URL, id: UUID) throws -> (Data, Origin) {
        for origin in Origin.allCases {
            if let data = try CheckedFile.read(url(instanceDir: instanceDir, id: id, origin: origin), limit: maxFileBytes) { return (data, origin) }
        }
        throw FaultCutRecord.Failure("no such record")
    }

    static func decode(_ data: Data) throws -> FaultCutRecord {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record = try decoder.decode(FaultCutRecord.self, from: data)
        try record.validate()
        return record
    }

    /// The newest first, by name only: nothing in them is read.
    public static func list(instanceDir: URL) -> [File] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: instanceDir.path)) ?? []
        let files = names.compactMap { name -> File? in
            guard let (id, origin, temporary) = parse(name), !temporary else { return nil }
            var info = stat()
            guard lstat(instanceDir.appending(path: name).path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return File(id: id, origin: origin, bytes: Int(info.st_size),
                        modified: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9))
        }
        // One for each ID, the one `load` finds.
        let recorded = Set(files.filter { $0.origin == .recorded }.map(\.id))
        return files.filter { $0.origin == .recorded || !recorded.contains($0.id) }
            .sorted { ($0.modified, $0.id.uuidString) > ($1.modified, $1.id.uuidString) }
    }

    /// Copies a checked record in as it is, under a new ID: nothing in it names the new file.
    public static func `import`(_ source: URL, instanceDir: URL) throws -> UUID {
        guard let data = try CheckedFile.read(source, limit: maxFileBytes) else { throw POSIXError(.ENOENT) }
        _ = try decode(data)
        let id = UUID()
        try CheckedFile.write(data, to: url(instanceDir: instanceDir, id: id, origin: .imported), replacing: false)
        return id
    }

    /// The person has agreed to replace `destination`.
    public static func export(instanceDir: URL, id: UUID, to destination: URL) throws {
        let (data, _) = try read(instanceDir: instanceDir, id: id)
        _ = try decode(data)
        try data.write(to: destination, options: .atomic)
    }

    public static func delete(instanceDir: URL, id: UUID) throws {
        // The one `load` finds, should someone have given two files the same ID.
        for origin in Origin.allCases {
            if unlink(url(instanceDir: instanceDir, id: id, origin: origin).path) == 0 { return }
            guard errno == ENOENT else { throw CheckedFile.systemError() }
        }
    }

    /// Before a recorded cut is armed: the folder takes a new file and has room for the largest record.
    public static func checkRoom(instanceDir: URL) throws {
        var info = statfs()
        guard statfs(instanceDir.path, &info) == 0 else { throw CheckedFile.systemError() }
        guard info.f_bavail * UInt64(info.f_bsize) >= UInt64(maxFileBytes) else { throw POSIXError(.ENOSPC) }
        let probe = url(instanceDir: instanceDir, id: UUID())
        try CheckedFile.write(Data(), to: probe, replacing: false)
        guard unlink(probe.path) == 0 else { throw CheckedFile.systemError() }
    }

    /// For a copied VM: the records belong to the original. Removes the links themselves, never
    /// what they point to.
    static func removeAll(instanceDir: URL) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: instanceDir.path) where parse(name) != nil {
            guard unlink(instanceDir.appending(path: name).path) == 0 || errno == ENOENT else { throw CheckedFile.systemError() }
        }
    }

    /// `<origin><UUID>.json`, or the temporary file of one.
    private static func parse(_ name: String) -> (id: UUID, origin: Origin, temporary: Bool)? {
        guard let origin = Origin.allCases.first(where: { name.hasPrefix($0.rawValue) }) else { return nil }
        let rest = name.dropFirst(origin.rawValue.count)
        guard let id = UUID(uuidString: String(rest.prefix(36))), rest.hasPrefix(id.uuidString.lowercased()) else { return nil }
        let ending = rest.dropFirst(36)
        guard ending == ".json" || ending.wholeMatch(of: /\.json\.[0-9a-f]{8}\.tmp/) != nil else { return nil }
        return (id, origin, ending != ".json")
    }
}
