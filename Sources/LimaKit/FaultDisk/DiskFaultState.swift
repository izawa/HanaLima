import Foundation

/// One run of a fault disk. Call on the serial device queue, with monotonic time
/// for deadlines and wall time for the record. Only the device owns queue elements.
public struct DiskFaultState: Sendable {
    public enum Phase: String, Codable, Sendable { case idle, armed, active, cut }
    /// `delay` holds the request like `hold`, until the instant given or the fault ends.
    public enum Decision: Equatable, Sendable { case process, hold, delay(until: ContinuousClock.Instant), ioError, cut
        /// The trigger of a power cut was met, which stays armed: the device looks at its cache and
        /// calls `commitCut` or `callOffCut` at once, before anything else.
        case checkCut
    }
    public enum HeldAction: Equatable, Sendable { case release, drop }
    /// How the last fault ended, and whether it had fired (a scenario moves on only after a fired fault expires).
    public struct Ending: Equatable, Sendable {
        public let reason: DiskFaultEvent.Kind
        public let fired: Bool
    }

    public let runID: String
    public private(set) var phase: Phase = .idle
    public private(set) var fault: DiskFaultSpec?
    public private(set) var deadline: ContinuousClock.Instant?
    public private(set) var remaining = 0
    public private(set) var counts = DiskFaultEvent.Counts()
    public private(set) var lastEvent: DiskFaultEvent?
    public private(set) var lastEnding: Ending?
    /// Stamped on the events of the scenario step now running.
    public var scenarioStep: DiskFaultEvent.ScenarioInfo?

    /// The cache when the current power cut was armed.
    public private(set) var armedCache: DiskFaultEvent.ArmedCache?
    /// A flush was lied about and no write-back of the whole cache has happened since.
    public private(set) var liedSinceSync = false

    private var stopping = false
    private var cutRecorded = false
    private var events: [DiskFaultEvent] = []
    private var heldAction: HeldAction?
    // GET_ID can pass a hold, so held request numbers need not be consecutive.
    private var heldNumbers: ArraySlice<Int> = []

    /// Requests held or delayed and not yet completed.
    public var pending: Int { heldNumbers.count }
    /// No fault, and nothing held or being released: a new fault can be armed.
    public var isSettled: Bool { phase == .idle && heldNumbers.isEmpty && heldAction == nil }
    public var isStopping: Bool { stopping }
    /// While a lying power cut is armed, a flush succeeds without writing back.
    public var liesOnFlush: Bool { phase == .armed && fault?.liesOnFlush == true }

    public init(runID: String) { self.runID = runID }

    /// A cut can fire here, even if no further request arrives.
    @discardableResult
    public mutating func arm(_ spec: DiskFaultSpec, flushNegotiated: Bool, cache: DiskFaultEvent.ArmedCache? = nil,
                             now: ContinuousClock.Instant, date: Date) throws -> Decision {
        expire(now: now, date: date)
        guard !stopping else { throw DriverControl.Failure("the VM is stopping") }
        guard phase == .idle, heldNumbers.isEmpty, heldAction == nil else {
            throw DriverControl.Failure("a fault is already armed, active or releasing requests")
        }
        let spec = try spec.validated()
        guard spec.kind != .powerCut || flushNegotiated else { throw DriverControl.Failure("powerCut requires FLUSH") }
        if case .afterFlushes = spec.trigger, !flushNegotiated {
            throw DriverControl.Failure("the guest does not use FLUSH, so afterFlushes would never fire")
        }
        fault = spec
        lastEnding = nil
        phase = .armed
        remaining = spec.trigger.count
        deadline = now + .seconds(1800)
        counts.errors = 0
        counts.held = 0
        counts.delayed = 0
        counts.liedFlushes = 0
        armedCache = spec.kind == .powerCut ? cache : nil
        record(.armed, date: date)
        return remaining == 0 ? reached(now: now, date: date) : .process
    }

    /// Every power cut goes through the device's look at the cache, though only some can be called off.
    private mutating func reached(now: ContinuousClock.Instant, date: Date) -> Decision {
        guard fault?.kind != .powerCut else { return .checkCut }
        fire(now: now, date: date)
        return .process
    }

