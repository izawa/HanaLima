import Foundation
import Testing
@testable import LimaKit

/// Per-block records of a power cut (docs/28 stage 1A).
struct FaultCutRecordTests {
    private let lie = DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(1), lieOnFlush: .init(keepPercent: 50, seed: 42), recordCut: true)
    private let disk = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!

    private func record(_ entries: [FaultCutEntry], _ spec: DiskFaultSpec? = nil, capacity: UInt64 = 1 << 21,
                        writeBack: FaultDiskCutResult.WriteBack? = nil, amountKnown: Bool = true) -> FaultCutRecord {
        let spec = spec ?? lie
        return FaultCutRecord(driverVersion: "0.28.0", runID: "run", diskID: disk, capacitySectors: capacity,
                              date: Date(timeIntervalSince1970: 100), scenario: nil, condition: .init(spec),
                              situation: .init(armedDirtyBytes: 0, pressureFlushes: 0, liedFlushes: 1, lastSyncedFlush: nil, badSectorRevision: 0),
                              entries: entries, result: FaultDiskCutResult(entries, algorithm: spec.cutAlgorithm,
                                  writeBack: writeBack ?? (entries.contains { $0.keep == true } ? .succeeded : .none), amountKnown: amountKnown))
    }

    private let four = [true, true, false, true].enumerated().map { FaultCutEntry(block: 3072 + Int64($0), dirtyMask: 255, keep: $1) }

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "fault-cut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Computed outside Swift, so records from before and after the split of the cut compare.
    @Test func theDigestsStayAsTheyWere() {
        #expect(FaultDiskCutResult.digest(four) == "ce8345011b62b1f41a7d0f62167a7a3bc9179a45191be03a6cd71dcd892c8a76")
        #expect(FaultDiskCutResult.digest(four.filter { $0.keep == true }) == "e237113af6c298487f9119d215771c52e46d6c0fcc6305bd94a4667b52e9395a")
        #expect(FaultDiskCutResult.digest([four[0], four[2]]) == "903dbb6f484ae98312576bedf498331f65d162faa8327dc4751b8cd4efb0b0f5")
        #expect(FaultDiskCutResult.digest([.init(block: 3072, dirtyMask: 36)]) == "26a9b64e31622e0893d4c928faa106ab9cc4f9e6b1604b0a99428aba782fe817")
    }

    @Test func theEntriesAreTheWrittenSectorsInBlockOrder() throws {
        var cache = FaultDiskCache()
        for block in [3074, 3072] as [Int64] { try cache.write(Data(count: 4096), offset: block * 4096, writer: NoWriter()) }
        for sector in [2, 5] as [Int64] { try cache.write(Data(count: 512), offset: 3073 * 4096 + sector * 512, writer: NoWriter()) }
        #expect(cache.entries == [.init(block: 3072, dirtyMask: 255), .init(block: 3073, dirtyMask: 36), .init(block: 3074, dirtyMask: 255)])
        // A plain cut: nothing kept, nothing touched.
        let (result, error) = cache.cut(cache.entries.map { $0.deciding(false) }, algorithm: "all", to: NoWriter())
        #expect(error == nil)
        #expect((result.writeBack, result.persistedBytes, result.droppedBytes, result.algorithm) == (.none, 0, 9216, "all"))
        #expect(cache.dirtyBytes == 0)
        #expect(cache.entries.isEmpty)
    }

    @Test func savesOnceAndReadsBackWithItsHash() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FaultCutStore.checkRoom(instanceDir: dir)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        let saved = record(four)
        let hash = try FaultCutStore.save(saved, instanceDir: dir)
        let loaded = try FaultCutStore.load(instanceDir: dir, id: saved.cutID)
        #expect(loaded.record == saved && loaded.sha256 == hash)
        #expect(throws: (any Error).self) { try FaultCutStore.save(saved, instanceDir: dir) }
        let url = FaultCutStore.url(instanceDir: dir, id: saved.cutID)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == [url.lastPathComponent])
        // Under another ID, through a link, or with a second link.
        let other = UUID()
        try FileManager.default.copyItem(at: url, to: FaultCutStore.url(instanceDir: dir, id: other))
        #expect(throws: (any Error).self) { try FaultCutStore.load(instanceDir: dir, id: other) }
        let link = UUID()
        try FileManager.default.createSymbolicLink(at: FaultCutStore.url(instanceDir: dir, id: link), withDestinationURL: url)
        #expect(throws: (any Error).self) { try FaultCutStore.load(instanceDir: dir, id: link) }
        try FileManager.default.linkItem(at: url, to: dir.appending(path: "second"))
        #expect(throws: (any Error).self) { try FaultCutStore.load(instanceDir: dir, id: saved.cutID) }
    }

    @Test func theLargestRecordFits() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let last = Int64.max / 4096 - Int64(FaultCutRecord.maxEntries)
        let entries = (0..<Int64(FaultCutRecord.maxEntries)).map { FaultCutEntry(block: last + $0, dirtyMask: 255, keep: false) }
        let saved = record(entries, DiskFaultSpec(kind: .powerCut, recordCut: true), capacity: UInt64(Int64.max) / 512)
        _ = try FaultCutStore.save(saved, instanceDir: dir)
        #expect(try FaultCutStore.load(instanceDir: dir, id: saved.cutID).record.entries.count == 16_384)
    }

    @Test func refusesARecordThatDisagreesWithItself() throws {
        for good in [record(four), record([]), record(four, writeBack: .failed), record(four, amountKnown: false),
                     // A disk of one sector and a last block that is only partly on the disk.
                     record([.init(block: 0, dirtyMask: 1, keep: false)], DiskFaultSpec(kind: .powerCut, recordCut: true), capacity: 1),
                     record([.init(block: 1, dirtyMask: 0b111, keep: false)], DiskFaultSpec(kind: .powerCut, recordCut: true), capacity: 11)] {
            try good.validate()
        }
        let bad = [
            record([four[1], four[0]]), record([four[0], four[0]]),
            record([.init(block: 1, dirtyMask: 0, keep: false)]),
            record([.init(block: 1, dirtyMask: 1)]),
            record([.init(block: -1, dirtyMask: 1, keep: false)]),
            record([.init(block: .max, dirtyMask: 255, keep: false)]),
            record([.init(block: 1, dirtyMask: 0b1000, keep: false)], DiskFaultSpec(kind: .powerCut, recordCut: true), capacity: 11),
            record(four, capacity: 0), record(four, writeBack: FaultDiskCutResult.WriteBack.none),
            // A normal cut keeps nothing.
            record(four, DiskFaultSpec(kind: .powerCut, recordCut: true)),
            // The decisions don't follow from the selection.
            record(four, DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(1), lieOnFlush: .init(), recordCut: true)),
            record(four, DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(1), lieOnFlush: .init(keepPercent: 50, seed: 43), recordCut: true)),
            record(four, DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(1), lieOnFlush: .init(discardBlocks: [3073]), recordCut: true)),
            record(four, DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(1), lieOnFlush: .init(keepPercent: 100, seed: 1), recordCut: true)),
        ]
        for (index, record) in bad.enumerated() {
            #expect(throws: (any Error).self, "\(index)") { try record.validate() }
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(record(four)), as: UTF8.self)
        _ = try FaultCutStore.decode(Data(json.utf8))
        for (from, to) in [(#""formatVersion":1"#, #""formatVersion":2"#), (#""candidateBytes":16384"#, #""candidateBytes":1"#),
                           (#""droppedBytes":4096"#, #""droppedBytes":0"#), ("ce8345", "ce8346"), (#""persistedBytes":12288"#, #""persistedBytes":4096"#),
                           (#""sectorSize":512"#, #""sectorSize":4096"#), (#""dirtyMask":255"#, #""dirtyMask":256"#),
                           (#""seed":42"#, #""seed":43"#), (#","seed":42"#, ""), (#""keepPercent":50"#, #""keepPercent":150"#)] {
            #expect(json.contains(from))
            #expect(throws: (any Error).self, "\(from)") { try FaultCutStore.decode(Data(json.replacing(from, with: to).utf8)) }
        }
    }

    @Test func refusesACalledOffRecordThatDisagreesWithItself() throws {
        func calledOff(_ spec: DiskFaultSpec, _ change: (inout FaultCutMismatch) -> Void) -> FaultCutRecord {
            var mismatch = FaultCutMismatch()
            change(&mismatch)
            return FaultCutRecord(driverVersion: "0.28.0", runID: "run", diskID: disk, capacitySectors: 1 << 21, date: Date(timeIntervalSince1970: 100),
                                  scenario: nil, condition: .init(spec),
                                  situation: .init(armedDirtyBytes: 0, pressureFlushes: 0, liedFlushes: 1, lastSyncedFlush: nil, badSectorRevision: 0),
                                  sourceSituation: spec.replayCut.map { _ in .init(armedDirtyBytes: 0, pressureFlushes: 0, liedFlushes: 1, lastSyncedFlush: nil, badSectorRevision: 0) },
                                  entries: [.init(block: 3072, dirtyMask: 255)], result: nil, mismatch: mismatch)
        }
        func named(_ blocks: [Int64]) -> DiskFaultSpec { .init(kind: .powerCut, trigger: .afterFlushes(1), lieOnFlush: .init(discardBlocks: blocks), recordCut: true) }
        let replay = DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(1), recordCut: true, replayCut: .init(source: disk, flush: .lie))
        try calledOff(named([1, 3072])) { $0.missingBlocks = 1 }.validate()
        try calledOff(replay) { $0.missingBlocks = 1; $0.missingSectors = 8 }.validate()
        try calledOff(replay) { $0.changedBlocks = 1; $0.addedSectors = 3 }.validate()
        for bad in [calledOff(named([1, 3072])) { $0.missingBlocks = 2 }, calledOff(named([3072])) { $0.missingBlocks = 1 },
                    calledOff(named([1 << 40])) { $0.missingBlocks = 1 }, calledOff(lie) { $0.missingBlocks = 1 },
                    calledOff(replay) { _ in }, calledOff(replay) { $0.missingSectors = .max; $0.addedSectors = 1; $0.changedBlocks = 1 },
                    calledOff(replay) { $0.missingBlocks = 1; $0.addedSectors = 1 },
                    calledOff(replay) { $0.changedBlocks = 1; $0.missingSectors = 1 }, calledOff(replay) { $0.addedBlocks = 1; $0.addedSectors = 8 },
                    calledOff(replay) { $0.addedBlocks = 2; $0.addedSectors = 16 }, calledOff(replay) { $0.missingBlocks = -1; $0.missingSectors = 8 }] {
            #expect(throws: (any Error).self) { try bad.validate() }
        }
    }

    @Test func recordCutIsForPowerCutsOnlyAndStaysBesideTheFault() throws {
        func decode(_ json: String) throws -> DiskFaultSpec { try JSONDecoder().decode(DiskFaultSpec.self, from: Data(json.utf8)).validated() }
        #expect(try decode(#"{"kind":"powerCut","recordCut":true}"#).recordCut == true)
        #expect(try decode(#"{"kind":"powerCut","recordCut":false}"#) == DiskFaultSpec(kind: .powerCut))
        for json in [#"{"kind":"hold","recordCut":true}"#, #"{"kind":"hold","recordCut":false}"#,
                     #"{"kind":"powerCut","recordCut":null}"#, #"{"kind":"powerCut","recordCut":1}"#] {
            #expect(throws: (any Error).self, "\(json)") { try decode(json) }
        }
        let draft = try FaultScenarioDraft.parse(yaml: "steps:\n  - {kind: powerCut, afterFlushes: 1, recordCut: true}", flushNegotiated: true)
        #expect(draft.powerCut?.recordCut == true && draft.powerCut?.liesOnFlush == false)

        var state = DiskFaultState(runID: "run")
        try state.arm(lie, flushNegotiated: true, cache: .init(dirtyBytes: 512, pressureFlushes: 0), now: .now, date: .now)
        let status = state.status(cache: FaultDiskCache(), flushNegotiated: true, now: .now, date: .now)
        #expect(status.cutRecordVersion == 1 && status.armedFault == lie.summary)
        #expect(status.fault == lie.base && status.fault?.recordCut == nil)
        #expect(state.lastEvent?.armedFault == lie.summary)
    }

    @Test func theCutsEventNamesTheRecord() throws {
        var state = DiskFaultState(runID: "run")
        #expect(try state.arm(DiskFaultSpec(kind: .powerCut, recordCut: true), flushNegotiated: true, now: .now, date: .now) == .checkCut)
        state.commitCut(now: .now, date: .now)
        var info = FaultCutInfo()
        info.recordID = UUID()
        info.sha256 = "00"
        state.recordPowerCut(droppedBytes: 0, pressureFlushes: 0, cutInfo: info, date: .now)
        #expect(state.lastEvent?.cutInfo == info)
        #expect(state.lastEvent?.armedFault?.recordsCut == true)
        // After the cut the status says what became of the record.
        #expect(state.status(cache: FaultDiskCache(), flushNegotiated: true, now: .now, date: .now).cutInfo == info)
    }

    @Test func aCopiedVMKeepsNoRecords() async throws {
        let dir = try folder(), outside = try folder()
        defer { for url in [dir, outside] { try? FileManager.default.removeItem(at: url) } }
        let id = UUID().uuidString.lowercased()
        let target = outside.appending(path: "original.json")
        try Data("{}".utf8).write(to: target)
        for name in ["hanalima-fault-cut-\(id).json", "hanalima-fault-cut-\(id).json.0123abcd.tmp", "hanalima-fault-import-\(id).json", "hanalima-fault-\(id).raw",
                     "hanalima-fault-cut-notes.json"] {
            try Data("{}".utf8).write(to: dir.appending(path: name))
        }
        try FileManager.default.createSymbolicLink(at: FaultCutStore.url(instanceDir: dir, id: UUID()), withDestinationURL: target)
        _ = try await InstanceCopy.finish(copyDir: dir, name: "copy", source: nil, sourceName: "src", note: "") { _ in }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("fault") }.sorted()
                == ["hanalima-fault-\(id).raw", "hanalima-fault-cut-notes.json"].sorted())
        #expect(FileManager.default.fileExists(atPath: target.path))
    }
}

private struct NoWriter: FaultDiskWriter {
    func write(_ data: Data, offset: Int64) throws { Issue.record("wrote to the file") }
    func sync() throws { Issue.record("synced the file") }
}
