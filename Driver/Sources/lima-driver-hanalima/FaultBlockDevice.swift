import Darwin
import Foundation
import LimaKit
import Virtualization

/// Keep the per-boot delegate alive in Run even though custom Virtio requires macOS 27.
protocol FaultDiskSession: AnyObject, Sendable {
    @available(macOS 27, *)
    func configuration() -> VZCustomVirtioDeviceConfiguration
    func control(_ request: DriverControl.Request, editRefusal: String?,
                 afterSend: inout (@Sendable () -> Void)?) -> DriverControl.Response
    func beginStop() -> Bool
    func cancelStop()
    func finish()
}

/// VZ calls the device delegate on this serial queue. Control requests, the timer and
/// shutdown use the same queue; the device never waits for DriverCore in return.
@available(macOS 27, *)
final class FaultBlockDevice: NSObject, FaultDiskSession, VZCustomVirtioDeviceConfigurationDelegate,
                              VZCustomVirtioDeviceDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.izawa.HanaLima.driver.faultDisk")
    private let file: FaultDiskFile
    private let serial: Data
    private var record: FaultDiskRecord
    private let onCut: @Sendable () -> Void
    private let timer: DispatchSourceTimer
    private var state: DiskFaultState
    private var requests: FaultDiskControl
    private var cache = FaultDiskCache()
    private var flushNegotiated = false
    /// Held or delayed requests in arrival order. `due` is nil for a hold; delays share one length,
    /// so their deadlines are in order too and only the first one needs a timer.
    private var held: [(request: FaultDiskRequest, element: VZVirtioQueueElement, number: Int, due: ContinuousClock.Instant?)] = []
    /// The request that was being received when a scenario's power cut fired. The guest never gets
    /// it back, and VZ raises an exception (which ends the driver) if one is freed while the VM runs.
    private var cutElement: VZVirtioQueueElement?
    private let delayTimer: DispatchSourceTimer
    private var scheduledDue: ContinuousClock.Instant?
    private let diskID: UUID
    private let dir: URL
    private var table: BadSectorTable
    private var stats = BadSectorStats()
    /// The scenario running, or the last one this run.
    private var scenario: FaultScenarioRun?
    /// The request that armed the last single fault.
    private var armRequestID: String?
    /// The record the armed power cut replays, read once on arming.
    private var replaySource: FaultCutRecord?
    /// Set by a cut that keeps the disk, until the VM is off.
    private var imageID: UUID?
    /// Set by VZ on this queue (WillPause, WillResume), so it is in order with the guest's requests.
    private var paused = false

    init(disk: InstanceSpec.FaultDisk, runID: String, onCut: @escaping @Sendable () -> Void) throws {
        file = try FaultDiskFile(disk)
        serial = Data(FaultDiskRequest.serial(for: disk.id).utf8)
        diskID = disk.id
        dir = disk.image.deletingLastPathComponent()
        table = try BadSectorStore.load(instanceDir: dir, id: disk.id, capacitySectors: file.sectors)
        record = try FaultDiskRecord(dir: dir)
        state = DiskFaultState(runID: runID)
        requests = FaultDiskControl(runID: runID)
        self.onCut = onCut
        timer = DispatchSource.makeTimerSource(queue: queue)
        delayTimer = DispatchSource.makeTimerSource(queue: queue)
        super.init()
        delayTimer.setEventHandler { [weak self] in
            self?.scheduledDue = nil  // Fired, so schedule again even for the same head (an early fire).
            self?.drain()
        }
        delayTimer.resume()
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.state.expire(now: .now, date: Date())
            self.drain()
        }
        timer.resume()
    }

    func configuration() -> VZCustomVirtioDeviceConfiguration {
        let config = VZCustomVirtioDeviceConfiguration()
        config.deviceID = 2
        config.pciClassID = 0x01
        config.pciSubclassID = 0x80
        config.virtioQueueCount = 1
        config.optionalFeatures.subset0 = (1 << 2) | (1 << 9)  // SEG_MAX, FLUSH
        var space = Data(count: 24)
        space.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: file.sectors.littleEndian, as: UInt64.self)
            raw.storeBytes(of: UInt32(126).littleEndian, toByteOffset: 12, as: UInt32.self)
        }
        config.deviceSpecificConfiguration = VZVirtioDeviceSpecificConfiguration(configurationData: space)
        config.provider = VZCustomVirtioDeviceDelegateProvider(deviceQueue: queue, delegate: self)
        return config
    }

    func customVirtioConfiguration(_ configuration: VZCustomVirtioDeviceConfiguration, didCreateDevice device: VZCustomVirtioDevice) {
        device.delegate = self
    }

    func customVirtioDeviceDidAcceptDriverOk(_ device: VZCustomVirtioDevice) {
        // Both the firmware and Linux negotiate. Only the current driver counts.
        flushNegotiated = (device.negotiatedFeatures?.subset0 ?? 0) & (1 << 9) != 0
    }

    /// A scenario starts no new step while the VM is paused (docs/27 chapter 11).
    func customVirtioDeviceWillPause(_ device: VZCustomVirtioDevice) {
        dispatchPrecondition(condition: .onQueue(queue))
        paused = true
    }

    func customVirtioDeviceWillResume(_ device: VZCustomVirtioDevice) {
        dispatchPrecondition(condition: .onQueue(queue))
        paused = false
        drain()  // A step that ended while paused lets the next one start, before any new request.
    }

    /// Also when the guest shuts down by itself, before the driver hears of it (finish): no fault
    /// or step may start once the VM is going (a power cut would drop the cache it writes back).
    func customVirtioDeviceWillStop(_ device: VZCustomVirtioDevice) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard state.phase != .cut else { return }
        state.stop(now: .now, date: Date())
        scenario?.end(.vmStopped, &state, date: Date())
        // As in finish: the stopping guest's elements may be invalid.
        held = []
        state.dropHeld()
        drain()
    }

    func customVirtioDeviceWillReset(_ device: VZCustomVirtioDevice) {
        flushNegotiated = false
        state.reset(date: Date())
        scenario?.end(.reset, &state, date: Date())
        drain()
    }

    func customVirtioDevice(_ device: VZCustomVirtioDevice, didReceiveNotificationFor queue: VZVirtioQueue) {
        processBatch(queue)
    }

    private func processBatch(_ queue: VZVirtioQueue) {
        for _ in 0..<64 {
            guard state.phase != .cut, let element = queue.nextElement() else { return }
            autoreleasepool { receive(element) }
        }
        // Yield to control and stop. Notifications stay disabled until nextElement returns nil.
        self.queue.async(execute: DispatchWorkItem { self.processBatch(queue) })
    }

    private func receive(_ element: VZVirtioQueueElement) {
        let request: FaultDiskRequest
        do {
            let header = try element.readBytes(withExactLength: FaultDiskRequest.headerSize)
            request = try FaultDiskRequest(header: header, readableBytes: element.readBuffersAvailableByteCount,
                                           writableBytes: element.writeBuffersAvailableByteCount, capacitySectors: file.sectors)
        } catch {
            reply(element, status: (error as? FaultDiskRequest.Failure)?.status ?? .ioError)
            return
        }
        // Limit guest-controlled allocations before reading either the file or the payload.
        guard request.length <= FaultDiskCache.capacity else {
            reply(element, status: .ioError)
            return
        }

        let arrived = ContinuousClock.now  // A delay counts from here, not from after the requests below.
        drain()  // Requests already due go before this one, and a scenario's next step.
        let decision = state.decide(request.type, now: arrived, date: Date())
        let number = state.counts.requests
        // Queued before the next drain: a fault that ends there releases this request with the rest.
        switch decision {
        case .hold: held.append((request, element, number, nil))
        case .delay(let due): held.append((request, element, number, due))
        default: break
        }
        drain()  // A hold may have expired. Its requests go first.
        // A scenario's power cut may have fired in that drain: nothing after it reaches the disk.
        guard state.phase != .cut else {
            cutElement = element
            return
        }
        switch decision {
        case .ioError: complete(request, element, fail: true)
        case .process: complete(request, element)
        default: break
        }
        drain()
    }

    /// On release the header has already been consumed and the request already counted.
    private func complete(_ request: FaultDiskRequest, _ element: VZVirtioQueueElement, number: Int? = nil, fail: Bool = false) {
        var status = FaultDiskRequest.Status.ioError
        // Decided as the flush is processed: a flush held before the lying cut was armed writes back.
        let lie = request.type == .flush && state.liesOnFlush
        var synced = false
        var unsaved = false
        if !fail {
            do {
                try process(request, element, lie: lie)
                status = .ok
                synced = request.type == .flush && !lie
                unsaved = lie && cache.dirtyBytes > 0
            } catch is BadSectorRead {
                // Counted in stats; a log line per guest read would flood the driver log.
            } catch {
                recordError(error)
            }
        }
        let success = reply(element, status: status)
        if unsaved, success { state.noteUnsavedLie() }
        if state.complete(request.type, success: success, number: number, lied: lie, synced: synced,
                          now: .now, date: Date()) == .checkCut, settleCut() {
            onCut()
        }
    }

    private func process(_ request: FaultDiskRequest, _ element: VZVirtioQueueElement, lie: Bool) throws {
        switch request.type {
        case .read:
            if let range = sectors(request) {
                let hits = table.readHits(range)
                if !hits.isEmpty {
                    recordFirstHits(stats.recordRead(hits: hits))
                    throw BadSectorRead()
                }
            }
            try element.write(current(length: request.length, offset: request.offset))
        case .write:
            var data = try element.readBytes(withExactLength: request.length)
            let plan = sectors(request).map(table.planWrite)
            // A write that is lost entirely touches nothing, not even a read of the old data.
            let lostEntirely = plan != nil && plan?.lost == sectors(request).map { [$0] }
            for lost in lostEntirely ? [] : plan?.lost ?? [] {
                // Keep what the guest would read there now, so one cache write covers the request.
                let offset = Int64(lost.start) * Int64(FaultDiskRequest.sectorSize)
                let length = Int(lost.count) * FaultDiskRequest.sectorSize
                let start = data.startIndex + Int(offset - request.offset)
                data.replaceSubrange(start..<(start + length), with: try current(length: length, offset: offset))
            }
            if !lostEntirely { try store(data, request) }
            if let plan { try repair(plan) }
        case .flush:
            // Not inside FaultDiskCache.flush: a write-back for room or for a stop never lies.
            if !lie { try cache.flush(to: file) }
        case .getID:
            try element.write(serial.prefix(request.length))
        }
    }

    private func sectors(_ request: FaultDiskRequest) -> SectorRange? {
        guard request.length > 0 else { return nil }
        return SectorRange(start: request.sector, count: UInt64(request.length / FaultDiskRequest.sectorSize))
    }

    /// The file with unflushed writes on top: what the guest reads.
    private func current(length: Int, offset: Int64) throws -> Data {
        var data = try file.read(length: length, offset: offset)
        try cache.overlay(&data, offset: offset)
        return data
    }

    /// Save the table before the guest hears success, so a reply never outruns the repair.
    private func repair(_ plan: BadSectorTable.WritePlan) throws {
        // The lost sectors are gone whether or not the save below succeeds.
        recordFirstHits(stats.recordWrite(plan))
        guard !plan.repaired.isEmpty else { return }
        var next = table
        next.apply(plan)
        let sectors = plan.repaired.reduce(0) { $0 + $1.count }
        do {
            try BadSectorStore.save(next, instanceDir: dir)
        } catch {
            state.recordBadSectors(.sectorsSaveFailed, .init(entryID: nil, kind: .repairOnWrite, sectors: sectors,
                                                              revision: table.revision), date: Date())
            throw error
        }
        // A failed save leaves the sectors bad and the write unacknowledged.
        stats.recordRepair(plan)
        // Log an entry once, when its last sector is repaired; a line per write would push out the time faults.
        let healed = table.entries.filter { old in plan.hits.contains(old.id) && !next.entries.contains { $0.id == old.id } }
        table = next
        for entry in healed {
            state.recordBadSectors(.sectorsRepaired, .init(entryID: entry.id, kind: entry.kind, sectors: entry.sectors,
                                                            revision: table.revision), date: Date())
        }
    }

    private func recordFirstHits(_ ids: [UUID]) {
        for id in ids {
            let entry = table.entries.first { $0.id == id }
            state.recordBadSectors(.sectorsFirstHit, .init(entryID: id, kind: entry?.kind, sectors: entry?.sectors ?? 0,
                                                            revision: table.revision), date: Date())
        }
    }

    private func store(_ data: Data, _ request: FaultDiskRequest) throws {
        if flushNegotiated {
            let before = cache.pressureFlushes
            try cache.write(data, offset: request.offset, writer: file)
            if cache.pressureFlushes != before { state.noteWriteBack() }
        } else {
            // A previous driver may have left dirty sectors across a reset.
            if cache.dirtyBytes > 0 {
                try cache.flush(to: file)
                state.noteWriteBack()
            }
            try file.write(data, offset: request.offset)
        }
    }

    /// Status is the final writable byte, including on errors and short GET_ID replies.
    @discardableResult
    private func reply(_ element: VZVirtioQueueElement, status: FaultDiskRequest.Status) -> Bool {
        defer { element.returnToQueue() }
        guard var pad = FaultDiskRequest.statusPadding(writableBytes: element.writeBuffersAvailableByteCount) else { return false }
        do {
            if pad > 0 {
                let zeros = Data(count: min(pad, 65536))
                while pad > 0 {
                    let count = min(pad, zeros.count)
                    try element.write(zeros.prefix(count))
                    pad -= count
                }
            }
            var byte = status.rawValue
            try element.writeBuffer(&byte, exactLength: 1)
            return status == .ok
        } catch {
            log("fault disk: can't write status: \(error)")
            return false
        }
    }

    private func recordError(_ error: Error) {
        if let failure = error as? FaultDiskFile.Failure {
            state.recordHostError(failure.operation, errno: failure.code, date: Date())
        }
        log("fault disk: \(error)")
    }

    private func drain() {
        // A fault past its time ends here, before a new request is decided, so a scenario's next
        // step is armed first and that request meets it.
        state.expire(now: .now, date: Date())
        while true {
            // Completing a delayed request can end the fault, which releases the rest.
            if let action = state.takeHeldAction() {
                let pending = held
                held = []
                if action == .release {
                    for item in pending { complete(item.request, item.element, number: item.number) }
                }
                continue
            }
            // Delayed requests whose time has come, in arrival order.
            guard let first = held.first, let due = first.due, due <= .now, state.phase != .cut else { break }
            held.removeFirst()
            complete(first.request, first.element, number: first.number)
        }
        // The next scenario step, once the last one has ended and released what it held.
        if advanceScenario() { onCut() }
        if state.phase == .idle, scenario?.isRunning != true { replaySource = nil }
        scheduleDelay()
        record.append(state.takeEvents())
    }

    private func scheduleDelay() {
        let due = state.phase == .cut ? nil : held.first?.due
        guard due != scheduledDue else { return }  // Most calls find nothing to change.
        scheduledDue = due
        guard let due else {
            delayTimer.schedule(deadline: .distantFuture)
            return
        }
        let wait = ContinuousClock.now.duration(to: due)
        let nanoseconds = max(0, wait.components.seconds * 1_000_000_000 + wait.components.attoseconds / 1_000_000_000)
        delayTimer.schedule(deadline: .now() + .nanoseconds(Int(nanoseconds)), leeway: .milliseconds(1))
    }

    private var armedCache: DiskFaultEvent.ArmedCache {
        .init(dirtyBytes: cache.dirtyBytes, pressureFlushes: cache.pressureFlushes)
    }

    /// A power cut's trigger was met: cuts the power, or calls it off when the cache isn't what the
    /// cut asked for. True if the power is cut. The one place that decides.
    private func settleCut() -> Bool {
        guard let fault = state.fault else { return false }
        let started = ContinuousClock.now
        switch fault.decide(cache.entries, replaying: replaySource?.entries ?? []) {
        case .cut(let entries):
            state.commitCut(now: .now, date: Date())
            cut(fault, entries, since: started)
            return true
        case .callOff(let entries, let mismatch):
            var info = saveRecord(fault, entries, mismatch: mismatch)
            info.mismatch = mismatch
            state.callOffCut(info, date: Date())
            let stay = scenario?.addsBadSectors == true ? "; bad sectors added by earlier steps aren't undone" : ""
            scenario?.fail(mismatch.description + stay, &state, date: Date())
            return false
        }
    }

    /// `entries` serve the write-back and the record, so they can't disagree. `started`: when picking them began.
    private func cut(_ fault: DiskFaultSpec, _ entries: [FaultCutEntry], since started: ContinuousClock.Instant) {
        var (result, failure) = cache.cut(entries, algorithm: fault.cutAlgorithm, to: file)
        result.writeBackMilliseconds = Self.milliseconds(since: started)
        // The VM stops either way; a failed write-back is not retried by the stop.
        if let failure { recordError(failure) }
        let records = fault.recordCut == true
        let info = records ? saveRecord(fault, entries, result: result) : nil
        if fault.keepImage == true { imageID = info?.recordID ?? UUID() }
        state.recordPowerCut(droppedBytes: result.droppedBytes, pressureFlushes: cache.pressureFlushes,
                             cut: fault.liesOnFlush || records ? result : nil, cutInfo: info, date: Date())
        scenario?.end(.powerCut, &state, date: Date())
        drain()
        record.sync()
    }

    /// "0.28.0 (480)": the build number tells builds between two releases apart.
    private static let version: String = {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String, let build = info?["CFBundleVersion"] as? String else { return "unknown" }
        return "\(version) (\(build))"
    }()

    /// A record that can't be saved doesn't undo the cut; the event says so.
    private func saveRecord(_ fault: DiskFaultSpec, _ entries: [FaultCutEntry], result: FaultDiskCutResult? = nil,
                            mismatch: FaultCutMismatch? = nil) -> FaultCutInfo {
        let started = ContinuousClock.now
        var info = fault.cutInfo ?? FaultCutInfo()
        let saved = FaultCutRecord(
            driverVersion: Self.version,
            runID: state.runID, diskID: diskID, capacitySectors: file.sectors, date: Date(), scenario: state.scenarioStep,
            condition: .init(fault),
            situation: .init(armedDirtyBytes: state.armedCache?.dirtyBytes ?? 0,
                             pressureFlushes: cache.pressureFlushes - (state.armedCache?.pressureFlushes ?? 0),
                             liedFlushes: state.counts.liedFlushes, lastSyncedFlush: state.counts.lastSyncedFlush,
                             badSectorRevision: table.revision),
            sourceSituation: replaySource?.situation,
            entries: entries, result: result, mismatch: mismatch)
        do {
            info.sha256 = try FaultCutStore.save(saved, instanceDir: dir)
            info.recordID = saved.cutID
            log("fault disk: recorded \(entries.count) blocks of the power cut in \(Self.milliseconds(since: started)) ms")
        } catch {
            log("fault disk: can't save the power cut's record: \(error)")
            info.saveError = "\(error)"
        }
        return info
    }

    /// Everything about a power cut that can be refused before it is armed. Returns the record it
    /// replays, exactly the file the person confirmed.
    private func prepareCut(_ fault: DiskFaultSpec?, replaySHA256: String?) throws -> FaultCutRecord? {
        guard let fault, fault.recordCut == true else { return nil }
        try FaultCutStore.checkRoom(instanceDir: dir)
        if fault.keepImage == true { try FaultCutImage.checkCloning(instanceDir: dir) }
        try fault.checkBlocks(capacitySectors: file.sectors)
        guard let replay = fault.replayCut else { return nil }
        let source = try FaultCutStore.load(instanceDir: dir, id: replay.source)
        guard source.sha256 == replaySHA256 else { throw DriverError("the record to replay changed since it was confirmed") }
        try fault.checkReplay(source, diskID: diskID, capacitySectors: file.sectors)
        return source.record
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let took = start.duration(to: .now).components
        return Int(took.seconds) * 1000 + Int(took.attoseconds / 1_000_000_000_000_000)
    }

    func control(_ request: DriverControl.Request, editRefusal: String?,
                 afterSend: inout (@Sendable () -> Void)?) -> DriverControl.Response {
        queue.sync {
            state.expire(now: .now, date: Date())
            drain()
            defer { drain() }
            switch request.op {
            case .faultStatus, .faultSectors:
                var status = state.status(cache: cache, flushNegotiated: flushNegotiated, now: .now, date: Date())
                status.badSectors = BadSectorSummary(diskID: diskID, revision: table.revision, entries: table.entries.count, stats: stats)
                status.scenario = scenario?.status(now: .now)
                status.armRequestID = currentArmRequestID
                return .init(ok: true, faultStatus: status, badSectors: request.op == .faultSectors ? table : nil)
            case .faultEditSectors:
                guard let edit = request.faultEditSectors else { return .failure("missing faultEditSectors payload") }
                // A state refusal is recorded like any other answer, so a retry gets the same one.
                return requests.edit(edit) {
                    // The scenario's steps were checked against the table as it was.
                    if scenario?.isRunning == true { return .failure("a scenario is running") }
                    // DriverCore refuses while stopping too, but a guest shutdown reaches it later.
                    if state.isStopping || state.phase == .cut { return .failure("the VM is stopping") }
                    return editRefusal.map { .failure($0) } ?? editSectors(edit)
                }
            case .faultArm:
                guard let arm = request.faultArm else { return .failure("missing faultArm payload") }
                return requests.arm(arm) {
                    if scenario?.isRunning == true { return .failure("a scenario is running") }
                    do {
                        let fault = try arm.fault.validated()
                        let source = try prepareCut(fault, replaySHA256: arm.replaySHA256)
                        let decision = try state.arm(fault, flushNegotiated: flushNegotiated, cache: armedCache, now: .now, date: Date())
                        armRequestID = arm.requestID
                        replaySource = source
                        if decision == .checkCut {
                            guard settleCut() else {
                                return .failure(state.lastEvent?.cutInfo?.mismatch?.description ?? "the power cut was called off")
                            }
                            afterSend = onCut
                        }
                        return .init(ok: true)
                    } catch { return .failure("\(error)") }
                }
            case .faultClear:
                guard let clear = request.faultClear else { return .failure("missing faultClear payload") }
                do { try requests.validate(clear) } catch { return .failure("\(error)") }
                // A late cancel, or a late clear of a single fault, must not stop a newer scenario.
                if scenario?.isRunning == true || clear.scenarioID != nil {
                    guard scenario?.isRunning == true, scenario?.id == clear.scenarioID else {
                        return .failure(clear.scenarioID == nil ? "a scenario is running" : "that scenario is not running")
                    }
                }
                guard clear.armRequestID == nil || clear.armRequestID == currentArmRequestID else {
                    return .failure("that fault is no longer armed or active")
                }
                state.clear(now: .now, date: Date())
                scenario?.end(.cancelled, &state, date: Date())
                return .init(ok: true)
            case .faultScenarioStart:
                guard let start = request.faultScenario else { return .failure("missing faultScenario payload") }
                return requests.scenario(start) {
                    if let editRefusal { return .failure(editRefusal) }
                    guard !paused else { return .failure("the VM is paused") }
                    guard !state.isStopping, state.phase != .cut else { return .failure("the VM is stopping") }
                    guard scenario?.isRunning != true else { return .failure("a scenario is already running") }
                    guard state.isSettled else { return .failure("a fault is armed, active or releasing requests") }
                    let checked: FaultScenario, source: FaultCutRecord?
                    do {
                        checked = try start.scenario.validated(flushNegotiated: flushNegotiated)
                        if checked.addsBadSectors {
                            // Compared once: each step adds to the table as it is then.
                            guard start.diskID == diskID else { return .failure("the scenario is for another disk") }
                            guard start.expectedRevision == table.revision else {
                                return .failure("the bad-sector table has changed (revision \(table.revision))")
                            }
                            try checked.checkTable(table, capacitySectors: file.sectors)
                        }
                        source = try prepareCut(checked.powerCut, replaySHA256: start.replaySHA256)
                    } catch {
                        return .failure("\(error)")
                    }
                    scenario = FaultScenarioRun(id: start.requestID, scenario: checked)
                    replaySource = source
                    if advanceScenario() { afterSend = onCut }
                    return .init(ok: true)
                }
            default: return .failure("unknown request")
            }
        }
    }

    /// The request behind the single fault armed or active now, if any.
    private var currentArmRequestID: String? {
        scenario?.isRunning != true && (state.phase == .armed || state.phase == .active) ? armRequestID : nil
    }

    /// Runs the scenario's steps whose turn has come; true if the power was cut.
    private func advanceScenario() -> Bool {
        while scenario?.isRunning == true {
            switch scenario?.advance(&state, flushNegotiated: flushNegotiated, cache: armedCache, paused: paused,
                                   now: .now, date: Date()) {
            case .checkCut?: return settleCut()
            case .addBadSectors(let entry)?:
                var failure: String?
                do { try addBadSectors(entry) } catch { failure = "\(error)" }
                scenario?.completeAddition(failure: failure, &state, date: Date())
            default: return false
            }
        }
        return false
    }

    /// A scenario's step: adds to the table as it is now and saves it before the next request.
    private func addBadSectors(_ entry: BadSectorEntry) throws {
        guard state.phase != .cut else { throw BadSectorTable.Failure("the VM has lost power") }
        var next = table
        try next.add(entry, capacitySectors: file.sectors)
        try BadSectorStore.save(next, instanceDir: dir)
        recordSectors(.sectorsAdded, next.entries.first { $0.id == entry.id }, next)
        table = next
    }

    private func recordSectors(_ kind: DiskFaultEvent.Kind, _ entry: BadSectorEntry?, _ next: BadSectorTable) {
        state.recordBadSectors(kind, .init(entryID: entry?.id, kind: entry?.kind,
                                           sectors: entry?.sectors ?? table.entries.reduce(0) { $0 + $1.sectors },
                                           revision: next.revision), date: Date())
    }

    private func editSectors(_ edit: FaultSectorsEdit) -> DriverControl.Response {
        guard state.phase != .cut else { return .failure("the VM has lost power") }
        var next = table
        do {
            try edit.apply(to: &next, runID: state.runID, capacitySectors: file.sectors)
            try BadSectorStore.save(next, instanceDir: dir)
        } catch { return .failure("\(error)") }
        let removed = edit.remove.flatMap { id in table.entries.first { $0.id == id } }
        // The table merges overlapping input ranges; log what it actually stored.
        let added = edit.add.flatMap { add in next.entries.first { $0.id == add.id } }
        let entry = added ?? removed
        let kind: DiskFaultEvent.Kind = edit.add != nil ? .sectorsAdded : removed != nil ? .sectorsRemoved : .sectorsCleared
        recordSectors(kind, entry, next)
        table = next
        return .init(ok: true, badSectors: table)
    }

    /// A cut that got here first owns the stop. Otherwise release holds before ACPI shutdown.
    func beginStop() -> Bool {
        queue.sync {
            state.stop(now: .now, date: Date())
            scenario?.end(.vmStopped, &state, date: Date())
            drain()
            return state.phase != .cut
        }
    }

    func cancelStop() {
        queue.sync { state.cancelStop() }
    }

    /// The VM is off. No more guest writes can race the final write-back.
    func finish() {
        queue.sync {
            timer.cancel()
            delayTimer.cancel()
            guard state.phase != .cut else { return keepImage() }
            state.stop(now: .now, date: Date())
            scenario?.end(.vmStopped, &state, date: Date())
            held = []  // A guest-initiated shutdown may have invalidated pending elements.
            do {
                try cache.flush(to: file)
            } catch {
                recordError(error)
                log("fault disk: final flush failed; unflushed data was lost")
            }
            drain()
        }
    }
}