    /// The cut goes ahead. No request reaches the disk after this.
    public mutating func commitCut(now: ContinuousClock.Instant, date: Date) {
        guard phase == .armed, remaining == 0, fault?.kind == .powerCut else { return }
        fire(now: now, date: date)
    }

    /// The cache isn't what the cut asked for: back to normal I/O with the cache as it is.
    /// `liedSinceSync` stays until a write-back.
    public mutating func callOffCut(_ info: FaultCutInfo, date: Date) {
        guard phase == .armed, remaining == 0, fault?.kind == .powerCut else { return }
        end(.cleared, cutInfo: info, date: date)
    }

    private mutating func fire(now: ContinuousClock.Instant, date: Date) {
        phase = fault?.kind == .powerCut ? .cut : .active
        deadline = fault?.seconds.map { now + .seconds($0) }
        record(.fired, date: date)
    }

    /// Call once per new request. Drain any release before processing this request.
    public mutating func decide(_ type: FaultDiskRequest.RequestType, now: ContinuousClock.Instant, date: Date) -> Decision {
        expire(now: now, date: date)
        guard phase != .cut else { return .cut }
        counts.requests += 1
        guard phase == .active, type != .getID else { return .process }
        switch fault?.kind {
        case .hold?:
            counts.held += 1
            heldNumbers.append(counts.requests)
            return .hold
        case .delay?:
            counts.delayed += 1
            heldNumbers.append(counts.requests)
            let due = now + .milliseconds(fault?.delayMilliseconds ?? DiskFaultSpec.defaultDelayMilliseconds)
            return .delay(until: deadline.map { min(due, $0) } ?? due)
        default: break
        }
        counts.errors += 1
        return .ioError
    }

    /// Report each processed guest command once, including released commands in order.
    /// Never report internal write-backs. A cut here follows the completed guest command.
    /// `number` is the request number `decide` gave a held or delayed request; nil for one processed on arrival.
    /// `lied`: a flush answered without writing back (`liesOnFlush` when the device processed it).
    /// `synced`: its write-back and fsync succeeded, whether or not the reply reached the guest.
    /// Counted before an expiry, so the record of a fault that expired includes it; only firing loses the tie.
    @discardableResult
    public mutating func complete(_ type: FaultDiskRequest.RequestType, success: Bool, number: Int? = nil,
                                  lied: Bool = false, synced: Bool = false,
                                  now: ContinuousClock.Instant, date: Date) -> Decision {
        guard phase != .cut else { return .cut }
        if let number, heldNumbers.first == number { heldNumbers.removeFirst() }
        let number = number ?? counts.requests
        if synced {
            counts.lastSyncedFlush = number
            liedSinceSync = false
        }
        if success {
            switch type {
            case .write: counts.successfulWrites += 1
            case .flush:
                counts.successfulFlushes += 1
                counts.lastSuccessfulFlush = number
                if lied { counts.liedFlushes += 1 }
            case .read, .getID: break
            }
        }
        expire(now: now, date: date)
        guard success, phase == .armed else { return phase == .cut ? .cut : .process }
        switch (fault?.trigger, type) {
        case (.afterWrites, .write), (.afterFlushes, .flush):
            remaining -= 1
            return remaining == 0 ? reached(now: now, date: date) : .process
        default: return .process
        }
    }

    /// Also call on a timer while the guest is idle or paused. Expiry wins a tie with completion.
    public mutating func expire(now: ContinuousClock.Instant, date: Date) {
        if let deadline, now >= deadline { end(.expired, date: date) }
    }

    public mutating func clear(now: ContinuousClock.Instant, date: Date) {
        expire(now: now, date: date)
        end(.cleared, date: date)
    }

    /// The first of a normal stop and a power cut wins. Never flush on the cut path.
    public mutating func stop(now: ContinuousClock.Instant, date: Date) {
        stopping = true
        clear(now: now, date: date)
    }

    /// Allow new faults after a failed stop without restoring a cleared fault.
    public mutating func cancelStop() {
        stopping = false
    }

    /// Reset invalidates even a pending release. It leaves the write cache untouched.
    public mutating func reset(date: Date) {
        end(.endedByReset, date: date)
        dropHeld()
    }

    /// The held requests are gone (a reset, or a VM going down); the caller drops their elements.
    public mutating func dropHeld() {
        if !heldNumbers.isEmpty {
            heldNumbers = []
            heldAction = .drop
        }
    }

