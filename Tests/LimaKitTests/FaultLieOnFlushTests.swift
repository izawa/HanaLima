import Foundation
import Testing
@testable import LimaKit

/// The flush-lying power cut (docs/27 chapter 13), stage 8A: lie, then drop everything at the cut.
struct FaultLieOnFlushTests {
    private let now = ContinuousClock.now
    private let date = Date(timeIntervalSince1970: 100)
    private let lie = DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(2), lieOnFlush: .init())

    private func decode(_ json: String) throws -> DiskFaultSpec {
        try JSONDecoder().decode(DiskFaultSpec.self, from: Data(json.utf8)).validated()
    }

    @Test func checksTheSpec() throws {
        #expect(try decode(#"{"kind":"powerCut","afterWrites":3,"lieOnFlush":{}}"#).lieOnFlush == .init())
        #expect(try decode(#"{"kind":"powerCut","afterWrites":3,"lieOnFlush":{"keepPercent":99,"seed":4294967295}}"#)
            .lieOnFlush == .init(keepPercent: 99, seed: .max))
        let refused = [
            #"{"kind":"powerCut","lieOnFlush":{}}"#,  // fires at once: no time to lie
            #"{"kind":"hold","afterWrites":1,"lieOnFlush":{}}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":null}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":{"keep":1}}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":{"keepPercent":null}}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":{"seed":1}}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":{"keepPercent":100,"seed":1}}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":{"keepPercent":50}}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":{"keepPercent":50,"seed":-1}}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":{"keepPercent":50,"seed":4294967296}}"#,
        ]
        for json in refused {
            #expect(throws: (any Error).self, "\(json)") { try decode(json) }
        }
    }

    @Test func liesFromArmUntilTheCutAndCountsTheLies() throws {
        var state = DiskFaultState(runID: "run")
        func flush(lied: Bool) -> DiskFaultState.Decision {
            #expect(state.decide(.flush, now: now, date: date) == .process)
            #expect(state.liesOnFlush == lied)
            return state.complete(.flush, success: true, lied: lied, synced: !lied, now: now, date: date)
        }
        _ = flush(lied: false)
        #expect(state.counts.lastSyncedFlush == 1)
        try state.arm(lie, flushNegotiated: true, cache: .init(dirtyBytes: 512, pressureFlushes: 3), now: now, date: date)
        #expect(flush(lied: true) == .process)
        #expect(state.counts.liedFlushes == 1)
        #expect(state.counts.lastSyncedFlush == 1)
        #expect(state.counts.lastSuccessfulFlush == 2)
        // The lie counts toward afterFlushes; the second one cuts.
        #expect(flush(lied: true) == .checkCut)
        state.commitCut(now: now, date: date)
        state.recordPowerCut(droppedBytes: 4096, pressureFlushes: 3, date: date)
        let cut = try #require(state.takeEvents().last)
        #expect(cut.kind == .powerCut)
        #expect(cut.counts.liedFlushes == 2)
        #expect(cut.armedCache == .init(dirtyBytes: 512, pressureFlushes: 3))
        #expect(cut.armedFault == lie.summary)
    }

    @Test func clearingStopsTheLieAndKeepsTheWarningUntilAWriteBack() throws {
        var state = DiskFaultState(runID: "run")
        var cache = FaultDiskCache()
        try state.arm(DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(5), lieOnFlush: .init()), flushNegotiated: true,
                      cache: .init(dirtyBytes: 0, pressureFlushes: 0), now: now, date: date)
        try cache.write(Data(count: 512), offset: 0, writer: NullWriter())
        _ = state.decide(.flush, now: now, date: date)
        state.noteUnsavedLie()  // the device does this when the cache isn't empty
        state.complete(.flush, success: true, lied: true, now: now, date: date)
        state.clear(now: now, date: date)
        #expect(!state.liesOnFlush)
        #expect(state.status(cache: cache, flushNegotiated: true, now: now, date: date).liedSinceSync == true)
        state.noteWriteBack()
        #expect(state.status(cache: cache, flushNegotiated: true, now: now, date: date).liedSinceSync == false)
    }

    @Test func aSyncWithALostReplyStillCountsAndALieAtTheDeadlineIsInTheExpiry() throws {
        var state = DiskFaultState(runID: "run")
        try state.arm(DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(5), lieOnFlush: .init()), flushNegotiated: true,
                      cache: .init(dirtyBytes: 0, pressureFlushes: 0), now: now, date: date)
        _ = state.decide(.flush, now: now, date: date)
        state.noteUnsavedLie()
        state.complete(.flush, success: true, lied: true, now: now, date: date)
        // Written back, but the reply to the guest failed: synced, not a successful flush.
        _ = state.decide(.flush, now: now, date: date)
        state.complete(.flush, success: false, synced: true, now: now, date: date)
        #expect(state.counts.lastSyncedFlush == 2)
        #expect(state.counts.successfulFlushes == 1)
        #expect(!state.liedSinceSync)
        // A lie decided before the deadline and completed after it is in the expiry, and fires nothing.
        _ = state.decide(.flush, now: now, date: date)
        #expect(state.complete(.flush, success: true, lied: true, now: now + .seconds(1800), date: date) == .process)
        let expired = try #require(state.takeEvents().last)
        #expect(expired.kind == .expired)
        #expect(expired.counts.liedFlushes == 2)
    }

    /// An app that predates the key reads `fault` with a decoder that refuses unknown keys.
    @Test func statusAndEventsKeepTheLieBesideTheFault() throws {
        var state = DiskFaultState(runID: "run")
        try state.arm(lie, flushNegotiated: true, cache: .init(dirtyBytes: 0, pressureFlushes: 0), now: now, date: date)
        let status = state.status(cache: FaultDiskCache(), flushNegotiated: true, now: now, date: date)
        #expect(status.lieOnFlushVersion == 1)
        #expect(status.armedFault == lie.summary)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        for data in [try encoder.encode(status), try encoder.encode(try #require(state.lastEvent))] {
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let fault = try JSONSerialization.data(withJSONObject: try #require(object["fault"]))
            #expect(try JSONDecoder().decode(DiskFaultSpec.self, from: fault) == lie.base)
            #expect(object["lieOnFlush"] != nil)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(FaultDiskStatus.self, from: try encoder.encode(status)).armedFault == lie.summary)
    }

    @Test func scenarioYAML() throws {
        let draft = try FaultScenarioDraft.parse(yaml: """
        steps:
          - waitSeconds: 1
          - kind: powerCut
            afterFlushes: 3
            lieOnFlush: {}
        """, flushNegotiated: true)
        #expect(draft.powerCut?.liesOnFlush == true)
        for yaml in ["steps:\n  - {kind: powerCut, afterFlushes: 1, lieOnFlush: {keep: 1}}",
                     "steps:\n  - {kind: powerCut, afterFlushes: 1, lieOnFlush: {seed: 1}}",
                     "steps:\n  - {kind: powerCut, lieOnFlush: {}}",
                     "steps:\n  - {kind: hold, afterFlushes: 1, lieOnFlush: {}}"] {
            #expect(throws: FaultScenario.Problem.self, "\(yaml)") { try FaultScenarioDraft.parse(yaml: yaml, flushNegotiated: true) }
        }
    }
}

