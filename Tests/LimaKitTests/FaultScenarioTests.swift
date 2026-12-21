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
        #expect(run.advance(&state, flushNegotiated: true, paused: false, now: later, date: date) == .process)
        #expect(run.result == result && state.phase == .idle)
        #expect(state.takeEvents().last?.scenario?.result == result)
    }

    @Test func pausedRunStartsNoNewStep() throws {
        var state = DiskFaultState(runID: "run")
        var run = FaultScenarioRun(id: "s", scenario: FaultScenario(steps: [.wait(seconds: 1), .fault(.init(kind: .powerCut))]))
        run.advance(&state, flushNegotiated: true, paused: false, now: now, date: date)
        #expect(run.advance(&state, flushNegotiated: true, paused: true, now: now + .seconds(5), date: date) == .process)
        #expect(run.index == 0 && state.phase == .idle)
        #expect(run.advance(&state, flushNegotiated: true, paused: false, now: now + .seconds(5), date: date) == .cut)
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
}
