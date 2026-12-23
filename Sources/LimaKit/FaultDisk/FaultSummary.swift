import Foundation

/// How a power cut chooses what to keep of the cache.
public enum FaultCutMethod: Equatable, Sendable {
    case discardAll
    case percentage(Int, seed: UInt32)
    /// As `percentage`, but `count` blocks are picked by where they are in the file `name`.
    case fileBlocks(Int, seed: UInt32, name: String, count: Int)
    /// The first few of `count` blocks.
    case discardBlocks([Int64], count: Int)
    case replay(source: UUID)
}

/// A fault in the few words a confirmation, the status and the event log share: they can't carry
/// a long list of blocks.
public struct FaultSummary: Equatable, Sendable {
    public static let blocksShown = 8

    /// Kind, trigger, duration and delay only.
    public let base: DiskFaultSpec
    public let liesOnFlush: Bool
    /// Nil unless `base` is a power cut.
    public let method: FaultCutMethod?
    public let recordsCut: Bool
    public let keepsImage: Bool

    /// From what the status or an event carries beside `fault`.
    init?(_ fault: DiskFaultSpec?, lieOnFlush: DiskFaultSpec.LieOnFlush?, cutInfo: FaultCutInfo?) {
        guard let fault else { return nil }
        base = fault
        recordsCut = cutInfo != nil
        keepsImage = cutInfo?.keepImage == true
        liesOnFlush = lieOnFlush != nil || cutInfo?.discardBlockCount != nil || cutInfo?.replay?.flush == .lie
        method = if fault.kind != .powerCut { nil }
            else if let replay = cutInfo?.replay { .replay(source: replay.source) }
            else if let count = cutInfo?.discardBlockCount { .discardBlocks(cutInfo?.discardBlocks ?? [], count: count) }
            else if let lieOnFlush, let file = cutInfo?.fileBlocks, let count = cutInfo?.fileBlockCount {
                .fileBlocks(lieOnFlush.keepPercent, seed: lieOnFlush.seed ?? 0, name: file.name, count: count)
            } else if let lieOnFlush, lieOnFlush.keepPercent > 0 { .percentage(lieOnFlush.keepPercent, seed: lieOnFlush.seed ?? 0) }
            else { .discardAll }
    }
}

extension DiskFaultSpec {
    public var summary: FaultSummary { FaultSummary(base, lieOnFlush: wireLie, cutInfo: cutInfo)! }

    /// `lieOnFlush` as older apps know it; the rest is in `cutInfo`. For `fileBlocks` they still
    /// learn the percentage and the seed.
    var wireLie: LieOnFlush? {
        lieOnFlush.flatMap { $0.discardBlocks == nil ? LieOnFlush(keepPercent: $0.keepPercent, seed: $0.seed) : nil }
    }

    /// What goes beside `base` for a recorded cut.
    public var cutInfo: FaultCutInfo? {
        guard recordCut == true else { return nil }
        var info = FaultCutInfo()
        info.replay = replayCut
        info.keepImage = keepImage
        if let blocks = lieOnFlush?.discardBlocks {
            info.discardBlocks = Array(blocks.prefix(FaultSummary.blocksShown))
            info.discardBlockCount = blocks.count
        }
        if let file = lieOnFlush?.fileBlocks {
            info.fileBlocks = .init(name: file.name, first: file.first, blocks: Array(file.blocks.prefix(FaultSummary.blocksShown)))
            info.fileBlockCount = file.blocks.count
        }
        return info
    }
}

/// How the cached sectors differed from those a cut asked for. Never guest data.
public struct FaultCutMismatch: Codable, Equatable, Sendable {
    /// Asked for and not cached, cached and not asked for, and cached with other sectors.
    public var missingBlocks = 0
    public var addedBlocks = 0
    public var changedBlocks = 0
    public var missingSectors = 0
    public var addedSectors = 0

    public init() {}

    /// Whether a replay of a record that isn't here could have differed like this from `cached`.
    func isPossible(with cached: [FaultCutEntry]) -> Bool {
        let most = FaultCutRecord.maxEntries, perBlock = FaultCutEntry.sectorsPerBlock
        // First the ranges, so nothing below overflows.
        guard [missingBlocks, addedBlocks, changedBlocks].allSatisfy({ (0...most).contains($0) }),
              [missingSectors, addedSectors].allSatisfy({ (0...most * perBlock).contains($0) }) else { return false }
        // The record had at least one block; what it had in a block cached now fits in the sectors not written.
        let written = cached.reduce(0) { $0 + $1.sectors }
        return addedBlocks + changedBlocks <= cached.count && (1...most).contains(cached.count - addedBlocks + missingBlocks)
            && addedSectors <= written && missingSectors <= missingBlocks * perBlock + cached.count * perBlock - written
            && (missingBlocks...(missingBlocks + changedBlocks) * perBlock).contains(missingSectors)
            && (addedBlocks...(addedBlocks + changedBlocks) * perBlock).contains(addedSectors)
            && missingSectors + addedSectors >= max(1, missingBlocks + addedBlocks + changedBlocks)
    }
}

extension FaultCutMismatch: CustomStringConvertible {
    public var description: String {
        "the power cut was called off: \(missingBlocks) blocks not written, \(addedBlocks) more written, \(changedBlocks) with other sectors "
            + "(\(missingSectors) sectors missing, \(addedSectors) added)"
    }
}