    private mutating func end(_ reason: DiskFaultEvent.Kind, cutInfo: FaultCutInfo? = nil, date: Date) {
        guard phase == .active || phase == .armed else { return }
        record(reason, date: date, cutInfo: cutInfo)
        lastEnding = Ending(reason: reason, fired: phase == .active)
        if !heldNumbers.isEmpty { heldAction = .release }
        fault = nil
        phase = .idle
        remaining = 0
        deadline = nil
    }

    /// Take once. On release, process in order without calling decide again.
    public mutating func takeHeldAction() -> HeldAction? {
        defer { heldAction = nil }
        return heldAction
    }

    /// A flush was lied about while the cache held writes.
    public mutating func noteUnsavedLie() {
        liedSinceSync = true
    }

    /// The whole cache was written back for room or for a stop, so nothing lied about is at risk.
    public mutating func noteWriteBack() {
        liedSinceSync = false
    }

    /// Called once after dropping the cache, before stopping the VM.
    /// `droppedBytes` is nil when a failed write-back left the amount unknown; `cut` only for a lying or recorded cut,
    /// `cutInfo` only for a recorded one.
    public mutating func recordPowerCut(droppedBytes: Int?, pressureFlushes: Int, cut: FaultDiskCutResult? = nil,
                                        cutInfo: FaultCutInfo? = nil, date: Date) {
        guard phase == .cut, !cutRecorded else { return }
        cutRecorded = true
        record(.powerCut, date: date, droppedBytes: droppedBytes, pressureFlushes: pressureFlushes, cut: cut, cutInfo: cutInfo)
    }

    /// The VM is off: this is the last event of the run.
    public mutating func recordCutImage(_ id: UUID, error: String?, date: Date) {
        var info = fault?.cutInfo ?? FaultCutInfo()
        info.imageID = id
        info.imageError = error
        record(.cutImage, date: date, cutInfo: info)
    }

    public mutating func recordHostError(_ operation: DiskFaultEvent.HostError.Operation, errno: Int32, date: Date) {
        record(.hostIOError, date: date, hostError: .init(operation: operation, errno: errno))
    }

    private mutating func record(_ kind: DiskFaultEvent.Kind, date: Date, droppedBytes: Int? = nil,
                                 pressureFlushes: Int? = nil, hostError: DiskFaultEvent.HostError? = nil,
                                 badSectors: DiskFaultEvent.BadSectorInfo? = nil, cut: FaultDiskCutResult? = nil,
                                 cutInfo: FaultCutInfo? = nil) {
        let event = DiskFaultEvent(runID: runID, date: date, kind: kind, fault: fault?.base, counts: counts,
                                   droppedBytes: droppedBytes, pressureFlushes: pressureFlushes, hostError: hostError,
                                   badSectors: badSectors, scenario: scenarioStep, lieOnFlush: fault?.wireLie,
                                   armedCache: fault?.liesOnFlush == true ? armedCache : nil, cut: cut,
                                   cutInfo: cutInfo ?? fault?.cutInfo)
        lastEvent = event
        events.append(event)
    }

    /// Queue a bad-sector event behind the time-fault events, so the log keeps their order.
    /// Not `lastEvent`, which reports the time fault's latest result, and without the armed fault.
    public mutating func recordBadSectors(_ kind: DiskFaultEvent.Kind, _ info: DiskFaultEvent.BadSectorInfo, date: Date) {
        events.append(DiskFaultEvent(runID: runID, date: date, kind: kind, fault: nil, counts: counts, droppedBytes: nil,
                                     pressureFlushes: nil, hostError: nil, badSectors: info, scenario: scenarioStep))
    }

    /// The start and end of a scenario. Not `lastEvent`, like the bad-sector events.
    public mutating func recordScenario(_ kind: DiskFaultEvent.Kind, _ info: DiskFaultEvent.ScenarioInfo, date: Date) {
        events.append(DiskFaultEvent(runID: runID, date: date, kind: kind, fault: nil, counts: counts, droppedBytes: nil,
                                     pressureFlushes: nil, hostError: nil, scenario: info))
    }

    /// Drain after each operation, including an arm that threw after expiring a previous fault.
    public mutating func takeEvents() -> [DiskFaultEvent] {
        defer { events = [] }
        return events
    }
}