@available(macOS 27, *)
extension FaultBlockDevice {
    /// After a cut, with the VM off and the disk still locked: nothing has written to it since.
    private func keepImage() {
        guard let id = imageID else { return }
        imageID = nil
        var failure: String?
        do { try file.clone(instanceDir: dir, id: id) } catch { failure = "\(error)" }
        log("fault disk: \(failure.map { "can't keep the disk after the power cut: \($0)" } ?? "kept the disk after the power cut")")
        state.recordCutImage(id, error: failure, date: Date())
        record.append(state.takeEvents())
        record.sync()
    }
}

/// A read refused by the bad-sector table. Not a host error.
private struct BadSectorRead: Error {}

private struct FaultDiskFile: FaultDiskWriter {
    struct Failure: Error {
        let operation: DiskFaultEvent.HostError.Operation
        let code: Int32
    }

    private let handle: FileHandle
    let sectors: UInt64

    init(_ disk: InstanceSpec.FaultDisk) throws {
        let fd = open(disk.image.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw DriverError("open \(disk.image.path): \(String(cString: strerror(errno)))") }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        // The app edits a stopped VM's bad-sector table under the same lock (docs/27 chapter 9).
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw DriverError("\(disk.image.lastPathComponent) is in use by another process")
        }
        sectors = try disk.capacitySectors(fd: fd)
    }