/// What a power cut does with the cache once its trigger is met.
public enum FaultCutDecision: Equatable, Sendable {
    case cut([FaultCutEntry])
    /// The cached sectors, undecided.
    case callOff([FaultCutEntry], FaultCutMismatch)
}

extension DiskFaultSpec {
    /// Names how the blocks to keep were chosen, in the cut's result.
    public var cutAlgorithm: String {
        if replayCut != nil { return "replay" }
        guard let lieOnFlush else { return "all" }
        if lieOnFlush.fileBlocks != nil { return LieOnFlush.fileAlgorithm }
        return lieOnFlush.discardBlocks == nil ? LieOnFlush.algorithm : "listed"
    }

    /// `cached` in block order without decisions; `source` is the record of `replayCut`.
    public func decide(_ cached: [FaultCutEntry], replaying source: [FaultCutEntry] = []) -> FaultCutDecision {
        if replayCut != nil {
            let difference = FaultCutComparison(source, cached)
            return difference.sameSectors ? .cut(source) : .callOff(cached, difference.mismatch)
        }
        if let lieOnFlush, let file = lieOnFlush.fileBlocks { return Self.decide(cached, lieOnFlush, file) }
        guard let blocks = lieOnFlush?.discardBlocks else {
            return .cut(cached.map { $0.deciding(lieOnFlush?.keeps(block: $0.block) ?? false) })
        }
        let named = Set(blocks)
        let missing = named.subtracting(cached.map(\.block))
        guard missing.isEmpty else {
            var mismatch = FaultCutMismatch()
            mismatch.missingBlocks = missing.count
            return .callOff(cached, mismatch)
        }
        return .cut(cached.map { $0.deciding(!named.contains($0.block)) })
    }

    /// Called off unless every block of the file was written whole: otherwise the file has moved
    /// since it was looked up, or the writes were not those meant.
    private static func decide(_ cached: [FaultCutEntry], _ lie: LieOnFlush, _ file: LieOnFlush.FileBlocks) -> FaultCutDecision {
        let positions = Dictionary(uniqueKeysWithValues: zip(file.blocks, file.first...))
        let partial = cached.filter { positions[$0.block] != nil && $0.dirtyMask != .max }
        var mismatch = FaultCutMismatch()
        mismatch.missingBlocks = positions.count - cached.count { positions[$0.block] != nil }
        mismatch.changedBlocks = partial.count
        mismatch.missingSectors = mismatch.missingBlocks * FaultCutEntry.sectorsPerBlock
            + partial.reduce(0) { $0 + FaultCutEntry.sectorsPerBlock - $1.sectors }
        guard mismatch == FaultCutMismatch() else { return .callOff(cached, mismatch) }
        return .cut(cached.map { entry in
            entry.deciding(positions[entry.block].map { lie.keeps(fileBlock: $0, of: file.name) } ?? lie.keeps(block: entry.block))
        })
    }

    /// Before a byte offset is made of any block number.
    public func checkBlocks(capacitySectors: UInt64) throws {
        let perBlock = UInt64(FaultCutEntry.sectorsPerBlock)
        // A short last block can be named to be dropped, but never written whole as `fileBlocks` asks.
        let short = lieOnFlush?.fileBlocks == nil && capacitySectors % perBlock != 0
        let blocks = capacitySectors / perBlock + (short ? 1 : 0)
        if let outside = lieOnFlush?.namedBlocks?.first(where: { $0 < 0 || UInt64($0) >= blocks }) {
            throw DriverControl.Failure("block \(outside) is outside the disk (\(blocks) blocks)")
        }
    }

    /// Whether `source` can be replayed by this fault on this disk.
    public func checkReplay(_ source: FaultCutStore.Loaded, diskID: UUID, capacitySectors: UInt64) throws {
        let record = source.record
        func check(_ condition: Bool, _ problem: FaultReplayProblem) throws { if !condition { throw problem } }
        try check(record.result != nil, .calledOff)
        try check(record.result?.persistedBytes != nil, .amountUnknown)
        try check(!record.entries.isEmpty, .empty)
        try check(record.condition.trigger == trigger, .otherTrigger)
        try check(record.condition.flush == replayCut?.flush, .otherFlush)
        try check(record.capacitySectors == capacitySectors, .otherCapacity)
        // Block numbers of another disk mean other data: only when someone imported it here.
        try check(record.diskID == diskID || source.origin == .imported, .otherDisk)
    }
}

extension FaultCutRecord {
    /// The fault that replays this record, kept as `id`.
    public func replay(as id: UUID, keepImage: Bool = false) -> DiskFaultSpec {
        DiskFaultSpec(kind: .powerCut, trigger: condition.trigger, recordCut: true, replayCut: .init(source: id, flush: condition.flush),
                      keepImage: keepImage ? true : nil)
    }
}

/// Why a record can't be replayed.
public enum FaultReplayProblem: Error, Equatable, CustomStringConvertible {
    case calledOff, amountUnknown, empty, otherTrigger, otherFlush, otherCapacity, otherDisk

    public var description: String {
        let reason = switch self {
        case .calledOff: "its power cut was called off"
        case .amountUnknown: "what it saved is unknown"
        case .empty: "it has no cached writes"
        case .otherTrigger: "its trigger is different"
        case .otherFlush: "its flush handling is different"
        case .otherCapacity: "its disk has another capacity"
        case .otherDisk: "it is of another disk; export and import it first"
        }
        return "can't replay this record: " + reason
    }
}
