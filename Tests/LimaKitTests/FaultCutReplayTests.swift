import Darwin
import Foundation
import Testing
@testable import LimaKit

/// Comparing records, naming blocks and replaying a record (docs/28 stages 1B to 2B).
struct FaultCutReplayTests {
    private let disk = UUID(), other = UUID()

    private func entries(_ blocks: ClosedRange<Int64>, mask: UInt8 = 255, drop: Set<Int64> = []) -> [FaultCutEntry] {
        blocks.map { .init(block: $0, dirtyMask: mask, keep: !drop.contains($0)) }
    }

    private func undecided(_ entries: [FaultCutEntry]) -> [FaultCutEntry] { entries.map { .init(block: $0.block, dirtyMask: $0.dirtyMask) } }

    private func record(_ entries: [FaultCutEntry], _ spec: DiskFaultSpec, disk: UUID? = nil, capacity: UInt64 = 1 << 21,
                        writeBack: FaultDiskCutResult.WriteBack = .succeeded, amountKnown: Bool = true, mismatch: FaultCutMismatch? = nil) -> FaultCutRecord {
        FaultCutRecord(driverVersion: "0.28.0", runID: "run", diskID: disk ?? self.disk, capacitySectors: capacity,
                       date: Date(timeIntervalSince1970: 100), scenario: nil, condition: .init(spec),
                       situation: .init(armedDirtyBytes: 0, pressureFlushes: 0, liedFlushes: 1, lastSyncedFlush: nil, badSectorRevision: 0),
                       sourceSituation: spec.replayCut.map { _ in .init(armedDirtyBytes: 0, pressureFlushes: 0, liedFlushes: 1, lastSyncedFlush: nil, badSectorRevision: 0) },
                       entries: entries,
                       result: mismatch == nil ? FaultDiskCutResult(entries, algorithm: spec.cutAlgorithm, writeBack: writeBack, amountKnown: amountKnown) : nil,
                       mismatch: mismatch)
    }