/// Stage 8B: the blocks a lying cut keeps.
struct FaultDiskCutTests {
    /// Fixed, not computed with the same function: a wrong rule must fail here (docs/27 chapter 13).
    @Test func picksTheBlocksInTheTable() {
        let table: [(seed: UInt32, kept: [Bool])] = [(42, [true, true, false, true]), (43, [true, false, true, false])]
        for (seed, kept) in table {
            let lie = DiskFaultSpec.LieOnFlush(keepPercent: 50, seed: seed)
            #expect((3072...3075).map { lie.keeps(block: Int64($0)) } == kept, "seed \(seed)")
        }
        #expect(!DiskFaultSpec.LieOnFlush().keeps(block: 3072))
        // 100 × h < p × 2^32: h for block 3074 with seed 42 is 0x84aac182, kept from 52 %.
        #expect(!DiskFaultSpec.LieOnFlush(keepPercent: 51, seed: 42).keeps(block: 3074))
        #expect(DiskFaultSpec.LieOnFlush(keepPercent: 52, seed: 42).keeps(block: 3074))
    }

    private func block(_ n: Int64, _ byte: UInt8) -> (Data, Int64) { (Data(repeating: byte, count: 4096), n * 4096) }

    @Test func theOrderOfWritesAndOtherBlocksDontChangeThePick() throws {
        let lie = DiskFaultSpec.LieOnFlush(keepPercent: 50, seed: 42)
        func cut(_ writes: [(Data, Int64)]) throws -> (FaultDiskCutResult, MemoryWriter) {
            var cache = FaultDiskCache()
            let writer = MemoryWriter()
            for (data, offset) in writes { try cache.write(data, offset: offset, writer: writer) }
            let (result, error) = cache.cut(lie, to: writer)
            #expect(error == nil)
            #expect(cache.dirtyBytes == 0)
            return (result, writer)
        }
        let forward = (3072...3075).map { block(Int64($0), UInt8($0 - 3071)) }
        let (a, written) = try cut(forward)
        let (b, _) = try cut(forward.reversed())
        #expect(a == b)
        #expect(written.writes.map(\.offset) == [3072, 3073, 3075].map { Int64($0) * 4096 })
        #expect(written.syncs == 1)
        #expect((a.candidateBlocks, a.candidateBytes, a.selectedBlocks, a.selectedBytes) == (4, 16384, 3, 12288))
        #expect((a.writeBack, a.persistedBytes, a.droppedBytes) == (.succeeded, 12288, 4096))
        #expect(String(decoding: try JSONEncoder().encode(a), as: UTF8.self).contains(#""persistedBytes":12288"#))
        // A write elsewhere changes the candidates, not the pick among these four.
        let (c, more) = try cut(forward + [block(9000, 9)])
        #expect(c.candidateDigest != a.candidateDigest)
        #expect(more.writes.map(\.offset).filter { $0 < 9000 * 4096 } == written.writes.map(\.offset))
    }