    func read(length: Int, offset: Int64) throws -> Data {
        var data = Data(count: length)
        let n = data.withUnsafeMutableBytes { pread(handle.fileDescriptor, $0.baseAddress, length, offset) }
        guard n == length else { throw Failure(operation: .read, code: n < 0 ? errno : EIO) }
        return data
    }

    func write(_ data: Data, offset: Int64) throws {
        let n = data.withUnsafeBytes { pwrite(handle.fileDescriptor, $0.baseAddress, $0.count, offset) }
        guard n == data.count else { throw Failure(operation: .write, code: n < 0 ? errno : EIO) }
    }

    func sync() throws {
        guard fsync(handle.fileDescriptor) == 0 else { throw Failure(operation: .sync, code: errno) }
    }

    func clone(instanceDir: URL, id: UUID) throws {
        try FaultCutImage.save(disk: handle.fileDescriptor, instanceDir: instanceDir, id: id)
    }
}

/// The event log contains counters and fault metadata only.
private struct FaultDiskRecord {
    private let handle: FileHandle
    private let encoder = JSONEncoder()
    private var linesSinceTrim = 0

    init(dir: URL) throws {
        let path = dir.appending(path: "hanalima-fault-events.jsonl").path
        let fd = open(path, O_RDWR | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw DriverError("open \(path): \(String(cString: strerror(errno)))") }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw DriverError("expected a regular event log at \(path)")
        }
        try trim(keeping: 199)
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
    }

    /// Ignore a partial line left by a driver that died during a write.
    private mutating func trim(keeping count: Int) throws {
        try handle.seek(toOffset: 0)
        let data = try handle.readToEnd() ?? Data()
        let end = data.lastIndex(of: 10).map { $0 + 1 } ?? 0
        let lines = data[..<end].split(separator: 10)
        let start = lines.suffix(count).first?.startIndex ?? end
        if start > 0 || end != data.count {
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: data[start..<end])
        }
        linesSinceTrim = 0
    }

    mutating func append(_ events: [DiskFaultEvent]) {
        for event in events {
            do {
                var line = try encoder.encode(event)
                line.append(10)
                try handle.write(contentsOf: line)
                linesSinceTrim += 1
                if linesSinceTrim > 400 { try trim(keeping: 200) }
            } catch {
                log("fault disk: can't record \(event.kind): \(error)")
            }
        }
    }

    func sync() {
        if fsync(handle.fileDescriptor) != 0 { log("fault disk: can't sync event log: \(String(cString: strerror(errno)))") }
    }
}
