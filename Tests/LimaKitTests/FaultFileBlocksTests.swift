import Foundation
import Testing
@testable import LimaKit

/// Blocks of a power cut picked by where they are in a file (docs/28 chapter 10).
struct FaultFileBlocksTests {
    private typealias Lie = DiskFaultSpec.LieOnFlush
    private let blocks: [Int64] = [3072, 3073, 3074, 3075]

    private func spec(_ blocks: [Int64], first: Int64 = 0, seed: UInt32 = 43) throws -> DiskFaultSpec {
        try DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(1),
                          lieOnFlush: .init(keepPercent: 50, seed: seed, fileBlocks: .init(name: "target", first: first, blocks: blocks))).validated()
    }

    private func written(_ blocks: [Int64], mask: UInt8 = 255) -> [FaultCutEntry] { blocks.sorted().map { .init(block: $0, dirtyMask: mask) } }

    private func kept(_ spec: DiskFaultSpec, _ cached: [FaultCutEntry]) throws -> [Int64: Bool] {
        guard case .cut(let entries) = spec.decide(cached) else { throw DriverControl.Failure("called off") }
        return Dictionary(uniqueKeysWithValues: entries.map { ($0.block, $0.keep!) })
    }

    private func record(_ spec: DiskFaultSpec, _ cached: [FaultCutEntry]) -> FaultCutRecord {
        let result: FaultDiskCutResult?, entries: [FaultCutEntry], mismatch: FaultCutMismatch?
        switch spec.decide(cached) {
        case .cut(let decided):
            (entries, mismatch) = (decided, nil)
            result = .init(decided, algorithm: spec.cutAlgorithm, writeBack: decided.contains { $0.keep == true } ? .succeeded : .none, amountKnown: true)
        case .callOff(let cached, let difference): (entries, mismatch, result) = (cached, difference, nil)
        }
        return FaultCutRecord(driverVersion: "0.29.0", runID: "run", diskID: UUID(), capacitySectors: 1 << 21, date: Date(timeIntervalSince1970: 100),
                              scenario: nil, condition: .init(spec),
                              situation: .init(armedDirtyBytes: 0, pressureFlushes: 0, liedFlushes: 1, lastSyncedFlush: nil, badSectorRevision: 0),
                              entries: entries, result: result, mismatch: mismatch)
    }

    /// Computed outside Swift: sha256("hlf1/43/target/0") and so on. Seed 43 because there the old
    /// rule picks others among 3072–3075 (true, false, true, false).
    @Test func picksByThePlaceInTheFile() throws {
        for (seed, expected) in [(42, [true, true, false, true]), (43, [false, false, true, true]), (8, [false, true, true, false])] as [(UInt32, [Bool])] {
            let lie = Lie(keepPercent: 50, seed: seed)
            #expect((0...3).map { lie.keeps(fileBlock: $0, of: "target") } == expected, "seed \(seed)")
        }
        #expect(!Lie().keeps(fileBlock: 0, of: "target"))
        #expect(try spec(blocks).cutAlgorithm == "hlf1")
    }

    @Test func thePickFollowsTheFileAndLeavesTheOthersAlone() throws {
        #expect(try kept(spec(blocks), written(blocks)) == [3072: false, 3073: false, 3074: true, 3075: true])
        // Moved, and out of order on the disk.
        #expect(try kept(spec([9000, 100, 50, 7]), written([9000, 100, 50, 7])) == [9000: false, 100: false, 50: true, 7: true])
        // Part of the file.
        #expect(try kept(spec([500, 400], first: 2), written([500, 400])) == [500: true, 400: true])
        // The other blocks stay with the old rule, also when only partly written.
        let others = [FaultCutEntry(block: 3074, dirtyMask: 255), .init(block: 3075, dirtyMask: 1)]
        #expect(try kept(spec([3072, 3073]), written([3072, 3073]) + others) == [3072: false, 3073: false, 3074: true, 3075: false])
    }

    @Test func callsOffUnlessEveryBlockWasWrittenWhole() throws {
        func mismatch(_ cached: [FaultCutEntry]) throws -> FaultCutMismatch {
            guard case .callOff(let entries, let mismatch) = try spec(blocks).decide(cached) else { throw DriverControl.Failure("cut") }
            #expect(entries == cached)
            return mismatch
        }
        let missing = try mismatch(written([3072, 3074, 3075, 9000]))
        #expect((missing.missingBlocks, missing.changedBlocks, missing.missingSectors, missing.addedBlocks) == (1, 0, 8, 0))
        let partial = try mismatch([.init(block: 3072, dirtyMask: 0b101)] + written([3073, 3074, 3075]))
        #expect((partial.missingBlocks, partial.changedBlocks, partial.missingSectors) == (0, 1, 6))
        #expect(try mismatch([]).missingBlocks == 4)
    }

    @Test func checksTheRequest() throws {
        func decode(_ lie: String, more: String = "") throws -> DiskFaultSpec {
            try JSONDecoder().decode(DiskFaultSpec.self, from: Data(#"{"kind":"powerCut","afterFlushes":1,"lieOnFlush":\#(lie)\#(more)}"#.utf8)).validated()
        }
        let good = #"{"keepPercent":50,"seed":43,"fileBlocks":{"name":"target","first":0,"blocks":[3072,3073,3074,3075]}}"#
        let decoded = try decode(good)
        // The record comes with it.
        #expect(try decoded == spec(blocks) && decoded.recordCut == true)
        #expect(try JSONDecoder().decode(DiskFaultSpec.self, from: JSONEncoder().encode(decoded)) == decoded)
        #expect(throws: (any Error).self) { try decode(good, more: #","recordCut":false"#) }
        func file(_ name: String = "target", _ first: String = "0", _ blocks: String = "[1]", more: String = "") -> String {
            #"{"keepPercent":50,"seed":43,"fileBlocks":{"name":"\#(name)","first":\#(first),"blocks":\#(blocks)\#(more)}}"#
        }
        _ = try decode(file(String(repeating: "a", count: 64)))
        for json in [file(""), file("a/b"), file("名前"), file("a\\n"), file(String(repeating: "a", count: 65)), file("t", "-1"), file("t", "null"),
                     file("t", "9223372036854775807"), file("t", "0", "[]"), file("t", "0", "[1,1]"), file("t", "0", "[-1]"),
                     file("t", "0", "\(Array(0...1024))"), file(more: #","inode":1"#),
                     #"{"fileBlocks":{"name":"t","first":0,"blocks":[1]}}"#,
                     #"{"keepPercent":50,"seed":1,"fileBlocks":null}"#,
                     #"{"discardBlocks":[1],"keepOthers":true,"fileBlocks":{"name":"t","first":0,"blocks":[1]}}"#] {
            #expect(throws: (any Error).self, "\(json)") { try decode(json) }
        }
        #expect(throws: (any Error).self) { try spec([1 << 40]).checkBlocks(capacitySectors: 1 << 21) }
        // A last block of one sector can't be written whole.
        try spec([0]).checkBlocks(capacitySectors: 9)
        #expect(throws: (any Error).self) { try spec([1]).checkBlocks(capacitySectors: 9) }
        // Not in a scenario: from YAML, from MCP, or sent straight to the driver.
        let step = #"{"kind":"powerCut","afterFlushes":1,"lieOnFlush":\#(good)}"#
        #expect(throws: FaultScenario.Problem.self) { try FaultScenarioDraft.parse(yaml: "steps: [\(step)]", flushNegotiated: true) }
        let scenario = try JSONDecoder().decode(FaultScenario.self, from: Data(#"{"steps":[\#(step)]}"#.utf8))
        #expect(throws: FaultScenario.Problem.self) { try scenario.validated(flushNegotiated: true) }
        #expect(throws: FaultScenario.Problem.self) { try FaultScenarioDraft.parse(json: Data(#"{"steps":[\#(step)]}"#.utf8)) }
    }

    @Test func theRecordCanBeWorkedOutAgain() throws {
        let spec = try spec(blocks), encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        for cached in [written(blocks + [9000]), written([3072]), [.init(block: 3072, dirtyMask: 1)] + written([3073, 3074, 3075])] {
            let record = record(spec, cached), json = String(decoding: try encoder.encode(record), as: UTF8.self)
            #expect(try FaultCutStore.decode(Data(json.utf8)) == record)
            #expect(try record.condition.spec() == spec)
            for (from, to) in [("3072,3073,3074,3075", "3074,3073,3072,3075"), (#""name":"target""#, #""name":"other""#), (#""first":0"#, #""first":4"#),
                               (#""method":"fileBlocks""#, #""method":"percentage""#)] {
                #expect(json.contains(from))
                // A cut called off decided nothing that could disagree.
                if record.result == nil { continue }
                #expect(throws: (any Error).self, "\(from)") { try FaultCutStore.decode(Data(json.replacing(from, with: to).utf8)) }
            }
        }
        // It replays like any other record.
        let source = record(spec, written(blocks))
        #expect(source.replay(as: source.cutID).decide(written(blocks), replaying: source.entries) == .cut(source.entries))
    }

    /// 0.28.0 refuses unknown keys in `fault` and `lieOnFlush`, and takes `cutRecordVersion` 1 only.
    @Test func olderAppsReadTheStatusAndTheEvents() throws {
        let many = try spec((0..<20).map { 100 + $0 })
        var state = DiskFaultState(runID: "run")
        try state.arm(many, flushNegotiated: true, cache: .init(dirtyBytes: 0, pressureFlushes: 0), now: .now, date: .now)
        let status = state.status(cache: FaultDiskCache(), flushNegotiated: true, now: .now, date: .now)
        #expect(status.fileBlocksVersion == 1 && status.cutRecordVersion == 1)
        #expect(status.armedFault == many.summary)
        #expect(many.summary.method == .fileBlocks(50, seed: 43, name: "target", count: 20) && many.summary.liesOnFlush)
        for data in [try JSONEncoder().encode(status), try JSONEncoder().encode(try #require(state.lastEvent))] {
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect((object["fault"] as? [String: Any]).map { Set($0.keys) } == ["kind", "afterFlushes"])
            #expect((object["lieOnFlush"] as? [String: Any]).map { Set($0.keys) } == ["keepPercent", "seed"])
            let info = try #require(object["cutInfo"] as? [String: Any])
            #expect(info["fileBlockCount"] as? Int == 20 && ((info["fileBlocks"] as? [String: Any])?["blocks"] as? [Int])?.count == 8)
        }
    }
}
