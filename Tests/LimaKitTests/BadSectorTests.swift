import Darwin
import Foundation
import Testing
@testable import LimaKit

@Suite struct BadSectorTests {
    private func run(_ start: UInt64, _ count: UInt64 = 1) -> SectorRange {
        SectorRange(start: start, count: count)
    }

    @Test func bounds() throws {
        #expect(run(0).isValid(capacitySectors: 1))
        #expect(run(0, 10).isValid(capacitySectors: 10))
        #expect(run(9).isValid(capacitySectors: 10))
        #expect(!run(0).isValid(capacitySectors: 0))
        #expect(!run(0, 0).isValid(capacitySectors: 10))
        #expect(!run(10).isValid(capacitySectors: 10))
        #expect(!run(9, 2).isValid(capacitySectors: 10))
        #expect(!run(.max).isValid(capacitySectors: .max))
        #expect(!run(1, .max).isValid(capacitySectors: .max))
        #expect(run(.max - 1).isValid(capacitySectors: .max))
        var table = BadSectorTable(diskID: UUID())
        for range in [run(1, .max), run(.max), run(0, 0), run(0, .max)] {
            #expect(throws: BadSectorTable.Failure.self) {
                try table.add(.init(kind: .repairOnWrite, ranges: [range]), capacitySectors: .max)
            }
        }
        try table.add(.init(kind: .writeLost, ranges: [run(0, .max)]), capacitySectors: .max)
        #expect(table.planWrite(run(.max - 1)).lost == [run(.max - 1)])
    }

    @Test func normalizationAndAtomicEdits() throws {
        var table = BadSectorTable(diskID: UUID())
        let label = String(repeating: "é", count: 512)
        let entry = BadSectorEntry(kind: .unreadable, ranges: [run(9), run(4, 3), run(1, 4), run(7), run(2)], label: label)
        try table.add(entry, capacitySectors: 12)
        #expect(table.entries.first?.ranges == [run(1, 7), run(9)])
        #expect(table.entries.first?.sectors == 8)
        #expect(table.revision == 1)
        let original = table
        let invalid: [BadSectorEntry] = [
            .init(kind: .unreadable, ranges: []),
            .init(id: entry.id, kind: .writeLost, ranges: [run(0)]),
            .init(kind: .writeLost, ranges: [run(0)], label: label + "a"),
            .init(kind: .unreadable, ranges: [run(11, 2)]),
            .init(kind: .writeLost, ranges: [run(0), run(7, 2)]),
            .init(kind: .repairOnWrite, ranges: [run(8, 3)]),
            .init(kind: .unreadable, ranges: Array(repeating: run(0), count: 257)),
        ]
        for item in invalid {
            #expect(throws: BadSectorTable.Failure.self) { try table.add(item, capacitySectors: 12) }
            #expect(table == original)
        }
        #expect(throws: BadSectorTable.Failure.self) { try table.remove(id: UUID()) }
        #expect(table == original)
        try table.add(.init(kind: .unreadable, ranges: [run(8)]), capacitySectors: 12)
        try table.remove(id: entry.id)
        #expect(table.revision == 3)
        #expect(table.entries.count == 1)
        table.removeAll()
        table.removeAll()
        #expect(table.revision == 5)
        #expect(table.entries.isEmpty)
        #expect(table.readHits(run(0, 12)).isEmpty)
    }

    @Test func entryAndRangeLimits() throws {
        var table = BadSectorTable(diskID: UUID())
        for i in 0..<256 {
            try table.add(.init(kind: .writeLost, ranges: [run(UInt64(i))]), capacitySectors: 257)
        }
        #expect(throws: BadSectorTable.Failure.self) {
            try table.add(.init(kind: .unreadable, ranges: [run(256)]), capacitySectors: 257)
        }
        #expect(table.revision == 256)
        table.removeAll()
        let ranges = (0..<256).map { run(UInt64($0 * 4), 3) }
        try table.add(.init(kind: .repairOnWrite, ranges: ranges), capacitySectors: 1024)
        table.apply(table.planWrite(run(1)))
        #expect(table.entries.first?.ranges.count == 257)
        try table.validate(diskID: table.diskID, capacitySectors: 1024)
        try table.add(.init(kind: .writeLost, ranges: [run(1)]), capacitySectors: 1024)
    }

    @Test func repairBudgetUsesRemainingRuns() throws {
        var table = BadSectorTable(diskID: UUID())
        try table.add(.init(kind: .unreadable, ranges: [run(0, 20_000)]), capacitySectors: 40_000)
        let large = BadSectorEntry(kind: .repairOnWrite, ranges: [run(20_000, 16_383)])
        #expect(throws: BadSectorTable.Failure.self) { try table.add(large, capacitySectors: 40_000) }
        try table.add(.init(kind: .repairOnWrite, ranges: [run(20_000, 16_382)]), capacitySectors: 40_000)
        let extra = BadSectorEntry(kind: .writeLost, ranges: [run(39_999)])
        table.apply(table.planWrite(run(20_001)))
        #expect(throws: BadSectorTable.Failure.self) { try table.add(extra, capacitySectors: 40_000) }
        table.apply(table.planWrite(run(20_000)))
        try table.add(extra, capacitySectors: 40_000)
    }

    @Test func readAndWriteIntersections() throws {
        var table = BadSectorTable(diskID: UUID())
        let repair = BadSectorEntry(kind: .repairOnWrite, ranges: [run(10, 3), run(16, 4)])
        let lost = BadSectorEntry(kind: .writeLost, ranges: [run(1, 3), run(13, 2)])
        let bad = BadSectorEntry(kind: .unreadable, ranges: [run(6, 3)])
        let adjacent = BadSectorEntry(kind: .writeLost, ranges: [run(4, 2)])
        for item in [repair, lost, bad, adjacent] { try table.add(item, capacitySectors: 20) }
        for i: UInt64 in [6, 7, 8] { #expect(table.readHits(run(i)) == [bad.id]) }
        for i: UInt64 in [5, 9, 13, 15] { #expect(table.readHits(run(i)).isEmpty) }
        #expect(table.readHits(run(0, 20)) == [repair.id, bad.id])
        #expect(table.readHits(run(19)) == [repair.id])
        #expect(table.planWrite(run(6, 4)).hits.isEmpty)
        let plan = table.planWrite(run(2, 16))
        #expect(plan.lost == [run(2, 4), run(13, 2)])
        #expect(plan.repaired == [run(10, 3), run(16, 2)])
        #expect(plan.hits == [repair.id, lost.id, adjacent.id])
    }

    @Test func repairSplitsAndPreservesIDs() throws {
        var table = BadSectorTable(diskID: UUID())
        let left = BadSectorEntry(kind: .repairOnWrite, ranges: [run(0, 10)], label: "a")
        let right = BadSectorEntry(kind: .repairOnWrite, ranges: [run(10, 10)])
        for entry in [left, right] { try table.add(entry, capacitySectors: 20) }
        table.apply(.init(lost: [], repaired: [run(1, 0), run(2, .max)], hits: []))
        #expect(table.revision == 2)
        table.apply(table.planWrite(run(3, 2)))
        #expect(table.entries.first?.ranges == [run(0, 3), run(5, 5)])
        let plan = table.planWrite(run(8, 4))
        #expect(plan.repaired == [run(8, 4)])
        table.apply(plan)
        #expect(table.entries.map(\.id) == [left.id, right.id])
        #expect(table.entries.first?.label == "a")
        #expect(table.entries.map(\.ranges) == [[run(0, 3), run(5, 3)], [run(12, 8)]])
        table.apply(plan)
        table.apply(table.planWrite(run(3, 2)))
        #expect(table.revision == 4)
        table.apply(table.planWrite(run(0, 8)))
        #expect(table.entries.map(\.id) == [right.id])
        table.apply(table.planWrite(run(0, 20)))
        #expect(table.entries.isEmpty)
        #expect(table.revision == 6)
    }

    @Test func firstHitsAndCounters() {
        var stats = BadSectorStats()
        let a = UUID(), b = UUID(), c = UUID()
        #expect(stats.recordRead(hits: []).isEmpty)
        #expect(stats.recordRead(hits: [a, b, a]) == [a, b])
        #expect(stats.recordRead(hits: [a]).isEmpty)
        let plan = BadSectorTable.WritePlan(lost: [run(0), run(5, 3)], repaired: [run(3, 2)], hits: [b, c])
        #expect(stats.recordWrite(plan) == [c])
        #expect(stats.recordWrite(.init(lost: [], repaired: [run(10)], hits: [b])).isEmpty)
        #expect(stats.repairedSectors == 0)
        stats.recordRepair(plan)
        stats.recordRepair(.init(lost: [], repaired: [run(10)], hits: [b]))
        #expect(stats.failedReads == 2)
        #expect(stats.lostWrites == 1)
        #expect(stats.lostBytes == 2048)
        #expect(stats.repairedSectors == 3)
        #expect(stats.hits == [a.uuidString: 2, b.uuidString: 3, c.uuidString: 1])
    }

    @Test func editPreconditions() throws {
        let disk = UUID(), entry = BadSectorEntry(kind: .unreadable, ranges: [run(0)])
        var table = BadSectorTable(diskID: disk)
        func edit(_ revision: UInt64 = 0, id: UUID? = nil, add: BadSectorEntry? = nil,
                  remove: UUID? = nil, all: Bool? = nil) -> FaultSectorsEdit {
            FaultSectorsEdit(runID: "r", requestID: "1", diskID: id ?? disk, expectedRevision: revision,
                             add: add, remove: remove, removeAll: all)
        }
        let add = edit(add: entry)
        #expect(throws: BadSectorTable.Failure("the VM run has changed")) {
            try add.apply(to: &table, runID: "other", capacitySectors: 1)
        }
        for invalid in [edit(), edit(id: UUID(), add: entry), edit(all: false), edit(add: entry, all: false),
                        edit(add: entry, remove: entry.id), edit(add: entry, all: true), edit(remove: entry.id, all: true)] {
            #expect(throws: BadSectorTable.Failure.self) {
                try invalid.apply(to: &table, runID: "r", capacitySectors: 1)
            }
        }
        #expect(table == BadSectorTable(diskID: disk))
        try add.apply(to: &table, runID: "r", capacitySectors: 1)
        #expect(throws: BadSectorTable.Failure("the bad-sector table has changed")) {
            try edit(all: true).apply(to: &table, runID: "r", capacitySectors: 1)
        }
        #expect(table.entries == [entry])
        try edit(1, remove: entry.id).apply(to: &table, runID: "r", capacitySectors: 1)
        try edit(2, all: true).apply(to: &table, runID: "r", capacitySectors: 1)
        #expect(table.entries.isEmpty)
        #expect(table.revision == 3)
    }

    @Test func replayAcrossControlOperations() {
        var control = FaultDiskControl(runID: "r")
        let disk = UUID(), ok = DriverControl.Response(ok: true), busy = DriverControl.Response.failure("busy")
        func edit(_ id: String, runID: String = "r") -> FaultSectorsEdit {
            FaultSectorsEdit(runID: runID, requestID: id, diskID: disk, expectedRevision: 0, removeAll: true)
        }
        #expect(control.edit(edit("")) { ok } == .failure("missing request ID"))
        #expect(control.edit(edit("0")) { busy } == busy)
        #expect(control.edit(edit("0", runID: "old")) { ok } == .failure("the VM run has changed"))
        #expect(control.edit(edit("0")) { ok } == busy)
        for i in 1...16 {
            let arm = FaultDiskArm(runID: "r", requestID: String(i), fault: .init(kind: .hold))
            #expect(control.arm(arm) { ok } == ok)
        }
        #expect(control.edit(edit("0")) { ok } == .failure("this request was already handled"))
        #expect(control.edit(edit("1")) { busy } == ok)
    }

    @Test func eventOrderAtPowerCut() throws {
        let now = ContinuousClock.now, date = Date()
        var state = DiskFaultState(runID: "r")
        try state.arm(.init(kind: .powerCut, trigger: .afterWrites(1)), flushNegotiated: true, now: now, date: date)
        #expect(state.decide(.write, now: now, date: date) == .process)
        let info = DiskFaultEvent.BadSectorInfo(entryID: UUID(), kind: .repairOnWrite, sectors: 1, revision: 2)
        let armed = state.lastEvent
        state.recordBadSectors(.sectorsRepaired, info, date: date)
        // A bad-sector event never replaces the time fault's latest result.
        #expect(state.lastEvent == armed)
        let event = DiskFaultEvent(runID: "r", date: date, kind: .sectorsRepaired, fault: nil, counts: state.counts,
                                   droppedBytes: nil, pressureFlushes: nil, hostError: nil, badSectors: info)
        #expect(event.badSectors == info)
        #expect(event.counts == state.counts)
        #expect(event.counts.requests == 1)
        #expect(event.counts.successfulWrites == 0)
        #expect(state.complete(.write, success: true, now: now, date: date) == .checkCut)
        state.commitCut(now: now, date: date)
        let events = state.takeEvents()
        #expect(events.map(\.kind) == [.armed, .sectorsRepaired, .fired])
        #expect(events.dropFirst().first == event)
        #expect(state.lastEvent == events.last)
        #expect(state.lastEvent?.kind == .fired)
        #expect(state.takeEvents().isEmpty)
    }

    @Test func accessByState() {
        for state: BadSectorAccess.VMState in [.stopped, .running, .paused, .busy, .unreachable] {
            #expect(BadSectorAccess.canAdd(state) == [.stopped, .running].contains(state))
            #expect(BadSectorAccess.canRemove(state) == [.stopped, .running, .paused].contains(state))
        }
    }

    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir
    }

    @Test func storeAndLock() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = try FaultDiskImage.create(instanceDir: dir, bytes: 4096)
        let file = BadSectorStore.url(instanceDir: dir, id: id)
        func load() throws -> BadSectorTable {
            try BadSectorStore.load(instanceDir: dir, id: id, capacitySectors: 8)
        }
        #expect(try load() == BadSectorTable(diskID: id))
        _ = try BadSectorStore.edit(instanceDir: dir, id: id, capacitySectors: 8) { _ in }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let entry = BadSectorEntry(kind: .repairOnWrite, ranges: [run(4, 4)])
        let saved = try BadSectorStore.edit(instanceDir: dir, id: id, capacitySectors: 8) { table in
            do {
                let fd = try BadSectorStore.lockRawFile(instanceDir: dir, id: id)
                close(fd)
                Issue.record("The edit did not hold the raw file lock")
            } catch let error as POSIXError {
                #expect(error.code.rawValue == EWOULDBLOCK)
            }
            try table.add(entry, capacitySectors: 8)
        }
        #expect(try load() == saved)
        #expect(try load().readHits(run(7)) == [entry.id])
        var info = stat()
        try #require(lstat(file.path, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
        #expect(throws: BadSectorTable.Failure.self) {
            try BadSectorStore.edit(instanceDir: dir, id: id, capacitySectors: 8) { table in
                table.removeAll()
                throw BadSectorTable.Failure("abort")
            }
        }
        #expect(try load() == saved)
        var repaired = saved
        repaired.apply(repaired.planWrite(run(5)))
        try BadSectorStore.save(repaired, instanceDir: dir)
        #expect(try load() == repaired)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.hasSuffix(".tmp") })
        try BadSectorStore.delete(instanceDir: dir, id: id)
        try BadSectorStore.delete(instanceDir: dir, id: id)
        #expect(try load().entries.isEmpty)
    }

    @Test func invalidFilesAndFailedRename() throws {
        let dir = try directory()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: dir) }
        let id = UUID(), encoder = JSONEncoder()
        let file = BadSectorStore.url(instanceDir: dir, id: id)
        func refuse() {
            let failure = #expect(throws: BadSectorTable.Failure.self) {
                try BadSectorStore.load(instanceDir: dir, id: id, capacitySectors: 1024)
            }
            #expect(failure?.description.contains(file.lastPathComponent) == true)
        }
        let good = try encoder.encode(BadSectorTable(diskID: id))
        let other = dir.appending(path: "other")
        try good.write(to: other)
        try fm.createSymbolicLink(at: file, withDestinationURL: other)
        refuse()
        try fm.removeItem(at: file)
        try fm.linkItem(at: other, to: file)
        refuse()
        try fm.removeItem(at: file)
        try Data("invalid JSON".utf8).write(to: file)
        refuse()
        try (good + Data(repeating: 32, count: BadSectorStore.maxFileBytes)).write(to: file)
        refuse()
        try encoder.encode(BadSectorTable(diskID: UUID())).write(to: file)
        refuse()
        struct Stored: Encodable {
            let diskID: UUID
            let revision = 0
            var version = 1
            var entries: [BadSectorEntry] = []
        }
        try encoder.encode(Stored(diskID: id, version: 2)).write(to: file)
        refuse()
        let entry = BadSectorEntry(kind: .unreadable, ranges: [run(0, 2)])
        let tooMany = (0..<257).map { run(UInt64($0 * 2)) }
        let invalid: [[BadSectorEntry]] = [
            [.init(kind: .unreadable, ranges: [run(1), run(0)])],
            [.init(kind: .writeLost, ranges: [run(0), run(1)])],
            [.init(kind: .repairOnWrite, ranges: [run(.max, 2)])],
            [.init(kind: .writeLost, ranges: [run(1024)])],
            [.init(kind: .unreadable, ranges: tooMany)],
            [entry, .init(kind: .repairOnWrite, ranges: [run(1)])],
            [entry, .init(id: entry.id, kind: .writeLost, ranges: [run(2)])],
        ]
        for entries in invalid {
            try encoder.encode(Stored(diskID: id, entries: entries)).write(to: file)
            refuse()
        }
        try fm.removeItem(at: file)
        try fm.createDirectory(at: file, withIntermediateDirectories: false)
        refuse()
        #expect(throws: POSIXError.self) { try BadSectorStore.save(BadSectorTable(diskID: id), instanceDir: dir) }
        #expect(try fm.contentsOfDirectory(atPath: file.path).isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.hasSuffix(".tmp") })
    }

    @Test func seededSectorModel() throws {
        let size = 64
        var seed: UInt64 = 0xBAD5_EC70
        func random(_ limit: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % limit
        }
        func randomRun(_ length: Int) -> SectorRange {
            let start = random(size)
            return run(UInt64(start), UInt64(1 + random(min(length, size - start))))
        }
        func sectors(_ ranges: [SectorRange]) -> [Int] {
            ranges.flatMap { Int($0.start)..<Int($0.end) }
        }
        func id(_ n: Int) -> UUID {
            UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))!
        }
        var table = BadSectorTable(diskID: id(0))
        var cells = [BadSectorEntry?](repeating: nil, count: size)
        var order: [UUID] = []
        var revision: UInt64 = 0
        for step in 1...1000 {
            let operation = random(5)
            if operation < 2 {
                let kind = BadSectorEntry.Kind.allCases[random(3)]
                let ranges = (0...random(2)).map { _ in randomRun(5) }
                let entry = BadSectorEntry(id: id(step), kind: kind, ranges: ranges)
                let target = sectors(ranges)
                if target.contains(where: { cells[$0] != nil }) {
                    #expect(throws: BadSectorTable.Failure.self) { try table.add(entry, capacitySectors: UInt64(size)) }
                } else {
                    try table.add(entry, capacitySectors: UInt64(size))
                    for i in target { cells[i] = entry }
                    order.append(entry.id)
                    revision += 1
                }
            } else if operation == 2 && !order.isEmpty {
                let removed = order.remove(at: random(order.count))
                try table.remove(id: removed)
                for i in cells.indices where cells[i]?.id == removed { cells[i] = nil }
                revision += 1
            }

            let request = randomRun(20)
            let target = sectors([request])
            let touched = target.compactMap { cells[$0] }
            let reads = order.filter { id in touched.contains { $0.id == id && $0.kind != .writeLost } }
            let writes = order.filter { id in touched.contains { $0.id == id && $0.kind != .unreadable } }
            let lost = target.filter { cells[$0]?.kind == .writeLost }
            let repaired = target.filter { cells[$0]?.kind == .repairOnWrite }
            let plan = table.planWrite(request)
            #expect(table.readHits(request) == reads)
            #expect(plan.hits == writes)
            #expect(sectors(plan.lost) == lost)
            #expect(sectors(plan.repaired) == repaired)
            if operation >= 3 {
                table.apply(plan)
                for i in repaired { cells[i] = nil }
                order.removeAll { id in !cells.contains { $0?.id == id } }
                if !repaired.isEmpty { revision += 1 }
            }
            #expect(table.revision == revision)
            #expect(table.entries.map(\.id) == order)
            for entry in table.entries {
                let remaining = cells.indices.filter { cells[$0]?.id == entry.id }
                #expect(sectors(entry.ranges) == remaining)
            }
            try table.validate(diskID: table.diskID, capacitySectors: UInt64(size))
        }
    }
}