    private func discard(_ blocks: [Int64]) throws -> DiskFaultSpec {
        try DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(1), lieOnFlush: .init(discardBlocks: blocks)).validated()
    }

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "fault-replay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func decode(_ json: String) throws -> DiskFaultSpec {
        try JSONDecoder().decode(DiskFaultSpec.self, from: Data(json.utf8)).validated()
    }

    // MARK: - Comparison

    @Test func comparesTheExampleOfTheDesign() {
        let a = entries(3072...3075, drop: [3074]), b = entries(3071...3075, drop: [3074])
        let found = FaultCutComparison(a, b)
        #expect((found.sharedSectors, found.unionSectors, found.agreeingSectors) == (32, 40, 32))
        #expect(found.comparesDecisions && !found.sameSectors)
        #expect((found.mismatch.addedBlocks, found.mismatch.addedSectors, found.mismatch.missingBlocks) == (1, 8, 0))
        #expect(found.runs.map { [$0.first, $0.last] } == [[3071, 3071], [3072, 3073], [3074, 3074], [3075, 3075]])
        #expect(found.runs.map(\.isSame) == [false, true, true, true] && found.runs[0].a == nil)
    }

    @Test func comparesPartlyWrittenBlocksEmptyListsAndUndecidedOnes() {
        let same = entries(1...4)
        #expect(FaultCutComparison(same, same).sameSectors)
        // Another decision isn't another sector.
        let decided = FaultCutComparison(same, entries(1...4, drop: [2]))
        #expect(decided.sameSectors && decided.agreeingSectors == 24 && decided.runs.filter { !$0.isSame }.map(\.first) == [2])
        // Only the mask differs.
        let mask = FaultCutComparison(entries(1...1, mask: 0b1100), entries(1...1, mask: 0b0110))
        #expect((mask.sharedSectors, mask.unionSectors, mask.mismatch.changedBlocks) == (1, 3, 1))
        #expect((mask.mismatch.missingSectors, mask.mismatch.addedSectors) == (1, 1))
        let apart = FaultCutComparison(entries(1...2), entries(7...8))
        #expect(apart.sharedSectors == 0 && !apart.comparesDecisions && apart.runs.count == 2)
        let none = FaultCutComparison([], [])
        #expect(none.unionSectors == 0 && none.runs.isEmpty && none.sameSectors && !none.comparesDecisions)
        let calledOff = FaultCutComparison(same, undecided(same))
        #expect(calledOff.sameSectors && !calledOff.comparesDecisions && calledOff.runs.count == 1 && calledOff.runs[0].isSame)
        #expect(throws: (any Error).self) { try record(same, discard([9])).compared(to: record(same, discard([9]), capacity: 1 << 20)) }
    }

    // MARK: - Naming blocks

    @Test func readsAndWritesNamedBlocks() throws {
        let spec = try decode(#"{"kind":"powerCut","afterFlushes":1,"lieOnFlush":{"discardBlocks":[3074],"keepOthers":true}}"#)
        #expect(try spec == discard([3074]))
        #expect(spec.recordCut == true && spec.liesOnFlush && spec.cutAlgorithm == "listed")
        #expect(try JSONDecoder().decode(DiskFaultSpec.self, from: JSONEncoder().encode(spec)) == spec)
        for bad in [#"{"discardBlocks":[3074]}"#, #"{"discardBlocks":[3074],"keepOthers":false}"#, #"{"discardBlocks":[],"keepOthers":true}"#,
                    #"{"discardBlocks":[1,1],"keepOthers":true}"#, #"{"discardBlocks":[-1],"keepOthers":true}"#, #"{"keepOthers":true}"#,
                    #"{"discardBlocks":null,"keepOthers":true}"#, #"{"discardBlocks":[1],"keepOthers":true,"keepPercent":0}"#,
                    #"{"discardBlocks":[1],"keepOthers":true,"seed":1}"#, #"{"discardBlocks":[1.5],"keepOthers":true}"#,
                    #"{"discardBlocks":[\#((0...1024).map(String.init).joined(separator: ","))],"keepOthers":true}"#] {
            #expect(throws: (any Error).self, "\(bad)") { try decode(#"{"kind":"powerCut","afterFlushes":1,"lieOnFlush":\#(bad)}"#) }
        }
        #expect(throws: (any Error).self) { try decode(#"{"kind":"powerCut","lieOnFlush":{"discardBlocks":[1],"keepOthers":true}}"#) }
        #expect(throws: (any Error).self) { try decode(#"{"kind":"powerCut","afterFlushes":1,"recordCut":false,"lieOnFlush":{"discardBlocks":[1],"keepOthers":true}}"#) }
        try discard([262_143]).checkBlocks(capacitySectors: 1 << 21)
        for blocks in [[262_144], [Int64.max]] { #expect(throws: (any Error).self) { try discard(blocks).checkBlocks(capacitySectors: 1 << 21) } }
        try discard([1]).checkBlocks(capacitySectors: 9)
    }

    @Test func readsTheYAMLOfTheDesign() throws {
        func parse(_ last: String) throws -> DiskFaultSpec? {
            try FaultScenarioDraft.parse(yaml: "steps:\n  - kind: powerCut\n    afterFlushes: 1\n" + last, flushNegotiated: true).powerCut
        }
        #expect(try parse("    lieOnFlush:\n      discardBlocks: [3074]\n      keepOthers: true\n") == discard([3074]))
        let source = UUID()
        #expect(try parse("    replayCut:\n      source: \"\(source.uuidString.lowercased())\"\n      flush: lie\n")
                == DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(1), recordCut: true, replayCut: .init(source: source, flush: .lie)))
        for number in ["010", "_010", "0x10", "1_000", "\"010\"", "+1"] {
            #expect(throws: (any Error).self, "\(number)") { try parse("    lieOnFlush: {discardBlocks: [1, \(number)], keepOthers: true}\n") }
        }
        for bad in ["replayCut: {source: x, flush: lie}", "replayCut: {source: \"\(source)\"}", "replayCut: {source: \"\(source)\", flush: lie, seed: 1}",
                    "replayCut: {source: \"\(source)\", flush: lie}\n    lieOnFlush: {}", "replayCut: {source: \"\(source)\", flush: lie}\n    recordCut: false"] {
            #expect(throws: (any Error).self, "\(bad)") { try parse("    \(bad)\n") }
        }
        // Lying needs a trigger.
        #expect(throws: (any Error).self) { try decode(#"{"kind":"powerCut","replayCut":{"source":"\#(source)","flush":"lie"}}"#) }
        #expect(try decode(#"{"kind":"powerCut","replayCut":{"source":"\#(source)","flush":"normal"}}"#).liesOnFlush == false)
    }

    @Test func theFormNamesBlocks() {
        #expect(FaultArmForm.blocks("3074, 3075、7 8") == [3074, 3075, 7, 8])
        for bad in ["", " , ", "3074-3075", "01", "1,1", "-1", "１", "99999999999999999999"] { #expect(FaultArmForm.blocks(bad) == nil, "\(bad)") }
        var form = FaultArmForm()
        form.kind = .powerCut
        form.trigger = .afterFlushes
        form.recordsCut = true
        #expect(form.spec(flushNegotiated: true)?.recordCut == true)
        form.recordsCut = false
        form.liesOnFlush = true
        form.dropped = .listed
        #expect(form.spec(flushNegotiated: true) == nil)
        form.blocksText = "3074"
        #expect(form.spec(flushNegotiated: true)?.lieOnFlush == .init(discardBlocks: [3074]))
        form.kind = .ioError
        form.recordsCut = true
        #expect(form.spec(flushNegotiated: true)?.recordCut == nil)
    }

    // MARK: - Deciding

    @Test func decidesFromTheCache() throws {
        let cached = undecided(entries(3072...3075))
        #expect(try discard([3074]).decide(cached) == .cut(entries(3072...3075, drop: [3074])))
        guard case .callOff(let seen, let missing) = try discard([3074, 9]).decide(cached) else { Issue.record("cut"); return }
        #expect(seen == cached && missing.missingBlocks == 1)

        let replay = DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(1), recordCut: true, replayCut: .init(source: UUID(), flush: .lie))
        let source = entries(3072...3075, drop: [3073])
        #expect(replay.decide(cached, replaying: source) == .cut(source))
        for changed in [undecided(entries(3071...3075)), undecided(entries(3072...3074)), [],
                        undecided(entries(3072...3074)) + [.init(block: 3075, dirtyMask: 254)]] {
            guard case .callOff(let seen, let mismatch) = replay.decide(changed, replaying: source) else { Issue.record("cut"); continue }
            #expect(seen == changed && mismatch != FaultCutMismatch())
        }
        #expect(DiskFaultSpec(kind: .powerCut).decide(cached) == .cut(cached.map { .init(block: $0.block, dirtyMask: 255, keep: false) }))
    }

    @Test func checksTheRecordToReplay() throws {
        let good = try record(entries(3072...3075, drop: [3074]), discard([3074]))
        func check(_ record: FaultCutRecord, origin: FaultCutStore.Origin = .recorded, spec: DiskFaultSpec? = nil) throws {
            let id = UUID()
            try (spec ?? record.replay(as: id)).checkReplay(.init(record: record, sha256: "", origin: origin), diskID: disk, capacitySectors: 1 << 21)
        }
        try check(good)
        #expect(try good.replay(as: disk).validated() == good.replay(as: disk))
        func refused(_ problem: FaultReplayProblem, _ record: FaultCutRecord, spec: DiskFaultSpec? = nil) {
            #expect(throws: problem) { try check(record, spec: spec) }
        }
        var mismatch = FaultCutMismatch()
        mismatch.missingBlocks = 1
        refused(.calledOff, try record(undecided(entries(1...2)), discard([9]), mismatch: mismatch))
        refused(.amountUnknown, try record(entries(1...2, drop: [1]), discard([1]), writeBack: .failed, amountKnown: false))
        refused(.empty, record([], DiskFaultSpec(kind: .powerCut, recordCut: true), writeBack: .none))
        refused(.otherCapacity, try record(entries(1...2, drop: [1]), discard([1]), capacity: 1 << 20))
        let foreign = try record(entries(1...2, drop: [1]), discard([1]), disk: other)
        refused(.otherDisk, foreign)
        try check(foreign, origin: .imported)
        let source = DiskFaultSpec.ReplayCut(source: disk, flush: .lie)
        refused(.otherTrigger, good, spec: DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(2), recordCut: true, replayCut: source))
        refused(.otherTrigger, good, spec: DiskFaultSpec(kind: .powerCut, trigger: .afterWrites(1), recordCut: true, replayCut: source))
        refused(.otherFlush, good, spec: DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(1), recordCut: true, replayCut: .init(source: disk, flush: .normal)))
    }

    // MARK: - Files

    @Test func recordsCalledOffListedAndReplayedCuts() throws {
        var mismatch = FaultCutMismatch()
        mismatch.missingBlocks = 1
        let calledOff = try record(undecided(entries(1...2)), discard([9]), mismatch: mismatch)
        let replayed = record(entries(1...2, drop: [1]), DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(1), recordCut: true,
                                                                       replayCut: .init(source: UUID(), flush: .lie)))
        for good in [calledOff, replayed] { try good.validate() }
        for bad in [try record(entries(1...2), discard([9]), mismatch: mismatch),  // decided, yet called off
                    record(undecided(entries(1...2)), DiskFaultSpec(kind: .powerCut, recordCut: true), mismatch: mismatch)] {
            #expect(throws: (any Error).self) { try bad.validate() }
        }
    }

    @Test func importsExportsListsAndDeletes() throws {
        let dir = try folder(), elsewhere = try folder()
        defer { for url in [dir, elsewhere] { try? FileManager.default.removeItem(at: url) } }
        let saved = try record(entries(1...2, drop: [1]), discard([1]), disk: other)
        let hash = try FaultCutStore.save(saved, instanceDir: dir)
        let file = elsewhere.appending(path: "a name with spaces.json")
        try FaultCutStore.export(instanceDir: dir, id: saved.cutID, to: file)
        let imported = try FaultCutStore.import(file, instanceDir: dir)
        #expect(imported != saved.cutID)
        let loaded = try FaultCutStore.load(instanceDir: dir, id: imported)
        #expect(loaded.record == saved && loaded.sha256 == hash && loaded.origin == .imported)
        #expect(Set(FaultCutStore.list(instanceDir: dir).map(\.id)) == [saved.cutID, imported])
        try FaultCutStore.delete(instanceDir: dir, id: saved.cutID)
        #expect(FaultCutStore.list(instanceDir: dir).map(\.origin) == [.imported])
        #expect(throws: (any Error).self) { try FaultCutStore.load(instanceDir: dir, id: saved.cutID) }
        try Data("{}".utf8).write(to: file)
        #expect(throws: (any Error).self) { try FaultCutStore.import(file, instanceDir: dir) }
        try Data(count: FaultCutStore.maxFileBytes + 1).write(to: file)
        #expect(throws: (any Error).self) { try FaultCutStore.import(file, instanceDir: dir) }
        #expect(FaultCutStore.list(instanceDir: dir).count == 1)
    }

    // MARK: - State

    /// Until the device decides, the power is on and the fault is armed.
    @Test func aCutCalledOffGoesBackToNormal() throws {
        var state = DiskFaultState(runID: "run")
        let spec = try discard([3074])
        try state.arm(spec, flushNegotiated: true, cache: .init(dirtyBytes: 0, pressureFlushes: 0), now: .now, date: .now)
        #expect(state.liesOnFlush)
        #expect(state.decide(.flush, now: .now, date: .now) == .process)
        state.noteUnsavedLie()
        #expect(state.complete(.flush, success: true, lied: true, now: .now, date: .now) == .checkCut)
        #expect(state.phase == .armed)
        var info = try #require(spec.cutInfo)
        info.mismatch = FaultCutMismatch()
        info.mismatch?.missingBlocks = 1
        state.callOffCut(info, date: .now)
        #expect(state.phase == .idle && !state.liesOnFlush && state.liedSinceSync)
        #expect(state.lastEvent?.kind == .cleared && state.lastEvent?.cutInfo == info)
        // Older apps must not read it as dropping everything.
        #expect(state.lastEvent?.lieOnFlush == nil && state.lastEvent?.fault == spec.base)
        #expect(state.lastEvent?.armedFault == spec.summary)
        // The decision is made once.
        state.commitCut(now: .now, date: .now)
        #expect(state.phase == .idle)
        #expect(state.decide(.flush, now: .now, date: .now) == .process)
        #expect(state.complete(.flush, success: true, synced: true, now: .now, date: .now) == .process)
        #expect(!state.liedSinceSync)
    }

    @Test func aScenarioFailsWhenItsCutIsCalledOff() throws {
        var state = DiskFaultState(runID: "run")
        var run = FaultScenarioRun(id: "s", scenario: try FaultScenario.parse(
            yaml: "steps:\n  - {kind: powerCut, afterWrites: 1, lieOnFlush: {discardBlocks: [1], keepOthers: true}}", flushNegotiated: true))
        #expect(run.advance(&state, flushNegotiated: true, paused: false, now: .now, date: .now) == .none)
        _ = state.decide(.write, now: .now, date: .now)
        #expect(state.complete(.write, success: true, now: .now, date: .now) == .checkCut)
        var info = FaultCutInfo()
        info.mismatch = FaultCutMismatch()
        state.callOffCut(info, date: .now)
        run.fail("called off", &state, date: .now)
        #expect(run.advance(&state, flushNegotiated: true, paused: false, now: .now, date: .now) == .none)
        #expect(run.result == .failed && run.failure == "called off")
        #expect(state.lastEvent?.cutInfo?.mismatch != nil)
    }

    @Test func aSummaryIsTheSameFromTheSpecAndFromTheWire() throws {
        let source = UUID()
        for spec in [try discard(Array(1...20)), DiskFaultSpec(kind: .powerCut), DiskFaultSpec(kind: .hold, seconds: 3),
                     DiskFaultSpec(kind: .powerCut, trigger: .afterWrites(2), lieOnFlush: .init()),
                     DiskFaultSpec(kind: .powerCut, trigger: .afterWrites(2), lieOnFlush: .init(keepPercent: 5, seed: 1), recordCut: true),
                     DiskFaultSpec(kind: .powerCut, trigger: .afterWrites(2), recordCut: true, replayCut: .init(source: source, flush: .lie))] {
            var state = DiskFaultState(runID: "run")
            try state.arm(spec, flushNegotiated: true, now: .now, date: .now)
            let sent = try JSONEncoder().encode(state.status(cache: FaultDiskCache(), flushNegotiated: true, now: .now, date: .now))
            #expect(sent.count < 4096)
            #expect(try JSONDecoder().decode(FaultDiskStatus.self, from: sent).armedFault == spec.validated().summary)
        }
        #expect(try discard(Array(1...20)).summary.method == .discardBlocks(Array(1...8), count: 20))
    }

    // MARK: - The disk after a cut

    @Test func keepingTheDiskIsAskedFor() throws {
        let spec = try decode(#"{"kind":"powerCut","keepImage":true}"#)
        #expect(spec.keepImage == true && spec.recordCut == true && spec.summary.keepsImage && spec.base.keepImage == nil)
        #expect(try JSONDecoder().decode(DiskFaultSpec.self, from: JSONEncoder().encode(spec)) == spec)
        #expect(try decode(#"{"kind":"powerCut","keepImage":false}"#) == DiskFaultSpec(kind: .powerCut))
        for bad in [#"{"kind":"hold","keepImage":true}"#, #"{"kind":"powerCut","recordCut":false,"keepImage":true}"#, #"{"kind":"powerCut","keepImage":null}"#] {
            #expect(throws: (any Error).self, "\(bad)") { try decode(bad) }
        }
        #expect(try FaultScenarioDraft.parse(yaml: "steps:\n  - {kind: powerCut, keepImage: true}", flushNegotiated: true).powerCut == spec)
        var form = FaultArmForm()
        form.kind = .powerCut
        form.keepsImage = true
        #expect(form.alwaysRecords && form.spec(flushNegotiated: true) == spec)
        form.kind = .ioError
        #expect(form.spec(flushNegotiated: true)?.keepImage == nil)
    }

    @Test func anImageMakesDisksThatDoNotChangeIt() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = try FaultDiskImage.create(instanceDir: dir, bytes: 1 << 20), id = UUID()
        func bytes(_ url: URL) throws -> Data { try Data(contentsOf: url) }
        let raw = FaultDiskImage.url(instanceDir: dir, id: disk), image = FaultCutImage.url(instanceDir: dir, id: id)
        let before = Data(repeating: 7, count: 1 << 20)
        try before.write(to: raw)
        let fd = open(raw.path, O_RDONLY)
        defer { close(fd) }
        try FaultCutImage.checkCloning(instanceDir: dir)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 1)
        try FaultCutImage.save(disk: fd, instanceDir: dir, id: id)
        #expect(throws: (any Error).self) { try FaultCutImage.save(disk: fd, instanceDir: dir, id: id) }
        // Not a disk to attach.
        #expect(FaultDiskImage.list(instanceDir: dir).map(\.id) == [disk])
        #expect(FaultCutImage.list(instanceDir: dir).map(\.id) == [id] && FaultCutImage.list(instanceDir: dir)[0].bytes == 1 << 20)
        let a = try FaultCutImage.createDisk(instanceDir: dir, from: id), b = try FaultCutImage.createDisk(instanceDir: dir, from: id)
        for changed in [disk, a] { try Data(repeating: 1, count: 1 << 20).write(to: FaultDiskImage.url(instanceDir: dir, id: changed)) }
        #expect(try bytes(image) == before && bytes(FaultDiskImage.url(instanceDir: dir, id: b)) == before)
        #expect(throws: (any Error).self) { try FaultCutImage.createDisk(instanceDir: dir, from: UUID()) }
        // A copied VM keeps its disks and none of the images.
        try FaultCutImage.removeAll(instanceDir: dir)
        #expect(FaultCutImage.list(instanceDir: dir).isEmpty && FaultDiskImage.list(instanceDir: dir).count == 3)
        // Nor does it follow a link, or make a disk of one.
        try FileManager.default.createSymbolicLink(at: image, withDestinationURL: raw)
        #expect(FaultCutImage.list(instanceDir: dir).isEmpty)
        #expect(throws: (any Error).self) { try FaultCutImage.save(disk: fd, instanceDir: dir, id: id) }
    }

    /// The log line of a kept disk is the only one with a kind 0.27 doesn't know.
    @Test func theOutcomeIsLoggedAfterTheCut() throws {
        var state = DiskFaultState(runID: "run")
        try state.arm(.init(kind: .powerCut, trigger: .afterFlushes(1), lieOnFlush: .init(discardBlocks: [3074]), keepImage: true), flushNegotiated: true, now: .now, date: .now)
        _ = state.decide(.flush, now: .now, date: .now)
        #expect(state.complete(.flush, success: true, lied: true, now: .now, date: .now) == .checkCut)
        state.commitCut(now: .now, date: .now)
        state.recordPowerCut(droppedBytes: 0, pressureFlushes: 0, date: .now)
        #expect(state.lastEvent?.kind == .powerCut)
        state.recordCutImage(disk, error: "no", date: .now)
        let event = try #require(state.takeEvents().last)
        #expect(event.kind == .cutImage && event.cutInfo?.imageID == disk && event.cutInfo?.imageError == "no")
        #expect(event.armedFault?.liesOnFlush == true && event.cutInfo?.discardBlocks == [3074])
    }
}
