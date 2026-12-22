import Foundation
import Testing
@testable import AgentKit
@testable import LimaKit

@Suite struct FaultInspectionTests {
    private let disk = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let date = Date(timeIntervalSince1970: 1_790_000_000)

    private func status(_ state: inout DiskFaultState, flush: Bool = true) -> FaultDiskStatus {
        var status = state.status(cache: FaultDiskCache(), flushNegotiated: flush, now: .now, date: date)
        status.badSectors = BadSectorSummary(diskID: disk, revision: 1, entries: 1, stats: BadSectorStats())
        return status
    }

    private func table(_ entries: [BadSectorEntry]) throws -> BadSectorTable {
        var table = BadSectorTable(diskID: disk)
        for entry in entries { try table.add(entry, capacitySectors: 1 << 22) }
        return table
    }

    @Test func aVMWithoutTheDiskSaysSoAndOneThatDoesNotAnswerIsUnknown() {
        #expect(FaultInspection(name: "a", diskID: nil, bytes: nil, state: .stopped).details(limit: 20).contains("none\t"))
        // The disk of this run may be one the settings no longer name.
        let silent = FaultInspection(name: "a", diskID: nil, bytes: nil, state: .noAnswer).details(limit: 20)
        #expect(!silent.contains("none\tthe VM") && silent.contains("unknown; ask again") && silent.contains("badSectors\tunknown"))
    }

    @Test func aRefusalMeansNoDiskOnlyFromAStartedVM() {
        func state(_ vm: String?, disk attached: Bool?, configured: Bool = true, _ reason: String = "unknown request") -> FaultInspection.State {
            .refused(reason, status: .init(ok: true, state: vm, faultDisk: attached), diskID: configured ? disk : nil)
        }
        #expect(state("none", disk: false) == .noAnswer)
        #expect(FaultInspection.State.refused("unknown request", status: nil, diskID: disk) == .noAnswer)
        #expect(state("running", disk: false) == .notAttached)
        #expect(state("running", disk: true, "the VM has no fault disk") == .noAnswer)
        // Before bad sectors: attached, though the settings may no longer name it. Before fault disks: no field.
        #expect(state("running", disk: true, configured: false) == .oldDriver)
        #expect(state("running", disk: nil) == .oldDriver && state("running", disk: nil, configured: false) == .notAttached)
        let old = FaultInspection(name: "a", diskID: nil, bytes: nil, state: .oldDriver).details(limit: 20)
        #expect(!old.contains("none\tthe VM") && old.contains("older HanaLima's driver"))
    }

    @Test func whatCannotBeReadIsNotNone() {
        let vm = FaultInspection(name: "a", diskID: disk, bytes: nil, state: .stopped, events: nil)
        #expect(vm.details(limit: 20).contains("events\tunknown") && vm.details(limit: 20).contains("file is missing"))
        #expect(FaultInspection.reason("open /Users/me/.lima/a: denied") == "the reason is in the app's Faults tab")
        #expect(FaultInspection.reason("sectors\toverlap") == "sectors overlap")
    }

    @Test func everyStateButAttachedAndStoppedCarriesWhatToDo() {
        for (state, words) in [(FaultInspection.State.notAttached, "stop and start the VM"), (.oldDriver, "older HanaLima's driver")] {
            #expect(FaultInspection(name: "a", diskID: disk, bytes: 1 << 31, state: state).details(limit: 20).contains(words))
            #expect(FaultInspection(name: "a", diskID: disk, bytes: nil, state: state).details(limit: 20).contains("device_in_settings\t"))
        }
        let stopped = FaultInspection(name: "a", diskID: disk, bytes: 1 << 31, state: .stopped).details(limit: 20)
        #expect(stopped.contains("a\tstopped\t2\t-\t-\t-") && stopped.contains("/dev/disk/by-id/virtio-hlfault-111111112222"))
    }

    @Test func anArmedLyingCutIsDescribedInAStepsWords() throws {
        var state = DiskFaultState(runID: "r")
        _ = try state.arm(.init(kind: .powerCut, trigger: .afterFlushes(20), lieOnFlush: .init(keepPercent: 50, seed: 7)),
                          flushNegotiated: true, now: .now, date: date)
        let text = FaultInspection(name: "a", diskID: disk, bytes: 1 << 31, state: .attached(status(&state)),
                                   events: state.takeEvents().reversed()).details(limit: 20)
        #expect(FaultInspection(name: "a", diskID: disk, bytes: nil, state: .stopped).details(limit: 1).contains("events\tnone"))
        let words = "kind=powerCut afterFlushes=20 lieOnFlush.keepPercent=50 seed=7"
        #expect(text.contains("fault\tarmed\t\(words)\ttriggerIn=20\tendsInSeconds="))
        #expect(text.contains("\tarmed\t\(words); requests=0"))
    }