    @Test func writesBackOnlyTheSectorsTheGuestWrote() throws {
        var cache = FaultDiskCache()
        let writer = MemoryWriter()
        // Sectors 2 and 5 of block 3072, which seed 42 keeps.
        for sector in [2, 5] { try cache.write(Data(repeating: 7, count: 512), offset: 3072 * 4096 + Int64(sector) * 512, writer: writer) }
        let (result, _) = cache.cut(.init(keepPercent: 50, seed: 42), to: writer)
        #expect(writer.writes.map(\.offset) == [2, 5].map { 3072 * 4096 + Int64($0) * 512 })
        #expect(writer.writes.allSatisfy { $0.count == 512 })
        #expect(result.selectedBytes == 1024)
    }

    /// A write-back that failed before the cut may have put any cached sector in the file.
    @Test func anEarlierFailedWriteBackLeavesTheAmountUnknown() throws {
        var cache = FaultDiskCache()
        for n in 3072...3073 { try cache.write(Data(count: 4096), offset: Int64(n) * 4096, writer: MemoryWriter()) }
        #expect(throws: (any Error).self) { try cache.flush(to: FailingWriter(point: .sync)) }
        #expect(cache.writeBackFailed)
        let (result, error) = cache.cut(.init(keepPercent: 50, seed: 42), to: MemoryWriter())
        #expect(error == nil && result.writeBack == .succeeded)
        #expect(result.persistedBytes == nil && result.droppedBytes == nil)
        #expect(!cache.writeBackFailed)
        // The same for a cut that drops everything.
        try cache.write(Data(count: 4096), offset: 0, writer: MemoryWriter())
        #expect(throws: (any Error).self) { try cache.flush(to: FailingWriter(point: .write)) }
        #expect(cache.drop() == nil)
        // A later successful write-back settles it.
        try cache.write(Data(count: 4096), offset: 0, writer: MemoryWriter())
        #expect(throws: (any Error).self) { try cache.flush(to: FailingWriter(point: .write)) }
        try cache.flush(to: MemoryWriter())
        #expect(!cache.writeBackFailed)
        // A failed sync of an empty cache puts nothing in doubt.
        #expect(throws: (any Error).self) { try cache.flush(to: FailingWriter(point: .sync)) }
        #expect(!cache.writeBackFailed)
        try cache.write(Data(count: 4096), offset: 0, writer: MemoryWriter())
        #expect(cache.drop() == 4096)
    }

    @Test func nothingPickedLeavesTheFileAlone() throws {
        var cache = FaultDiskCache()
        let writer = MemoryWriter()
        try cache.write(Data(count: 4096), offset: 3074 * 4096, writer: writer)  // seed 42 drops 3074
        for lie in [DiskFaultSpec.LieOnFlush(), .init(keepPercent: 50, seed: 42)] {
            try cache.write(Data(count: 4096), offset: 3074 * 4096, writer: writer)
            let (result, _) = cache.cut(lie, to: writer)
            #expect((result.writeBack, result.persistedBytes, result.droppedBytes) == (.none, 0, 4096))
        }
        #expect(writer.writes.isEmpty && writer.syncs == 0)
    }

    @Test func aFailedWriteBackStopsAndLeavesTheAmountUnknown() throws {
        for failAt in [FailingWriter.Point.write, .sync] {
            var cache = FaultDiskCache()
            let writer = FailingWriter(point: failAt)
            for n in 3072...3075 { try cache.write(Data(count: 4096), offset: Int64(n) * 4096, writer: writer) }
            let (result, error) = cache.cut(.init(keepPercent: 50, seed: 42), to: writer)
            #expect(error != nil)
            #expect(result.writeBack == .failed)
            #expect(result.persistedBytes == nil && result.droppedBytes == nil)
            #expect(!String(decoding: try JSONEncoder().encode(result), as: UTF8.self).contains("persistedBytes"))
            #expect(writer.writes == (failAt == .write ? 0 : 3))
            #expect(cache.dirtyBytes == 0)
        }
    }
}

private final class MemoryWriter: FaultDiskWriter {
    var writes: [(offset: Int64, count: Int)] = []
    var syncs = 0
    func write(_ data: Data, offset: Int64) throws { writes.append((offset, data.count)) }
    func sync() throws { syncs += 1 }
}

private final class FailingWriter: FaultDiskWriter {
    enum Point { case write, sync }
    struct Failure: Error {}
    let point: Point
    var writes = 0
    init(point: Point) { self.point = point }
    func write(_ data: Data, offset: Int64) throws {
        if point == .write { throw Failure() }
        writes += 1
    }
    func sync() throws { throw Failure() }
}

private struct NullWriter: FaultDiskWriter {
    func write(_ data: Data, offset: Int64) throws {}
    func sync() throws {}
}

extension FaultDiskCache {
    /// The cut as the driver does it, for a lying power cut.
    mutating func cut(_ lie: DiskFaultSpec.LieOnFlush, to writer: any FaultDiskWriter) -> (FaultDiskCutResult, (any Error)?) {
        cut(entries.map { $0.deciding(lie.keeps(block: $0.block)) }, to: writer)
    }
}
