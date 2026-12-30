import Foundation
import Testing
@testable import LimaKit

@Suite struct PerformanceTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func reading(pid: Int32 = 10, start: UInt64 = 1, cpu: Double, read: UInt64 = 0, written: UInt64 = 0,
                         footprint: UInt64 = 500) -> VMProcess.Reading {
        VMProcess.Reading(pid: pid, start: start, cpuSeconds: cpu, footprint: footprint, diskRead: read, diskWritten: written)
    }

    @Test func ratesComeFromTheDifferenceOfTwoReadings() {
        var history = PerformanceHistory()
        history.add(reading(cpu: 10), cpus: 2, at: t0)
        #expect(history.host.isEmpty)
        #expect(history.footprint == 500)
        // 2 s of CPU time in 2 s on 2 virtual CPUs: half of them busy.
        history.add(reading(cpu: 12, read: 2000, written: 4000), cpus: 2, at: t0 + 2)
        #expect(history.host.count == 1)
        #expect(history.host[0].cpuPercent == 50)
        #expect(history.host[0].readRate == 1000)
        #expect(history.host[0].writeRate == 2000)
        #expect(history.knownProcess?.pid == 10)
        #expect(history.currentHost(at: t0 + 5) != nil)
        #expect(history.currentHost(at: t0 + 30) == nil)
    }

    @Test func cpuIsClampedToAllVirtualCPUs() {
        var history = PerformanceHistory()
        history.add(reading(cpu: 0), cpus: 1, at: t0)
        // The process also runs VZ's own threads, so it can use more than the guest's CPUs.
        history.add(reading(cpu: 3), cpus: 1, at: t0 + 2)
        #expect(history.host[0].cpuPercent == 100)
    }

    @Test func aGapOrANewProcessStartsAnotherLine() {
        var history = PerformanceHistory()
        history.add(reading(cpu: 0), cpus: 1, at: t0)
        history.add(reading(cpu: 1), cpus: 1, at: t0 + 2)
        // Too long since the last reading (the Mac slept, the app was busy): no rate over the gap.
        history.add(reading(cpu: 2), cpus: 1, at: t0 + 60)
        #expect(history.host.count == 1)
        history.add(reading(cpu: 3), cpus: 1, at: t0 + 62)
        history.add(GuestMemory.Reading(total: 10, available: 4), at: t0 + 62)
        #expect(history.host.map(\.run) == [1, 2])
        // The same pid, another process (restarted): its counters start over.
        history.add(reading(start: 2, cpu: 0.5), cpus: 1, at: t0 + 64)
        history.add(reading(start: 2, cpu: 1.5), cpus: 1, at: t0 + 66)
        // Another boot: the last one's readings are dropped, the memory's too.
        #expect(history.host.map(\.run) == [3])
        #expect(history.host[0].cpuPercent == 50)
        #expect(history.memory.isEmpty)
    }

    @Test func aMissingReadingForgetsTheProcess() {
        var history = PerformanceHistory()
        history.add(reading(cpu: 0), cpus: 1, at: t0)
        history.add(nil, cpus: 1, at: t0 + 2)
        #expect(history.footprint == nil)
        #expect(history.knownProcess == nil)
        history.add(reading(cpu: 5), cpus: 1, at: t0 + 4)
        #expect(history.host.isEmpty)
    }

    @Test func oldPointsAreDropped() {
        var history = PerformanceHistory()
        for step in 0...200 {
            history.add(reading(cpu: Double(step)), cpus: 4, at: t0 + Double(step * 2))
            history.add(GuestMemory.Reading(total: 1000, available: 400), at: t0 + Double(step * 2))
        }
        let oldest = t0 + 400 - PerformanceHistory.span
        #expect(history.host.first!.time >= oldest)
        #expect(history.memory.first!.time >= oldest)
        #expect(history.host.count == 151)
        #expect(Set(history.memory.map(\.run)) == [0])
    }

    @Test func aClockSetBackStartsOver() {
        var history = PerformanceHistory()
        history.add(reading(cpu: 0), cpus: 1, at: t0)
        history.add(reading(cpu: 1), cpus: 1, at: t0 + 2)
        history.add(GuestMemory.Reading(total: 10, available: 4), at: t0 + 2)
        #expect(history.currentMemory(at: t0 - 100) == nil)
        // Each series starts over by its own readings: the two arrive from different threads,
        // and a host reading taken a moment before a memory one must not empty the history.
        history.add(reading(cpu: 1.5), cpus: 1, at: t0 + 2.5)
        history.add(GuestMemory.Reading(total: 10, available: 4), at: t0 + 4.002)
        history.add(reading(cpu: 2), cpus: 1, at: t0 + 4)
        #expect(history.host.count == 3)
        #expect(history.memory.count == 2)
        history.add(GuestMemory.Reading(total: 10, available: 5), at: t0 - 100)
        #expect(history.memory.map(\.used) == [5])
        history.add(reading(cpu: 2), cpus: 1, at: t0 - 98)
        history.add(reading(cpu: 3), cpus: 1, at: t0 - 96)
        #expect(history.host.count == 1)
    }

    @Test func memoryLines() {
        let reading = GuestMemory.reading(fromLine: "hanalima-mem 990000 880000")
        #expect(reading == GuestMemory.Reading(total: 990000 * 1024, available: 880000 * 1024))
        #expect(reading?.used == 110000 * 1024)
        #expect(GuestMemory.reading(fromLine: "hanalima-mem 100 200") == nil)
        #expect(GuestMemory.reading(fromLine: "hanalima-mem 0 0") == nil)
        #expect(GuestMemory.reading(fromLine: "hanalima-mem x 1") == nil)
        #expect(GuestMemory.reading(fromLine: "MemTotal: 100 kB") == nil)
        #expect(GuestMemory.reading(fromLine: "") == nil)
    }

    @Test func memoryGapStartsAnotherLine() {
        var history = PerformanceHistory()
        history.add(GuestMemory.Reading(total: 10, available: 4), at: t0)
        history.add(GuestMemory.Reading(total: 10, available: 5), at: t0 + 2)
        history.add(GuestMemory.Reading(total: 10, available: 6), at: t0 + 40)
        #expect(history.memory.map(\.run) == [0, 0, 1])
        #expect(history.memory.map(\.used) == [6, 5, 4])
        // A guest that prints faster than the script should: the extra lines are dropped.
        for step in 1...50 { history.add(GuestMemory.Reading(total: 10, available: 1), at: t0 + 40 + Double(step) / 100) }
        #expect(history.memory.count == 3)
        #expect(history.currentMemory(at: t0 + 45)?.used == 4)
        #expect(history.currentMemory(at: t0 + 60) == nil)
    }

    @Test func aGuestClockSleepsLess() {
        #expect(GuestMemory.script(clockDivisor: 2).contains("sleep 1.0 ||") && GuestMemory.script(clockDivisor: 10).contains("sleep 0.2 ||"))
    }

    @Test func theScriptReadsThisMachinesKindOfFile() throws {
        // awk's part of the script, on a meminfo as Linux prints it.
        let file = FileManager.default.temporaryDirectory.appending(path: "hanalima-meminfo-\(UUID().uuidString)")
        try "MemTotal:         990404 kB\nMemFree:          700000 kB\nMemAvailable:     880120 kB\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let script = GuestMemory.script().replacingOccurrences(of: "/proc/meminfo", with: file.path)
            .replacingOccurrences(of: "-lt \(GuestMemory.readingsPerRun)", with: "-lt 1")
            .replacingOccurrences(of: "sleep \(GuestMemory.interval)", with: "true")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(GuestMemory.reading(fromLine: output.trimmingCharacters(in: .newlines))
            == GuestMemory.Reading(total: 990404 * 1024, available: 880120 * 1024))
    }

    @Test func thisProcessCanBeRead() {
        let reading = VMProcess.reading(pid: getpid())
        #expect(reading != nil)
        #expect((reading?.cpuSeconds ?? 0) > 0)
        #expect((reading?.footprint ?? 0) > 0)
        #expect(VMProcess.reading(pid: 0x7fff_fff0) == nil)
    }
}