    @Test func aDiskTakenOffLeavesItsEvents() throws {
        var state = DiskFaultState(runID: "r")
        _ = try state.arm(.init(kind: .powerCut), flushNegotiated: true, now: .now, date: date)
        let vm = FaultInspection(name: "a", diskID: nil, bytes: nil, state: .stopped, events: state.takeEvents().reversed())
        #expect(vm.details(limit: 20).contains("none\tthe VM") && vm.details(limit: 20).contains("\tr\tfired\tkind=powerCut"))
        #expect(FaultInspection(name: "a", diskID: nil, bytes: nil, state: .stopped, events: nil).details(limit: 20).contains("events\tunknown"))
    }

    @Test func aFlushSyncedButNotAnsweredIsShown() throws {
        var state = DiskFaultState(runID: "r")
        _ = state.decide(.flush, now: .now, date: date)
        state.complete(.flush, success: false, synced: true, now: .now, date: date)
        let text = FaultInspection(name: "a", diskID: disk, bytes: nil, state: .attached(status(&state))).details(limit: 20)
        #expect(text.contains("lastSuccessfulFlush=none lastSyncedFlush=1"))
    }

    @Test func aSuccessWithoutASyncIsNoneOnlyWhenFlushesLied() throws {
        // Records from before the lying cut have no lastSyncedFlush, though their flushes were synced.
        func event(lied: Int) throws -> DiskFaultEvent {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(DiskFaultEvent.self, from: Data("""
                {"runID":"r","date":"2026-12-22T00:00:00Z","kind":"powerCut","pressureFlushes":3,"armedCache":{"dirtyBytes":0,"pressureFlushes":1},
                 "counts":{"requests":9,"successfulWrites":4,"successfulFlushes":2,"lastSuccessfulFlush":8,"errors":0,"held":0,"liedFlushes":\(lied)}}
                """.utf8))
        }
        func text(_ event: DiskFaultEvent) -> String {
            FaultInspection(name: "a", diskID: disk, bytes: nil, state: .stopped, events: [event]).details(limit: 1)
        }
        #expect(try text(event(lied: 0)).contains("lastSyncedFlush=unknown"))
        #expect(try text(event(lied: 2)).contains("lastSyncedFlush=none"))
        #expect(try text(event(lied: 2)).contains("cacheFullWriteBacks=3 sinceArmed=2"))
    }

    @Test func aDiskTheSettingsNoLongerNameIsReported() {
        var state = DiskFaultState(runID: "r")
        let text = FaultInspection(name: "a", diskID: nil, bytes: 1 << 31, state: .attached(status(&state, flush: false))).details(limit: 20)
        #expect(text.contains("won't attach this disk") && text.contains("hlfault-111111112222") && text.contains("didn't negotiate FLUSH"))
    }

    @Test func guestPathsStayOutAndLongListsAreCut() throws {
        let many = (0..<10).map { SectorRange(start: UInt64($0 * 10), count: 2) }
        let table = try table([BadSectorEntry(kind: .unreadable, ranges: many, label: "/srv/secret/ledger.db"),
                               BadSectorEntry(kind: .writeLost, ranges: [SectorRange(start: 5000, count: 1)])])
        let vm = FaultInspection(name: "a", diskID: disk, bytes: 1 << 31, state: .stopped, table: table)
        let text = vm.details(limit: 1)
        #expect(!text.contains("ledger") && text.contains("entries=2\trevision=2") && text.contains("next\t1"))
        #expect(text.contains("unreadable\t20\t0+2,10+2") && text.contains(",… 2 more") && !text.contains("writeLost"))
        let rest = vm.details(limit: 1, offset: 1)
        #expect(rest.contains("writeLost\t1\t5000+1") && !rest.contains("next\t") && !rest.contains("events"))
        #expect(!vm.details(limit: 100, offset: .max).contains("next\t"))
        #expect(vm.row == "a\tstopped\t2\t-\t-\t2")
    }

    @Test func aScenarioShowsItsStepAndResult() {
        var state = DiskFaultState(runID: "r")
        var run = FaultScenarioRun(id: "s1", scenario: FaultScenario(steps: [.wait(seconds: 5)]))
        let now = ContinuousClock.now
        run.advance(&state, flushNegotiated: true, paused: false, now: now, date: date)
        var running = status(&state)
        running.scenario = run.status(now: now)
        #expect(FaultInspection(name: "a", diskID: disk, bytes: nil, state: .attached(running)).details(limit: 20)
            .contains("scenario\ts1\trunning step 1/1\twaitSeconds=5"))
        run.advance(&state, flushNegotiated: true, paused: false, now: now + .seconds(6), date: date)
        let events = FaultInspection(name: "a", diskID: disk, bytes: nil, state: .stopped, events: state.takeEvents().reversed()).details(limit: 20)
        #expect(events.contains("scenarioEnded\tscenario=s1 step=1/1 result=finished"))
    }
}
