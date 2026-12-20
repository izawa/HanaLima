import Foundation
import Testing
import LimaKit

struct FaultDiskControlTests {
    private let spec = DiskFaultSpec(kind: .hold, trigger: .afterWrites(2))

    @Test func wrongRunCannotArmClearOrReadCachedReply() throws {
        var control = FaultDiskControl(runID: "current")
        let request = FaultDiskArm(runID: "current", requestID: "id", fault: spec)
        let stale = FaultDiskArm(runID: "previous", requestID: "id", fault: spec)
        let empty = FaultDiskArm(runID: "current", requestID: "", fault: spec)
        let ok = DriverControl.Response(ok: true)
        #expect(control.arm(request) { ok } == ok)
        for invalid in [stale, empty] {
            let refusal = control.arm(invalid) {
                Issue.record("Unexpected arm")
                return ok
            }
            #expect(!refusal.ok)
        }
        try control.validate(.init(runID: "current"))
        #expect(throws: DriverControl.Failure.self) { try control.validate(.init(runID: "previous")) }
    }

    @Test func replaysSuccessAndFailureUntilEviction() {
        var control = FaultDiskControl(runID: "run")
        func arm(_ id: Int, fault: DiskFaultSpec, reply: DriverControl.Response) -> DriverControl.Response {
            control.arm(.init(runID: "run", requestID: String(id), fault: fault)) { reply }
        }
        let ok = DriverControl.Response(ok: true)
        let failure = DriverControl.Response.failure("busy")
        #expect(arm(0, fault: spec, reply: ok) == ok)
        #expect(arm(1, fault: spec, reply: failure) == failure)
        for i in 2..<16 { #expect(arm(i, fault: spec, reply: ok) == ok) }
        #expect(arm(0, fault: .init(kind: .powerCut), reply: failure) == ok)
        #expect(arm(1, fault: spec, reply: ok) == failure)
        #expect(arm(16, fault: spec, reply: ok) == ok)
        // Evicted, but still never run again in this run.
        #expect(arm(0, fault: .init(kind: .powerCut), reply: ok) == .failure("this request was already handled"))
        control = FaultDiskControl(runID: "next")
        let request = FaultDiskArm(runID: "next", requestID: "1", fault: spec)
        #expect(control.arm(request) { ok } == ok)
    }

    @Test func wireCompatibilityAndStatus() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let arm = FaultDiskArm(runID: "run", requestID: "id", fault: spec)
        let clear = FaultDiskClear(runID: "run")
        for request in [DriverControl.Request(op: .faultArm, faultArm: arm), .init(op: .faultStatus),
                        .init(op: .faultClear, faultClear: clear)] {
            let decoded = try decoder.decode(DriverControl.Request.self, from: encoder.encode(request))
            #expect(decoded.op == request.op)
            #expect(decoded.faultArm == request.faultArm)
            #expect(decoded.faultClear == request.faultClear)
        }
        let legacy = try decoder.decode(DriverControl.Response.self, from: Data(#"{"ok":true,"state":"running"}"#.utf8))
        #expect(legacy.faultStatus == nil)
        #expect(try encoder.encode(DriverControl.Request(op: .status)) == Data(#"{"op":"status"}"#.utf8))

        var state = DiskFaultState(runID: "run")
        let now = ContinuousClock.now
        let date = Date(timeIntervalSince1970: 100)
        try state.arm(spec, flushNegotiated: true, now: now, date: date)
        let status = state.status(cache: .init(), flushNegotiated: true, now: now + .milliseconds(1500), date: date)
        #expect(status.phase == .armed)
        #expect(status.remaining == 2)
        #expect(status.remainingSeconds == 1799)
        #expect(status.lastEvent?.kind == .armed)
        let response = DriverControl.Response(ok: true, faultStatus: status)
        #expect(try decoder.decode(DriverControl.Response.self, from: encoder.encode(response)) == response)
        let expired = state.status(cache: .init(), flushNegotiated: true, now: now + .seconds(1800), date: date)
        #expect(expired.phase == .idle)
        #expect(expired.remainingSeconds == nil)
        #expect(expired.lastEvent?.kind == .expired)
    }
}
