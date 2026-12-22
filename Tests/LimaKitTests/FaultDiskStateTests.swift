import Foundation
import Testing
import LimaKit

struct FaultDiskStateTests {
    private let now = ContinuousClock.now
    private let date = Date(timeIntervalSince1970: 100)

    @Test func onlySuccessfulWritesAfterArmCount() throws {
        var state = DiskFaultState(runID: "run")
        func write(success: Bool) {
            #expect(state.decide(.write, now: now, date: date) == .process)
            state.complete(.write, success: success, now: now, date: date)
        }
        write(success: true)
        let spec = DiskFaultSpec(kind: .ioError, trigger: .afterWrites(2))
        try state.arm(spec, flushNegotiated: false, now: now, date: date)
        #expect(throws: DriverControl.Failure.self) { try state.arm(spec, flushNegotiated: true, now: now, date: date) }
        write(success: false)
        write(success: true)
        #expect(state.remaining == 1)
        write(success: true)
        #expect(state.phase == .active)
        #expect(state.lastEvent?.counts.requests == 4)
        #expect(state.lastEvent?.counts.successfulWrites == 3)
        #expect(state.takeEvents().map(\.kind) == [.armed, .fired])
        for type in [FaultDiskRequest.RequestType.write, .read, .flush] {
            #expect(state.decide(type, now: now, date: date) == .ioError)
        }
        #expect(state.decide(.getID, now: now, date: date) == .process)
        #expect(state.decide(.read, now: now + .seconds(30), date: date) == .process)
        #expect(state.lastEvent?.kind == .expired)
        #expect(state.lastEvent?.counts.errors == 3)
    }

    @Test func deadlineWinsEvenWhenRequestStartedBeforeExpiry() throws {
        var state = DiskFaultState(runID: "run")
        let spec = DiskFaultSpec(kind: .hold, trigger: .afterWrites(1), seconds: 1)
        try state.arm(spec, flushNegotiated: true, now: now, date: date)
        let deadline = now + .seconds(1800)
        #expect(state.deadline == deadline)
        let before = deadline - .nanoseconds(1)
        #expect(state.decide(.write, now: before, date: date) == .process)
        state.complete(.write, success: true, now: deadline, date: date)
        #expect(state.phase == .idle)
        #expect(state.takeEvents().map(\.kind) == [.armed, .expired])
        try state.arm(spec, flushNegotiated: true, now: deadline, date: date)
        let fired = deadline + .seconds(10)
        #expect(state.decide(.write, now: fired, date: date) == .process)
        state.complete(.write, success: true, now: fired, date: date)
        #expect(state.deadline == fired + .seconds(1))
    }

