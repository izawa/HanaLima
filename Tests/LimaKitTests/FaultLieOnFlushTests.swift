import Foundation
import Testing
import LimaKit

/// The flush-lying power cut (docs/27 chapter 13), stage 8A: lie, then drop everything at the cut.
struct FaultLieOnFlushTests {
    private let now = ContinuousClock.now
    private let date = Date(timeIntervalSince1970: 100)
    private let lie = DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(2), lieOnFlush: .init())

    private func decode(_ json: String) throws -> DiskFaultSpec {
        try JSONDecoder().decode(DiskFaultSpec.self, from: Data(json.utf8)).validated()
    }

    @Test func checksTheSpec() throws {
        #expect(try decode(#"{"kind":"powerCut","afterWrites":3,"lieOnFlush":{}}"#).lieOnFlush == .init())
        let refused = [
            #"{"kind":"powerCut","lieOnFlush":{}}"#,  // fires at once: no time to lie
            #"{"kind":"hold","afterWrites":1,"lieOnFlush":{}}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":null}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":{"keep":1}}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":{"keepPercent":null}}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":{"seed":1}}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":{"keepPercent":100,"seed":1}}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":{"keepPercent":50}}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":{"keepPercent":50,"seed":-1}}"#,
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":{"keepPercent":50,"seed":4294967296}}"#,
            // Keeping blocks by seed comes in stage 8B.
            #"{"kind":"powerCut","afterWrites":1,"lieOnFlush":{"keepPercent":50,"seed":42}}"#,
        ]
        for json in refused {
            #expect(throws: (any Error).self, "\(json)") { try decode(json) }
        }
    }

    @Test func liesFromArmUntilTheCutAndCountsTheLies() throws {
        var state = DiskFaultState(runID: "run")
        func flush(lied: Bool) -> DiskFaultState.Decision {
            #expect(state.decide(.flush, now: now, date: date) == .process)
            #expect(state.liesOnFlush == lied)
            return state.complete(.flush, success: true, lied: lied, synced: !lied, now: now, date: date)
        }
        _ = flush(lied: false)
        #expect(state.counts.lastSyncedFlush == 1)
        try state.arm(lie, flushNegotiated: true, cache: .init(dirtyBytes: 512, pressureFlushes: 3), now: now, date: date)
        #expect(flush(lied: true) == .process)
        #expect(state.counts.liedFlushes == 1)
        #expect(state.counts.lastSyncedFlush == 1)
        #expect(state.counts.lastSuccessfulFlush == 2)
        // The lie counts toward afterFlushes; the second one cuts.
        #expect(flush(lied: true) == .cut)
        state.recordPowerCut(droppedBytes: 4096, pressureFlushes: 3, date: date)
        let cut = try #require(state.takeEvents().last)
        #expect(cut.kind == .powerCut)
        #expect(cut.counts.liedFlushes == 2)
        #expect(cut.armedCache == .init(dirtyBytes: 512, pressureFlushes: 3))
        #expect(cut.armedFault == lie)
    }

    @Test func clearingStopsTheLieAndKeepsTheWarningUntilAWriteBack() throws {
        var state = DiskFaultState(runID: "run")
        var cache = FaultDiskCache()
        try state.arm(DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(5), lieOnFlush: .init()), flushNegotiated: true,
                      cache: .init(dirtyBytes: 0, pressureFlushes: 0), now: now, date: date)
        try cache.write(Data(count: 512), offset: 0, writer: NullWriter())
        _ = state.decide(.flush, now: now, date: date)
        state.noteUnsavedLie()  // the device does this when the cache isn't empty
        state.complete(.flush, success: true, lied: true, now: now, date: date)
        state.clear(now: now, date: date)
        #expect(!state.liesOnFlush)
        #expect(state.status(cache: cache, flushNegotiated: true, now: now, date: date).liedSinceSync == true)
        state.noteWriteBack()
        #expect(state.status(cache: cache, flushNegotiated: true, now: now, date: date).liedSinceSync == false)
    }

    @Test func aSyncWithALostReplyStillCountsAndALieAtTheDeadlineIsInTheExpiry() throws {
        var state = DiskFaultState(runID: "run")
        try state.arm(DiskFaultSpec(kind: .powerCut, trigger: .afterFlushes(5), lieOnFlush: .init()), flushNegotiated: true,
                      cache: .init(dirtyBytes: 0, pressureFlushes: 0), now: now, date: date)
        _ = state.decide(.flush, now: now, date: date)
        state.noteUnsavedLie()
        state.complete(.flush, success: true, lied: true, now: now, date: date)
        // Written back, but the reply to the guest failed: synced, not a successful flush.
        _ = state.decide(.flush, now: now, date: date)
        state.complete(.flush, success: false, synced: true, now: now, date: date)
        #expect(state.counts.lastSyncedFlush == 2)
        #expect(state.counts.successfulFlushes == 1)
        #expect(!state.liedSinceSync)
        // A lie decided before the deadline and completed after it is in the expiry, and fires nothing.
        _ = state.decide(.flush, now: now, date: date)
        #expect(state.complete(.flush, success: true, lied: true, now: now + .seconds(1800), date: date) == .process)
        let expired = try #require(state.takeEvents().last)
        #expect(expired.kind == .expired)
        #expect(expired.counts.liedFlushes == 2)
    }

    /// An app that predates the key reads `fault` with a decoder that refuses unknown keys.
    @Test func statusAndEventsKeepTheLieBesideTheFault() throws {
        var state = DiskFaultState(runID: "run")
        try state.arm(lie, flushNegotiated: true, cache: .init(dirtyBytes: 0, pressureFlushes: 0), now: now, date: date)
        let status = state.status(cache: FaultDiskCache(), flushNegotiated: true, now: now, date: date)
        #expect(status.lieOnFlushVersion == 1)
        #expect(status.armedFault == lie)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        for data in [try encoder.encode(status), try encoder.encode(try #require(state.lastEvent))] {
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let fault = try JSONSerialization.data(withJSONObject: try #require(object["fault"]))
            #expect(try JSONDecoder().decode(DiskFaultSpec.self, from: fault) == lie.withoutLie)
            #expect(object["lieOnFlush"] != nil)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(FaultDiskStatus.self, from: try encoder.encode(status)).armedFault == lie)
    }

    @Test func scenarioYAML() throws {
        let draft = try FaultScenarioDraft.parse(yaml: """
        steps:
          - waitSeconds: 1
          - kind: powerCut
            afterFlushes: 3
            lieOnFlush: {}
        """, flushNegotiated: true)
        #expect(draft.liesOnFlush)
        for yaml in ["steps:\n  - {kind: powerCut, afterFlushes: 1, lieOnFlush: {keep: 1}}",
                     "steps:\n  - {kind: powerCut, afterFlushes: 1, lieOnFlush: {seed: 1}}",
                     "steps:\n  - {kind: powerCut, lieOnFlush: {}}",
                     "steps:\n  - {kind: hold, afterFlushes: 1, lieOnFlush: {}}"] {
            #expect(throws: FaultScenario.Problem.self, "\(yaml)") { try FaultScenarioDraft.parse(yaml: yaml, flushNegotiated: true) }
        }
    }
}

private struct NullWriter: FaultDiskWriter {
    func write(_ data: Data, offset: Int64) throws {}
    func sync() throws {}
}
