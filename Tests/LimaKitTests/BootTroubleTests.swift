import Foundation
import Testing
@testable import LimaKit

@Suite struct BootTroubleTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func sample(_ cpus: [Double], readMB: Double, pid: Int32 = 10, start: UInt64 = 1) -> StallWatch.Sample {
        .init(process: .init(pid: pid, start: start, cpuSeconds: cpus.reduce(0, +), footprint: 0,
                             diskRead: UInt64(readMB * 1e6), diskWritten: 0), cpus: cpus)
    }

    /// Readings 5 s apart, as the app takes them.
    private func watch(_ samples: [StallWatch.Sample?], every: TimeInterval = 5, tellsBootMenu: Bool = true) -> [Bool] {
        var watch = StallWatch(tellsBootMenu: tellsBootMenu)
        return samples.enumerated().map { i, sample in
            watch.add(sample, at: t0 + Double(i) * every)
            return watch.isStalled
        }
    }

    @Test func aBootOnOneSpinningCPUIsStalledAfterTenSeconds() {
        #expect(watch([sample([3, 0], readMB: 23.5), sample([8, 0], readMB: 23.5), sample([13, 0], readMB: 23.5)]) == [false, false, true])
    }

    @Test func aGuestClockTakesLonger() {
        var watch = StallWatch(tellsBootMenu: true, clockDivisor: 10)
        let stalled = (0...20).map { i in
            watch.add(sample([Double(i) * 5, 0], readMB: 23.5), at: t0 + Double(i) * 5)
            return watch.isStalled
        }
        #expect(stalled.firstIndex(of: true) == 20)
    }

    @Test func aBootMenuOrAGoodBootIsNot() {
        #expect(watch((0..<8).map { sample([Double($0) * 5, 0], readMB: 5.8) }).allSatisfy { !$0 })
        #expect(watch((0..<8).map { sample([Double($0) * 5, 0.4], readMB: 140) }).allSatisfy { !$0 })
        // Its first CPU idles: waiting for something.
        #expect(watch((0..<8).map { sample([1 + Double($0) * 0.1, 0], readMB: 23.5) }).allSatisfy { !$0 })
    }

    /// Lima's vz: what the Mac's cache gives isn't counted.
    @Test func withoutCountedReadsTheAmountSaysNothing() {
        #expect(watch((0..<3).map { sample([Double($0) * 5, 0], readMB: 1.1) }, tellsBootMenu: false).last == true)
    }

    @Test func oneCPUCannotBeTold() {
        #expect(watch((0..<8).map { sample([Double($0) * 5], readMB: 23.5) }).allSatisfy { !$0 })
    }

    @Test func progressTakesItBack() {
        let stuck = [sample([3, 0], readMB: 23.5), sample([8, 0], readMB: 23.5), sample([13, 0], readMB: 23.5)]
        #expect(watch(stuck + [sample([18, 0.2], readMB: 23.5)]).last == false)
        #expect(watch(stuck + [sample([18, 0], readMB: 60)]).last == false)
        #expect(watch(stuck + [sample([18, 0], readMB: 23.5, pid: 11)]).last == false)
        #expect(watch(stuck + [nil]).last == false)
        // Even in a reading taken right after the last one.
        var watch = StallWatch(tellsBootMenu: true)
        for (i, one) in stuck.enumerated() { watch.add(one, at: t0 + Double(i) * 5) }
        #expect(watch.isStalled)
        watch.add(sample([13.1, 0], readMB: 23.5), at: t0 + 10.1)
        #expect(watch.isStalled)
        watch.add(sample([13.2, 0.1], readMB: 23.5), at: t0 + 10.2)
        #expect(!watch.isStalled)
    }

    @Test func aSleepingMacIsNoStall() {
        // 60 s on the clock, 5 s of CPU time.
        #expect(watch([sample([3, 0], readMB: 23.5), sample([8, 0], readMB: 23.5)], every: 60).last == false)
    }

    private func saysDied(_ log: Data) -> Bool {
        var chunks = [log]
        return BootTrouble.saysDied(LogLines { chunks.popLast() })
    }

    @Test func onlyLimasOwnLineSaysItDied() {
        let line = #"{"level":"debug","msg":"[VZ] - vm state change: `VirtualMachineStateError`","time":"2026-12-29T10:38:05+09:00"}"#
        #expect(saysDied(Data("{\"level\":\"info\",\"msg\":\"x\"}\n\(line)\n".utf8)))
        let quoted = #"{"level":"info","msg":"[cloud-init] [VZ] - vm state change: `VirtualMachineStateError`"}"#
        #expect(!saysDied(Data(quoted.utf8)))
        #expect(!saysDied(Data()))
    }

    @Test func onlyTheDriversOwnErrorEndsAStart() {
        let error = "rpc error: code = Internal desc = the guest stopped before it was ready"
        let setup = #"[hostagent] time="2026-12-30T10:43:50+09:00" level=error msg="Failed to perform additional setup for SSH" error=""#
        #expect(BootTrouble.driverEndedStart(setup + error + "\"") == "")
        #expect(BootTrouble.driverEndedStart("[hostagent] " + error) == "")
        #expect(BootTrouble.driverEndedStart(setup + error + ": the slow clock can't be used: x\"") == "the slow clock can't be used: x")
        #expect(BootTrouble.driverEndedStart("[hostagent] Driver stopped due to error: `the guest stopped before it was ready: the guest's clock can't be set: x`") == "the guest's clock can't be set: x")
        // What the guest sends or prints, in Lima's lines.
        for quoted in ["[hostagent] received error from the guest: `\(error)`", "[cloud-init] [hostagent] \(error)",
                       "[hostagent] failed to execute script: stdout=\"\(error)\"", "\(error)"] {
            #expect(BootTrouble.driverEndedStart(quoted) == nil)
        }
    }
}
