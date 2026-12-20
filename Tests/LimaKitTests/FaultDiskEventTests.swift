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
}
