import Foundation

/// One scenario in progress (docs/27 chapter 11). A value type driven on the device queue,
/// with the time and the fault state passed in, so it is tested without a VM.
public struct FaultScenarioRun: Sendable {
    public enum Result: String, Codable, Sendable {
        case finished, powerCut, cancelled, triggerNotMet, vmStopped, reset, failed
    }

    public let id: String
    public let steps: [FaultScenario.Step]
    /// The step now running, from 0; -1 before the first.
    public private(set) var index = -1
    public private(set) var waitUntil: ContinuousClock.Instant?
    public private(set) var result: Result?
    /// Why a step failed to start, for `failed`.
    public private(set) var failure: String?

    public var isRunning: Bool { result == nil }

    /// What the device must do for the step just started.
    public enum Action: Equatable, Sendable {
        case none
        /// A power cut's trigger was met at once (`DiskFaultState.Decision.checkCut`).
        case checkCut
        /// Add the entry to the table as it is now (repairs during the run stay), save it, then
        /// call `completeAddition`.
        case addBadSectors(BadSectorEntry)
    }

    /// An `addBadSectors` step waits for `completeAddition`.
    private var adding = false

    public let addsBadSectors: Bool

    public init(id: String, scenario: FaultScenario) {
        self.id = id
        steps = scenario.steps
        addsBadSectors = scenario.addsBadSectors
    }

    /// Start the steps whose turn has come, until one needs the device (see `Action`).
    /// A paused VM finishes the current step but starts no new one until it resumes.
    @discardableResult
    public mutating func advance(_ state: inout DiskFaultState, flushNegotiated: Bool, cache: DiskFaultEvent.ArmedCache? = nil, paused: Bool,
                                 now: ContinuousClock.Instant, date: Date) -> Action {
        if index < 0 {
            state.recordScenario(.scenarioStarted, info(step: 0), date: date)
        }
        while result == nil {
            if index >= 0, !currentStepDone(&state, now: now, date: date) { return .none }
            guard result == nil else { return .none }
            // The last step's number stays in the end record; a paused VM can still finish.
            guard index + 1 < steps.count else {
                end(.finished, &state, date: date)
                return .none
            }
            guard !paused else { return .none }
            index += 1
            state.scenarioStep = info(step: index + 1)
            waitUntil = nil
            switch steps[index] {
            case .wait(let seconds):
                waitUntil = now + .seconds(seconds)
            case .fault(let spec):
                do {
                    if try state.arm(spec, flushNegotiated: flushNegotiated, cache: cache, now: now, date: date) == .checkCut { return .checkCut }
                } catch {
                    fail("\(error)", &state, date: date)
                }
            case .addBadSectors(let entry):
                adding = true
                return .addBadSectors(entry)
            }
        }
        return .none
    }

    /// The device's answer to `.addBadSectors`: nil when saved. A failure ends the run; the
    /// entries added before stay.
    public mutating func completeAddition(failure: String?, _ state: inout DiskFaultState, date: Date) {
        guard adding else { return }
        adding = false
        if let failure { fail(failure, &state, date: date) }
    }

    /// The step running can't go on: it didn't start, or its power cut was called off.
    public mutating func fail(_ reason: String, _ state: inout DiskFaultState, date: Date) {
        guard isRunning else { return }
        failure = reason
        end(.failed, &state, date: date)
    }

    /// Ends the run once; later calls keep the first result.
    public mutating func end(_ result: Result, _ state: inout DiskFaultState, date: Date) {
        guard self.result == nil else { return }
        self.result = result
        waitUntil = nil
        state.recordScenario(.scenarioEnded, info(step: max(index + 1, 0), result: result), date: date)
        state.scenarioStep = nil
    }

    /// For the control socket.
    public func status(now: ContinuousClock.Instant) -> FaultScenarioStatus {
        let wait = waitUntil.map { until -> Int in
            let parts = now.duration(to: until).components
            return max(0, Int(parts.seconds) + (parts.attoseconds > 0 ? 1 : 0))
        }
        return FaultScenarioStatus(id: id, step: max(index + 1, 0), total: steps.count, waitRemainingSeconds: wait,
                                   result: result, failure: failure)
    }

    private mutating func currentStepDone(_ state: inout DiskFaultState, now: ContinuousClock.Instant, date: Date) -> Bool {
        switch steps[index] {
        case .addBadSectors:
            return !adding
        case .wait:
            // Checked again on every call: a paused VM can find it over and still not move on.
            guard let waitUntil else { return false }
            return now >= waitUntil
        case .fault:
            // A power cut ends the run from the device, which records it before the VM stops.
            guard state.phase == .idle, let ending = state.lastEnding else { return false }
            switch (ending.reason, ending.fired) {
            case (.expired, true):
                // Requests held by the fault go first; they don't count toward the next trigger.
                return state.isSettled
            case (.expired, false): end(.triggerNotMet, &state, date: date)
            case (.endedByReset, _): end(.reset, &state, date: date)
            default: end(state.isStopping ? .vmStopped : .cancelled, &state, date: date)
            }
            return true
        }
    }

    private func info(step: Int, result: Result? = nil) -> DiskFaultEvent.ScenarioInfo {
        .init(id: id, step: step, total: steps.count, result: result)
    }
}

/// The scenario part of `faultStatus`: the one running, or the last one this run.
public struct FaultScenarioStatus: Codable, Equatable, Sendable {
    public let id: String
    /// From 1; 0 before the first step.
    public let step: Int
    public let total: Int
    public let waitRemainingSeconds: Int?
    public let result: FaultScenarioRun.Result?
    public let failure: String?
}

/// `faultScenarioStart`: the steps as the app checked them.
public struct FaultScenarioStart: Codable, Equatable, Sendable {
    public let runID: String
    public let requestID: String
    public let scenario: FaultScenario
    /// Required when the scenario adds bad sectors: the table the app checked it against. Compared
    /// once, at the start; each step adds to the table as it is then (repairs move the revision on).
    public let diskID: UUID?
    public let expectedRevision: UInt64?
    /// See `FaultDiskArm.replaySHA256`.
    public let replaySHA256: String?

    public init(runID: String, requestID: String, scenario: FaultScenario, diskID: UUID? = nil, expectedRevision: UInt64? = nil,
                replaySHA256: String? = nil) {
        self.runID = runID
        self.requestID = requestID
        self.scenario = scenario
        self.diskID = diskID
        self.expectedRevision = expectedRevision
        self.replaySHA256 = replaySHA256
    }
}
