import Foundation
import Testing
@testable import LimaKit

struct FaultDiskEventTests {
    @Test func oneLinePerEvent() throws {
        var counts = DiskFaultEvent.Counts()
        counts.requests = 11
        counts.successfulWrites = 5
        counts.successfulFlushes = 2
        counts.lastSuccessfulFlush = 9
        for kind in [DiskFaultEvent.Kind.armed, .fired, .cleared, .expired, .endedByReset, .powerCut, .hostIOError] {
            let event = DiskFaultEvent(runID: "run", date: Date(timeIntervalSince1970: 100), kind: kind,
                                       fault: .init(kind: .powerCut, trigger: .afterWrites(5)), counts: counts,
                                       droppedBytes: kind == .powerCut ? 512 : nil, pressureFlushes: kind == .powerCut ? 3 : nil,
                                       hostError: kind == .hostIOError ? .init(operation: .sync, errno: 5) : nil)
            let line = try JSONEncoder().encode(event)
            #expect(!line.contains(10))
            #expect(try JSONDecoder().decode(DiskFaultEvent.self, from: line) == event)
        }
    }

    /// The end wins over the start; another scenario's end isn't taken for it.
    @Test func aScenarioIsFoundByItsID() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "hanalima-events-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        func line(_ kind: DiskFaultEvent.Kind, _ scenario: DiskFaultEvent.ScenarioInfo?) throws -> Data {
            var event = DiskFaultEvent(runID: "run", date: Date(timeIntervalSince1970: 100), kind: kind, fault: nil, counts: .init(),
                                       droppedBytes: nil, pressureFlushes: nil, hostError: nil)
            event.scenario = scenario
            return try encoder.encode(event) + [10]
        }
        var data = try line(.scenarioStarted, .init(id: "a", step: 0, total: 2))
            + line(.scenarioEnded, .init(id: "a", step: 2, total: 2, result: .powerCut))
            + line(.scenarioStarted, .init(id: "b", step: 0, total: 1))
        for _ in 0..<200 { data += try line(.sectorsFirstHit, nil) }
        try data.write(to: dir.appending(path: DiskFaultEvent.logName))
        #expect(DiskFaultEvent.lastRecord(ofScenario: "a", instanceDir: dir)?.result == .powerCut)
        let b = DiskFaultEvent.lastRecord(ofScenario: "b", instanceDir: dir)
        #expect(b != nil && b?.result == nil)
        #expect(DiskFaultEvent.lastRecord(ofScenario: "c", instanceDir: dir) == nil)
    }
}
