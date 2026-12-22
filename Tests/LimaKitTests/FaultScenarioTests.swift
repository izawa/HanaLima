import Foundation
import Testing
@testable import LimaKit

struct FaultScenarioTests {
    private let now = ContinuousClock.now
    private let date = Date(timeIntervalSince1970: 100)

    @Test func readsAndFillsDefaults() throws {
        let scenario = try FaultScenario.parse(yaml: """
            steps:
              - kind: delay
                delayMilliseconds: 500
                seconds: 20
              - waitSeconds: 10
              - kind: hold
                afterWrites: 100
              - kind: powerCut
                afterFlushes: 3
            """, flushNegotiated: true)
        #expect(scenario.steps == [
            .fault(.init(kind: .delay, seconds: 20, delayMilliseconds: 500)),
            .wait(seconds: 10),
            .fault(.init(kind: .hold, trigger: .afterWrites(100), seconds: 30)),
            .fault(.init(kind: .powerCut, trigger: .afterFlushes(3))),
        ])
        // The driver gets the same steps as JSON.
        let json = try JSONEncoder().encode(scenario)
        #expect(try JSONDecoder().decode(FaultScenario.self, from: json) == scenario)
    }

    @Test func refusesBeforeAnythingRuns() {
        func problem(_ yaml: String, flush: Bool = true) -> FaultScenario.Problem? {
            do { _ = try FaultScenario.parse(yaml: yaml, flushNegotiated: flush); return nil } catch { return error }
        }
        #expect(problem("steps: []") == .stepCount(0))
        #expect(problem("steps:\n" + String(repeating: "  - waitSeconds: 1\n", count: 65)) == .stepCount(65))
        #expect(problem("steps:\n  - waitSeconds: 0") == .waitRange(step: 1))
        #expect(problem("steps:\n  - kind: hold\n  - waitSeconds: 3601") == .waitRange(step: 2))
        #expect(problem("steps:\n  - kind: powerCut\n  - kind: hold") == .powerCutNotLast(step: 1))
        #expect(problem("steps:\n  - kind: powerCut", flush: false) == .needsFlush(step: 1))
        #expect(problem("steps:\n  - kind: hold\n    afterFlushes: 1", flush: false) == .needsFlush(step: 1))
        // A misspelt trigger must not become an immediate fault; a step with two kinds is refused.
        for yaml in ["steps:\n  - kind: hold\n    afterWrite: 2", "steps:\n  - kind: hold\n    afterWrites: null",
                     "steps:\n  - waitSeconds: 5\n    kind: hold", "steps:\n  - kind: hold\n    seconds: 301",
                     "steps:\n  - kind: hold\n    delayMilliseconds: 5"] {
            guard case .invalid(step: 1, _) = problem(yaml) else { Issue.record("\(yaml): \(String(describing: problem(yaml)))"); continue }
        }
        guard case .invalid(step: 3, _) = problem("steps:\n  - kind: hold\n  - waitSeconds: 1\n  - kind: nope") else {
            Issue.record("a bad third step"); return
        }
        // Not plain YAML. Inside a step the message names it. A sequence as a key and a long
        // base-60 number made Yams trap; a tagged key or Yams's own yamlTag would leave the
        // trigger out (an immediate power cut); a str tag still reads base 60.
        for yaml in ["steps:\n  - kind: hold\n    [afterWrites]: 2", "steps:\n  - waitSeconds: 1:2:3:4:5:6:7:8:9:10:11",
                     "steps:\n  - kind: powerCut\n    yamlTag: 5",
                     // Octal and other forms Yams reads differently from decimal.
                     "steps:\n  - waitSeconds: 010", "steps:\n  - kind: hold\n    afterWrites: \"0100\"",
                     "steps:\n  - waitSeconds: 0x10", "steps:\n  - waitSeconds: 1_000", "steps:\n  - waitSeconds: +5",
                     "steps:\n  - kind: hold\n    afterWrites: _010"] {
            guard case .invalid(step: 1, _) = problem(yaml) else { Issue.record("\(yaml): \(String(describing: problem(yaml)))"); continue }
        }
        for yaml in ["step:\n  - kind: hold", "steps:\n  - kind: hold\nname: x", "steps: [", "steps:\n  - kind: hold\n---\nsteps: []",
                     "? [steps]\n: []", "", "steps:\n  - kind: hold\n---\nsteps: [",
                     "steps: [ &x {kind: hold}, *x ]", String(repeating: "#", count: 32 * 1024 + 1),
                     // Tags, standard or not, before Yams resolves them.
                     "steps:\n  - kind: powerCut\n    !test afterWrites: 3", "steps:\n  - !hold {kind: hold}",
                     "steps:\n  - waitSeconds: !!str 1:65", "steps: [{kind: !!null powerCut}]",
                     "steps:\n  - kind: hold\n    afterWrites: !!bool 2"] {
            guard case .syntax = problem(yaml) else { Issue.record("\(yaml): \(String(describing: problem(yaml)))"); continue }
        }
    }

    @Test func stepsRunInTurn() throws {
        var state = DiskFaultState(runID: "run")
        var run = FaultScenarioRun(id: "s", scenario: FaultScenario(steps: [
            .fault(.init(kind: .ioError, seconds: 2)), .wait(seconds: 5), .fault(.init(kind: .hold, seconds: 1)),
        ]))
        run.advance(&state, flushNegotiated: true, paused: false, now: now, date: date)
        #expect(state.phase == .active && run.index == 0)
        #expect(state.decide(.read, now: now + .seconds(1), date: date) == .ioError)
        run.advance(&state, flushNegotiated: true, paused: false, now: now + .seconds(1), date: date)
        #expect(run.index == 0)
        // The fault expires: the wait starts.
        state.expire(now: now + .seconds(2), date: date)
        run.advance(&state, flushNegotiated: true, paused: false, now: now + .seconds(2), date: date)
        #expect(run.index == 1 && run.waitUntil == now + .seconds(7) && state.phase == .idle)
        run.advance(&state, flushNegotiated: true, paused: false, now: now + .seconds(6), date: date)
        #expect(run.index == 1)
        run.advance(&state, flushNegotiated: true, paused: false, now: now + .seconds(7), date: date)
        #expect(run.index == 2 && state.fault?.kind == .hold)
        // A held request goes before the scenario can finish.
        #expect(state.decide(.write, now: now + .seconds(7), date: date) == .hold)
        state.expire(now: now + .seconds(8), date: date)
        run.advance(&state, flushNegotiated: true, paused: false, now: now + .seconds(8), date: date)
        #expect(run.isRunning)
        #expect(state.takeHeldAction() == .release)
        state.complete(.write, success: true, number: 2, now: now + .seconds(8), date: date)
        run.advance(&state, flushNegotiated: true, paused: false, now: now + .seconds(8), date: date)
        #expect(run.result == .finished)
        let events = state.takeEvents()
        #expect(events.first?.kind == .scenarioStarted && events.last?.kind == .scenarioEnded)
        #expect(events.last?.scenario?.result == .finished)
        #expect(events.filter { $0.kind == .fired }.map { $0.scenario?.step } == [1, 3])
        #expect(state.scenarioStep == nil)
    }

    @Test func heldRequestsDoNotCountTowardTheNextTrigger() throws {
        var state = DiskFaultState(runID: "run")
        var run = FaultScenarioRun(id: "s", scenario: FaultScenario(steps: [
            .fault(.init(kind: .hold, seconds: 1)), .fault(.init(kind: .ioError, trigger: .afterWrites(1), seconds: 1)),
        ]))
        run.advance(&state, flushNegotiated: true, paused: false, now: now, date: date)
        #expect(state.decide(.write, now: now, date: date) == .hold)
        state.expire(now: now + .seconds(1), date: date)
        #expect(state.takeHeldAction() == .release)
        state.complete(.write, success: true, number: 1, now: now + .seconds(1), date: date)
        run.advance(&state, flushNegotiated: true, paused: false, now: now + .seconds(1), date: date)
        #expect(state.phase == .armed && state.remaining == 1)
    }

    @Test(arguments: [FaultScenarioRun.Result.triggerNotMet, .cancelled, .vmStopped, .reset])
    func endsEarly(_ result: FaultScenarioRun.Result) throws {
        var state = DiskFaultState(runID: "run")
        var run = FaultScenarioRun(id: "s", scenario: FaultScenario(steps: [
            .fault(.init(kind: .hold, trigger: .afterWrites(5), seconds: 1)), .fault(.init(kind: .powerCut)),
        ]))
        run.advance(&state, flushNegotiated: true, paused: false, now: now, date: date)
        let later = now + .seconds(1800)
        switch result {
        case .triggerNotMet: state.expire(now: later, date: date)
        case .cancelled: state.clear(now: now, date: date)
        case .vmStopped: state.stop(now: now, date: date)
        default: state.reset(date: date)
        }
        // The power cut after it never arms.
        #expect(run.advance(&state, flushNegotiated: true, paused: false, now: later, date: date) == .none)
        #expect(run.result == result && state.phase == .idle)
        #expect(state.takeEvents().last?.scenario?.result == result)
    }

    @Test func pausedRunStartsNoNewStep() throws {
        var state = DiskFaultState(runID: "run")
        var run = FaultScenarioRun(id: "s", scenario: FaultScenario(steps: [.wait(seconds: 1), .fault(.init(kind: .powerCut))]))
        run.advance(&state, flushNegotiated: true, paused: false, now: now, date: date)
        #expect(run.advance(&state, flushNegotiated: true, paused: true, now: now + .seconds(5), date: date) == .none)
        #expect(run.index == 0 && state.phase == .idle)
        #expect(run.advance(&state, flushNegotiated: true, paused: false, now: now + .seconds(5), date: date) == .checkCut)
        state.commitCut(now: now, date: date)
        #expect(run.index == 1 && state.phase == .cut)
    }

    @Test func refusedStepEndsTheRun() throws {
        var state = DiskFaultState(runID: "run")
        // The guest stopped using FLUSH after the scenario was checked.
        var run = FaultScenarioRun(id: "s", scenario: FaultScenario(steps: [.fault(.init(kind: .powerCut))]))
        run.advance(&state, flushNegotiated: false, paused: false, now: now, date: date)
        #expect(run.result == .failed && run.failure != nil)
        #expect(run.status(now: now).step == 1)
    }

    @Test func lastStepKeepsItsNumber() {
        var state = DiskFaultState(runID: "run")
        var run = FaultScenarioRun(id: "s", scenario: FaultScenario(steps: [.wait(seconds: 1)]))
        run.advance(&state, flushNegotiated: true, paused: false, now: now, date: date)
        // The last step ends while the VM is paused: nothing is left to start, so the run ends.
        run.advance(&state, flushNegotiated: true, paused: true, now: now + .seconds(1), date: date)
        #expect(run.result == .finished)
        #expect(run.status(now: now).step == 1)
        #expect(state.takeEvents().last?.scenario == .init(id: "s", step: 1, total: 1, result: .finished))
    }

    @Test func waitStatus() {
        var state = DiskFaultState(runID: "run")
        var run = FaultScenarioRun(id: "s", scenario: FaultScenario(steps: [.wait(seconds: 10)]))
        run.advance(&state, flushNegotiated: true, paused: false, now: now, date: date)
        let status = run.status(now: now + .milliseconds(2500))
        #expect(status.step == 1 && status.total == 1 && status.waitRemainingSeconds == 8 && status.result == nil)
    }

    // MARK: - Bad-sector steps (stage 7B)

    @Test func readsBadSectorSteps() throws {
        let draft = try FaultScenarioDraft.parse(yaml: """
            steps:
              - addBadSectors:
                  kind: unreadable
                  ranges: [{start: 2048, count: 8}, {start: 4096, count: 16}]
              - waitSeconds: 1
              - addBadSectors:
                  kind: repairOnWrite
                  file: {path: /mnt/f/a.bin, offset: 4096, length: 512}
              - addBadSectors:
                  kind: writeLost
                  file: {path: /mnt/f/a.bin}
            """, flushNegotiated: true)
        #expect(draft.steps[0] == .badSectors(.unreadable, .ranges([.init(start: 2048, count: 8), .init(start: 4096, count: 16)])))
        #expect(draft.steps[2] == .badSectors(.repairOnWrite, .file(.init(path: "/mnt/f/a.bin", offset: 4096, length: 512))))
        #expect(draft.steps[3] == .badSectors(.writeLost, .file(.init(path: "/mnt/f/a.bin"))))
        #expect(draft.fileSteps.map(\.step) == [3] && draft.fileSteps.map(\.path) == ["/mnt/f/a.bin"])
        #expect(draft.addsBadSectors && !draft.endsInPowerCut)
        // Without a guest, a file can't be resolved; with one, every file step becomes sectors.
        #expect(throws: FaultScenario.Problem.self) { try FaultScenario.parse(yaml: "steps:\n  - addBadSectors:\n      kind: unreadable\n      file: {path: /a}", flushNegotiated: true) }
        let scenario = try draft.resolved { kind, file in BadSectorEntry(kind: kind, ranges: [.init(start: file.offset / 512 + 100, count: 1)]) }
        guard case .addBadSectors(let first) = scenario.steps[0], case .addBadSectors(let third) = scenario.steps[2] else {
            Issue.record("not resolved"); return
        }
        #expect(first.kind == .unreadable && first.ranges.count == 2 && third.ranges == [.init(start: 108, count: 1)])
        // What the driver gets back is the same.
        let json = try JSONEncoder().encode(scenario)
        #expect(try JSONDecoder().decode(FaultScenario.self, from: json) == scenario)
    }

    @Test func refusesBadSectorStepsBeforeAnythingRuns() {
        func problem(_ yaml: String) -> FaultScenario.Problem? {
            do { _ = try FaultScenarioDraft.parse(yaml: yaml, flushNegotiated: true); return nil } catch { return error }
        }
        let head = "steps:\n  - waitSeconds: 1\n  - addBadSectors:\n      kind: unreadable\n"
        for body in ["      ranges: [{start: 1, count: 1}]\n      file: {path: /a}", "", "      ranges: []",
                     "      ranges: [{start: 1, count: 0}]", "      ranges: [{start: 1, count: 1, kind: unreadable}]",
                     "      ranges: [{start: 1}]", "      file: {path: a}", "      file: {path: /a, length: 0}",
                     "      file: {path: /a, seconds: 1}", "      file: {path: \"/a\\nb\"}", "      file: {path: \"/a\\0b\"}", "      ranges: [{start: 010, count: 1}]",
                     "      ranges: [{start: 1, count: 1}]\n      seconds: 5", "      file: {path: \"/a:b\"}",
                     "      ranges: [" + Array(repeating: "{start: 1, count: 1}", count: 257).joined(separator: ", ") + "]"] {
            guard case .invalid(step: 2, _) = problem(head + body) else { Issue.record("\(body): \(String(describing: problem(head + body)))"); continue }
        }
        #expect(problem("steps:\n  - addBadSectors:\n      kind: nope\n      ranges: [{start: 1, count: 1}]") != nil)
        #expect(problem("steps:\n  - addBadSectors: {kind: unreadable, ranges: [{start: 1, count: 1}]}\n    waitSeconds: 1") != nil)
        // The driver refuses a key the synthesized decoder would skip.
        let entry = #"{"steps":[{"addBadSectors":{"id":"\#(UUID().uuidString)","kind":"unreadable","ranges":[{"start":1,"count":1,"x":1}]}}]}"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(FaultScenario.self, from: Data(entry.utf8)) }
    }

    @Test func filesAreBytesAndRangesAreMerged() throws {
        // "é" composed and "e" with a combining accent: one string to Swift, two names to ext4.
        let draft = try FaultScenarioDraft.parse(yaml: "steps:\n  - addBadSectors: {kind: unreadable, file: {path: /f/\u{E9}}}\n"
            + "  - addBadSectors: {kind: unreadable, file: {path: /f/e\u{301}}}\n"
            + "  - addBadSectors: {kind: unreadable, ranges: [{start: 5, count: 8}, {start: 9, count: 8}]}", flushNegotiated: true)
        #expect(draft.fileSteps.map { Array($0.path.utf8) } == [Array("/f/\u{E9}".utf8), Array("/f/e\u{301}".utf8)])
        #expect(draft.fileSteps.map(\.step) == [1, 2])
        let scenario = try draft.resolved { kind, _ in BadSectorEntry(kind: kind, ranges: [.init(start: 30, count: 2), .init(start: 31, count: 4)]) }
        guard case .addBadSectors(let file) = scenario.steps[0], case .addBadSectors(let ranges) = scenario.steps[2] else {
            Issue.record("not resolved"); return
        }
        // An invalid range is refused before merging (its end would overflow).
        #expect(throws: FaultScenario.Problem.invalid(step: 1, "ranges: invalid range")) {
            _ = try draft.resolved { kind, _ in BadSectorEntry(kind: kind, ranges: [.init(start: 0, count: 1), .init(start: 1, count: .max)]) }
        }
        // What is shown is what the table keeps.
        #expect(file.ranges == [.init(start: 30, count: 5)] && ranges.ranges == [.init(start: 5, count: 12)] && ranges.sectors == 12)
    }

    @Test func checksTheTableCopy() throws {
        let disk = UUID()
        var table = BadSectorTable(diskID: disk)
        try table.add(BadSectorEntry(kind: .unreadable, ranges: [.init(start: 100, count: 10)]), capacitySectors: 1000)
        func scenario(_ ranges: [[SectorRange]]) -> FaultScenario {
            FaultScenario(steps: [.wait(seconds: 1)] + ranges.map { .addBadSectors(BadSectorEntry(kind: .writeLost, ranges: $0)) })
        }
        try scenario([[.init(start: 0, count: 100)], [.init(start: 110, count: 5)]]).checkTable(table, capacitySectors: 1000)
        // An overlap with the table, with an earlier step, and a range past the disk name the step.
        #expect(throws: FaultScenario.Problem.invalid(step: 2, "overlapping bad-sector entries")) {
            try scenario([[.init(start: 105, count: 1)]]).checkTable(table, capacitySectors: 1000)
        }
        #expect(throws: FaultScenario.Problem.invalid(step: 3, "overlapping bad-sector entries")) {
            try scenario([[.init(start: 0, count: 10)], [.init(start: 9, count: 2)]]).checkTable(table, capacitySectors: 1000)
        }
        #expect(throws: FaultScenario.Problem.invalid(step: 2, "invalid sector range")) {
            try scenario([[.init(start: 999, count: 2)]]).checkTable(table, capacitySectors: 1000)
        }
        // The copy is not kept.
        #expect(table.entries.count == 1 && table.revision == 1)
    }

    @Test func tableSizeFailsAtTheFirstStepOverTheLimit() throws {
        // A table just under 1 MiB: control characters in a label take 6 bytes each in JSON.
        var table = BadSectorTable(diskID: UUID())
        let label = String(repeating: "\u{01}", count: BadSectorEntry.maxLabelBytes)
        for i in 0..<BadSectorTable.maxEntries {
            var next = table
            try next.add(BadSectorEntry(kind: .unreadable, ranges: [.init(start: UInt64(i) * 2, count: 1)], label: label),
                         capacitySectors: 1 << 30)
            guard let data = try? BadSectorStore.encoded(next), data.count < BadSectorStore.maxFileBytes - 3000 else { break }
            table = next
        }
        let many = (0..<256).map { SectorRange(start: 1_000_000 + UInt64($0) * 2, count: 1) }
        let scenario = FaultScenario(steps: [.addBadSectors(BadSectorEntry(kind: .unreadable, ranges: many, label: label)),
                                             .addBadSectors(BadSectorEntry(kind: .unreadable, ranges: [.init(start: 0, count: 1)], label: label))])
        // Step 1 makes the file too large; step 2 also overlaps. The first failure is reported.
        #expect(throws: FaultScenario.Problem.invalid(step: 1, "bad-sector table exceeds 1 MiB")) {
            try scenario.checkTable(table, capacitySectors: 1 << 30)
        }
        // A request the driver would not read is refused before sending.
        let start = FaultScenarioStart(runID: "run", requestID: "r", scenario: FaultScenario(steps: Array(repeating: scenario.steps[0], count: 16)))
        #expect(throws: DriverControl.Failure.self) { try DriverControl.encode(.init(op: .faultScenarioStart, faultScenario: start)) }
        _ = try DriverControl.encode(.init(op: .faultScenarioStart, faultScenario: .init(runID: "run", requestID: "r", scenario: scenario)))
    }

    @Test func addsAtItsTurnAndEndsOnAFailure() {
        var state = DiskFaultState(runID: "run")
        let a = BadSectorEntry(kind: .unreadable, ranges: [.init(start: 1, count: 1)])
        let b = BadSectorEntry(kind: .unreadable, ranges: [.init(start: 2, count: 1)])
        var run = FaultScenarioRun(id: "s", scenario: FaultScenario(steps: [.addBadSectors(a), .wait(seconds: 1), .addBadSectors(b), .wait(seconds: 1)]))
        #expect(run.advance(&state, flushNegotiated: true, paused: false, now: now, date: date) == .addBadSectors(a))
        // Until the device answers, the step stays.
        #expect(run.advance(&state, flushNegotiated: true, paused: false, now: now, date: date) == .none && run.index == 0)
        run.completeAddition(failure: nil, &state, date: date)
        #expect(run.advance(&state, flushNegotiated: true, paused: false, now: now, date: date) == .none)
        #expect(run.index == 1 && run.waitUntil != nil)
        // A paused VM adds nothing.
        #expect(run.advance(&state, flushNegotiated: true, paused: true, now: now + .seconds(1), date: date) == .none && run.index == 1)
        #expect(run.advance(&state, flushNegotiated: true, paused: false, now: now + .seconds(1), date: date) == .addBadSectors(b))
        run.completeAddition(failure: "disk full", &state, date: date)
        #expect(run.result == .failed && run.failure == "disk full" && run.status(now: now).step == 3)
        #expect(state.takeEvents().last?.scenario?.result == .failed)
    }
}
