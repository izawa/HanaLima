import Foundation

/// A retry uses the same request ID and the run ID from faultStatus.
public struct FaultDiskArm: Codable, Equatable, Sendable {
    public let runID: String
    public let requestID: String
    public let fault: DiskFaultSpec
    /// The SHA-256 of `replayCut`'s source as the person confirmed it; required for a replay.
    public let replaySHA256: String?

    public init(runID: String, requestID: String, fault: DiskFaultSpec, replaySHA256: String? = nil) {
        self.runID = runID
        self.requestID = requestID
        self.fault = fault
        self.replaySHA256 = replaySHA256
    }
}

public struct FaultDiskClear: Codable, Equatable, Sendable {
    public let runID: String
    /// Cancels this scenario, and only if it is the one running. Nil clears a single fault.
    public let scenarioID: String?
    /// Clears the single fault this request armed, and no later one (`FaultDiskStatus.armRequestID`).
    public let armRequestID: String?
    public init(runID: String, scenarioID: String? = nil, armRequestID: String? = nil) {
        self.runID = runID
        self.scenarioID = scenarioID
        self.armRequestID = armRequestID
    }
}

/// A snapshot for the control socket. The deadline is relative to the driver's clock.
public struct FaultDiskStatus: Codable, Equatable, Sendable {
    public let runID: String
    public let phase: DiskFaultState.Phase
    /// Without the keys added later (see `DiskFaultEvent.fault`).
    public let fault: DiskFaultSpec?
    public let remaining: Int
    public let remainingSeconds: Int?
    public let counts: DiskFaultEvent.Counts
    public let dirtyBytes: Int
    public let pressureFlushes: Int
    public let flushNegotiated: Bool
    public let lastEvent: DiskFaultEvent?
    /// Requests held or delayed in the driver now.
    public let pending: Int
    /// Nil from drivers before bad sectors (docs/27 chapter 9).
    public var badSectors: BadSectorSummary?
    /// The scenario running, or the last one this run (docs/27 chapter 11).
    public var scenario: FaultScenarioStatus?
    /// 1 from drivers that take `lieOnFlush`; nil before (docs/27 chapter 13).
    public var lieOnFlushVersion: Int?
    public var lieOnFlush: DiskFaultSpec.LieOnFlush?
    public var armedCache: DiskFaultEvent.ArmedCache?
    /// A flush was lied about and the cache still holds writes not written back since.
    public var liedSinceSync: Bool?
    /// 1 from drivers that take `recordCut`, `discardBlocks` and `replayCut`; nil before (docs/28).
    public var cutRecordVersion: Int?
    /// 1 from drivers that take `lieOnFlush.fileBlocks`; nil before (docs/28 chapter 10). Not a
    /// higher `cutRecordVersion`, which 0.28.0 would take for a driver that records nothing.
    public var fileBlocksVersion: Int?
    /// Only for a recorded cut.
    public var cutInfo: FaultCutInfo?
    /// The request that armed the single fault now armed or active. Nil in a scenario, and from older drivers.
    public var armRequestID: String?

    public var recordsCuts: Bool { cutRecordVersion == 1 }

    /// The fault as it was armed.
    public var armedFault: FaultSummary? { .init(fault, lieOnFlush: lieOnFlush, cutInfo: cutInfo) }
}

extension DiskFaultState {
    /// A status poll may expire a fault. Drain held actions and events as for a timer tick.
    public mutating func status(cache: FaultDiskCache, flushNegotiated: Bool,
                                now: ContinuousClock.Instant, date: Date) -> FaultDiskStatus {
        expire(now: now, date: date)
        let seconds = deadline.map {
            let parts = now.duration(to: $0).components
            return Int(parts.seconds) + (parts.attoseconds > 0 ? 1 : 0)
        }
        var status = FaultDiskStatus(runID: runID, phase: phase, fault: fault?.base, remaining: remaining,
                                     remainingSeconds: seconds, counts: counts, dirtyBytes: cache.dirtyBytes,
                                     pressureFlushes: cache.pressureFlushes, flushNegotiated: flushNegotiated,
                                     lastEvent: lastEvent, pending: pending)
        status.lieOnFlushVersion = 1
        status.lieOnFlush = fault?.wireLie
        status.armedCache = fault?.liesOnFlush == true ? armedCache : nil
        status.liedSinceSync = liedSinceSync && cache.dirtyBytes > 0
        status.cutRecordVersion = 1
        status.fileBlocksVersion = 1
        // After the cut, with what became of the record.
        status.cutInfo = phase == .cut ? lastEvent?.cutInfo : fault?.cutInfo
        return status
    }
}

/// Keep one per boot. Check the run before looking up a retry, even when its ID is familiar.
public struct FaultDiskControl: Sendable {
    public let runID: String
    private var replies: [(id: String, response: DriverControl.Response)] = []
    /// Every request ID of this run, so one whose reply has been evicted is never run again.
    private var seen: Set<String> = []

    public init(runID: String) { self.runID = runID }

    public func validate(_ clear: FaultDiskClear) throws {
        guard clear.runID == runID else { throw DriverControl.Failure("the VM run has changed") }
    }

    /// Cache refusals as well, so a retry after a clear cannot arm a previously refused fault.
    public mutating func arm(_ request: FaultDiskArm, perform: () -> DriverControl.Response) -> DriverControl.Response {
        handle(runID: request.runID, requestID: request.requestID, perform: perform)
    }

    public mutating func edit(_ request: FaultSectorsEdit, perform: () -> DriverControl.Response) -> DriverControl.Response {
        handle(runID: request.runID, requestID: request.requestID, perform: perform)
    }

    public mutating func scenario(_ request: FaultScenarioStart, perform: () -> DriverControl.Response) -> DriverControl.Response {
        handle(runID: request.runID, requestID: request.requestID, perform: perform)
    }

    private mutating func handle(runID: String, requestID: String, perform: () -> DriverControl.Response) -> DriverControl.Response {
        guard runID == self.runID else { return .failure("the VM run has changed") }
        guard !requestID.isEmpty else { return .failure("missing request ID") }
        if let previous = replies.first(where: { $0.id == requestID }) { return previous.response }
        guard seen.insert(requestID).inserted else { return .failure("this request was already handled") }
        let response = perform()
        if replies.count == 16 { replies.removeFirst() }
        replies.append((requestID, response))
        return response
    }
}