    @Test func onlyGuestFlushCanCut() throws {
        var state = DiskFaultState(runID: "run")
        let spec = DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(1))
        #expect(throws: DriverControl.Failure.self) { try state.arm(spec, flushNegotiated: false, now: now, date: date) }
        // Without FLUSH an afterFlushes trigger could never fire, whatever the kind.
        #expect(throws: DriverControl.Failure.self) {
            try state.arm(.init(kind: .hold, trigger: .afterFlushes(1)), flushNegotiated: false, now: now, date: date)
        }
        try state.arm(spec, flushNegotiated: true, now: now, date: date)
        #expect(state.decide(.flush, now: now, date: date) == .process)
        state.complete(.flush, success: false, now: now, date: date)
        state.recordHostError(.sync, errno: 5, date: date)
        #expect(state.lastEvent?.hostError?.errno == 5)
        #expect(state.decide(.write, now: now, date: date) == .process)
        state.complete(.write, success: true, now: now, date: date)
        #expect(state.remaining == 1)
        #expect(state.decide(.flush, now: now, date: date) == .process)
        #expect(state.complete(.flush, success: true, now: now, date: date) == .checkCut)
        state.commitCut(now: now, date: date)
        state.recordPowerCut(droppedBytes: 0, pressureFlushes: 2, date: date)
        #expect(state.lastEvent?.counts.lastSuccessfulFlush == 3)
        #expect(state.lastEvent?.counts.successfulFlushes == 1)
        #expect(state.lastEvent?.pressureFlushes == 2)
        #expect(state.lastEvent?.droppedBytes == 0)
        state.clear(now: now, date: date)
        state.reset(date: date)
        state.stop(now: now, date: date)
        #expect(state.decide(.getID, now: now, date: date) == .cut)
        state.recordPowerCut(droppedBytes: 10, pressureFlushes: 2, date: date)
        #expect(state.takeEvents().map(\.kind) == [.armed, .hostIOError, .fired, .powerCut])
        #expect(state.takeEvents().isEmpty)
    }

    @Test func immediateCutAndNormalStopAreMutuallyExclusive() throws {
        var state = DiskFaultState(runID: "run")
        let spec = DiskFaultSpec(kind: .powerCut)
        var stopped = state
        stopped.stop(now: now, date: date)
        #expect(throws: DriverControl.Failure.self) { try stopped.arm(spec, flushNegotiated: true, now: now, date: date) }
        #expect(try state.arm(spec, flushNegotiated: true, now: now, date: date) == .checkCut)
        state.commitCut(now: now, date: date)
        #expect(state.deadline == nil)
        #expect(state.phase == .cut)
    }

    @Test func failedStopAllowsArmingAgain() throws {
        var state = DiskFaultState(runID: "run")
        let spec = DiskFaultSpec(kind: .ioError)
        try state.arm(spec, flushNegotiated: true, now: now, date: date)
        state.stop(now: now, date: date)
        #expect(throws: DriverControl.Failure.self) { try state.arm(spec, flushNegotiated: true, now: now, date: date) }
        state.cancelStop()
        #expect(state.phase == .idle)
        try state.arm(spec, flushNegotiated: true, now: now, date: date)
        #expect(state.phase == .active)
    }

    @Test(arguments: ["clear", "expire", "stop", "reset"], [DiskFaultSpec.Kind.hold, .delay])
    func heldRequestsLeaveOnce(_ reason: String, _ kind: DiskFaultSpec.Kind) throws {
        var state = DiskFaultState(runID: "run")
        let spec = DiskFaultSpec(kind: kind)
        let waits: DiskFaultState.Decision = kind == .hold ? .hold : .delay(until: now + .milliseconds(100))
        try state.arm(spec, flushNegotiated: true, now: now, date: date)
        #expect(state.decide(.flush, now: now, date: date) == waits)
        #expect(state.decide(.getID, now: now, date: date) == .process)
        state.complete(.getID, success: true, now: now, date: date)
        #expect(state.decide(.write, now: now, date: date) == waits)
        switch reason {
        case "clear": state.clear(now: now, date: date)
        case "expire": state.expire(now: now + .seconds(30), date: date)
        case "stop": state.stop(now: now, date: date)
        default: state.reset(date: date)
        }
        #expect(state.phase == .idle)
        #expect((kind == .hold ? state.lastEvent?.counts.held : state.lastEvent?.counts.delayed) == 2)
        #expect(state.takeHeldAction() == (reason == "reset" ? .drop : .release))
        if reason != "reset" {
            state.complete(.flush, success: true, number: 1, now: now, date: date)
            #expect(state.counts.lastSuccessfulFlush == 1)
            #expect(throws: DriverControl.Failure.self) { try state.arm(spec, flushNegotiated: true, now: now, date: date) }
            state.complete(.write, success: false, number: 3, now: now, date: date)
            #expect(state.pending == 0)
        } else {
            #expect(state.pending == 0)
            #expect(state.lastEvent?.kind == .endedByReset)
        }
        state.clear(now: now, date: date)
        state.expire(now: now + .seconds(60), date: date)
        state.reset(date: date)
        #expect(state.takeHeldAction() == nil)
        #expect(state.takeEvents().count == 3)
        if reason != "stop" { try state.arm(spec, flushNegotiated: true, now: now, date: date) }
    }

    @Test func delayGivesEachRequestItsOwnDeadline() throws {
        var state = DiskFaultState(runID: "run")
        try state.arm(.init(kind: .delay, seconds: 1, delayMilliseconds: 200), flushNegotiated: true, now: now, date: date)
        #expect(state.decide(.read, now: now, date: date) == .delay(until: now + .milliseconds(200)))
        #expect(state.decide(.write, now: now + .milliseconds(10), date: date) == .delay(until: now + .milliseconds(210)))
        #expect(state.decide(.getID, now: now + .milliseconds(20), date: date) == .process)
        state.complete(.getID, success: true, now: now + .milliseconds(20), date: date)
        #expect(state.pending == 2)
        // Due while the fault is still active.
        state.complete(.read, success: true, number: 1, now: now + .milliseconds(200), date: date)
        state.complete(.write, success: true, number: 2, now: now + .milliseconds(210), date: date)
        #expect(state.pending == 0)
        #expect(state.takeHeldAction() == nil)
        // Never past the end of the fault.
        #expect(state.decide(.flush, now: now + .milliseconds(900), date: date) == .delay(until: now + .seconds(1)))
        #expect(state.decide(.read, now: now + .milliseconds(950), date: date) == .delay(until: now + .seconds(1)))
        #expect(state.counts.delayed == 4)
        // The fault ends and releases both; the flush keeps its own request number.
        state.expire(now: now + .seconds(1), date: date)
        #expect(state.takeHeldAction() == .release)
        state.complete(.flush, success: true, number: 4, now: now + .seconds(1), date: date)
        state.complete(.read, success: true, number: 5, now: now + .seconds(1), date: date)
        #expect(state.counts.lastSuccessfulFlush == 4)
        #expect(state.pending == 0)
        #expect(state.decide(.read, now: now + .seconds(2), date: date) == .process)
        #expect(state.lastEvent?.fault?.delayMilliseconds == 200)
    }

    @Test func resetCancelsArmedFaultAndOverridesPendingRelease() throws {
        var state = DiskFaultState(runID: "run")
        try state.arm(.init(kind: .powerCut, trigger: .afterWrites(1)), flushNegotiated: true, now: now, date: date)
        state.reset(date: date)
        #expect(state.lastEvent?.kind == .endedByReset)
        try state.arm(.init(kind: .hold), flushNegotiated: true, now: now, date: date)
        #expect(state.decide(.read, now: now, date: date) == .hold)
        state.clear(now: now, date: date)
        state.reset(date: date)
        #expect(state.takeHeldAction() == .drop)
        #expect(state.takeHeldAction() == nil)
    }
}
