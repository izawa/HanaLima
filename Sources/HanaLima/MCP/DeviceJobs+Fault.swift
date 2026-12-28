import AgentKit
import Foundation
import LimaKit
import MCPKit

/// The VM a `fault` job was filed for.
struct FaultTarget {
    let vm: LimaInstance
    /// Its record's ID: a VM made again under the name isn't this one.
    let id: UUID
    let owned: Bool
}

enum FaultWork {
    case create(bytes: Int64)
    /// For this run of the VM. `usb`: what the approval sheet said about it, if there was one.
    /// `replay`: the record its power cut replays, as the sheet showed it.
    case start(FaultScenarioDraft, runID: String, usb: FaultCommand.USBUse, replay: FaultCutStore.Loaded?)
    /// The scenario, or the single `fault`, that was armed when asked.
    case clear(FaultDiskClear, fault: FaultSummary?)
    case clearSectors(AppModel.BadSectorDisk)
}

/// The `fault` tool (docs/27 chapter 14): what the 障害 tab does, as jobs. A `start` job lasts as
/// long as its scenario; the call returns once the driver took it, so the workload comes after.
extension DeviceJobs {
    private static let acceptTime: Duration = .seconds(15)
    private static let stopTime: Duration = .seconds(60)

    func fault(_ arguments: MCPKit.JSONValue, asked: Int) async throws -> String {
        try await call("fault", arguments, asked: asked, noted: Self.acceptTime) { [self] args in
            let command = try FaultCommand(args)
            guard let vm = model.instance(named: command.vm) else { throw Failure.invalid("unknown VM: \(command.vm)") }
            guard vm.usesHanaLimaDriver else { throw Failure.invalid("\(vm.name) isn't on HanaLima's driver, which fault disks need") }
            guard let id = recordID(of: vm) else { throw Failure.invalid("\(vm.name) has no HanaLima record yet; open the app once") }
            let target = FaultTarget(vm: vm, id: id, owned: isMCPs(vm, id))
            // The driver's answer of now, not of the app's last poll.
            let answer = vm.isRunning ? await model.refreshDriverStatus(vm) : nil
            let usb = command.cutsPower ? FaultCommand.USBUse(answer) : .none
            let approval = command.needsApproval(owned: target.owned, usb: usb)
            let (work, summary) = try await plan(command.action, vm, usb: usb)
            return (.fault(target, work), "fault \(summary) on \(vm.name)", approval)
        }
    }

    /// Whether MCP made the VM and it reaches nothing of the person's since.
    private func isMCPs(_ vm: LimaInstance, _ id: UUID) -> Bool { model.agentGains(of: vm, id: id)?.isEmpty == true }

    /// The ID of the VM's record, if the app and the file agree: a clone made in a terminal carries
    /// the original's until the app gives it its own.
    private func recordID(of vm: LimaInstance) -> UUID? {
        let id = InstanceMetadata.load(instanceDir: vm.instanceDir)?.id
        return id == model.metadata[vm.name]?.id ? id : nil
    }

    /// Checks what can be checked without doing anything in the guest, which may be the person's.
    private func plan(_ action: FaultCommand.Action, _ vm: LimaInstance, usb: FaultCommand.USBUse) async throws -> (FaultWork, String) {
        switch action {
        case .create(let bytes):
            if let reason = createBlock(vm.name) { throw Failure.invalid(reason) }
            return (.create(bytes: bytes), "create \(bytes >> 30) GiB")
        case .start(let draft):
            if let reason = startBlock(vm.name) { throw Failure.invalid(reason) }
            guard let status = model.armableStatus(vm.name) else { throw Failure.invalid(Self.notNow) }
            let cut = draft.powerCut
            if (cut?.liesOnFlush == true && status.lieOnFlushVersion == nil) || (cut?.recordCut == true && !status.recordsCuts)
                || (draft.addsBadSectors && status.badSectors == nil) {
                throw Failure.invalid(Self.oldDriver)
            }
            do { _ = try draft.validated(flushNegotiated: status.flushNegotiated) } catch { throw Failure.invalid(error.english) }
            let replay: FaultCutStore.Loaded?
            do { replay = try await model.checkPowerCut(cut, vm, status) } catch { throw Failure.invalid(Self.english(error)) }
            return (.start(draft, runID: status.runID, usb: usb, replay: replay), "start \(draft.steps.count) step\(draft.steps.count == 1 ? "" : "s")")
        case .clear:
            let status = try await faultStatus(vm)
            guard status.phase != .cut else { throw Failure.invalid("the power is being cut") }
            let scenario = status.scenario.flatMap { $0.result == nil ? $0.id : nil }
            guard scenario != nil || status.phase != .idle else { throw Failure.invalid("no fault or scenario to clear") }
            return (.clear(FaultDiskClear(runID: status.runID, scenarioID: scenario, armRequestID: status.armRequestID),
                           fault: Self.fault(status)), "clear")
        case .clearSectors:
            let runID = vm.isRunning ? try await faultStatus(vm).runID : nil
            if let reason = sectorsBlock(vm.name) { throw Failure.invalid(reason) }
            let disk: AppModel.BadSectorDisk
            do { disk = try await model.loadBadSectors(vm, runID: runID) } catch { throw Failure.invalid(Self.english(error)) }
            guard !disk.table.entries.isEmpty else { throw Failure.invalid("the disk has no bad sectors") }
            return (.clearSectors(disk), "clear_sectors")
        }
    }

    // MARK: - Why not now

    private static let noDisk = "no fault disk: stop the VM, then fault create"
    private static let oldDriver = "the VM runs an older HanaLima's driver: stop and start it"
    private static let noAnswer = "the VM's driver doesn't answer (starting, stopping or busy); try again"
    private static let notNow = "the disk isn't ready for a fault; see inspect faults"
    private static let withdrawn = "cancelled, or HanaLima can't save its MCP state; nothing was changed"
    private static let busy = "busy with another operation (an exec or a copy running in it, say); start faults before the workload"

    private func createBlock(_ name: String) -> String? {
        guard let vm = model.instance(named: name) else { return "unknown VM" }
        if vm.faultDiskID != nil { return "it already has a fault disk; see inspect faults" }
        if model.isBusy(name) { return "busy with another operation" }
        if model.isHibernated(name) { return "hibernated: start it, then stop it" }
        if vm.status != .stopped { return "not stopped: stop it first" }
        if model.isDisposable(name) { return "disposable mode is on; the user can turn it off in the app" }
        return model.faultDiskChangeBlocker(name) == nil ? nil : "fault disks need macOS 27"
    }

    private func startBlock(_ name: String) -> String? {
        guard let vm = model.instance(named: name) else { return "unknown VM" }
        guard vm.isRunning else { return vm.faultDiskID == nil ? Self.noDisk : "not running: start it first" }
        if model.isPaused(name) { return "paused" }
        if model.isBusy(name) { return Self.busy }
        guard let disk = model.faultDiskStates[name], !disk.unreachable else { return Self.noAnswer }
        guard disk.attached == true else {
            return vm.faultDiskID == nil ? Self.noDisk : disk.attached == nil ? Self.oldDriver
                : "this run started without the disk: stop and start the VM"
        }
        guard let status = disk.status else { return Self.noAnswer }
        if status.scenario.map({ $0.result == nil }) == true { return "a scenario is running: cancel its job or fault clear" }
        if status.phase != .idle || status.pending > 0 { return "a fault is armed, active or still releasing requests: wait or fault clear" }
        return nil
    }

    private func sectorsBlock(_ name: String) -> String? {
        switch model.badSectorState(name) {
        case .stopped: model.faultDiskID(name) == nil ? Self.noDisk : nil
        case .running, .paused: nil
        case .busy: "busy with another operation, or a scenario is running"
        case .unreachable: Self.noAnswer
        }
    }

    private static func fault(_ status: FaultDiskStatus) -> FaultSummary? { status.phase == .idle ? nil : status.armedFault }

    private func faultStatus(_ vm: LimaInstance) async throws -> FaultDiskStatus {
        guard vm.isRunning else { throw Failure.invalid("not running, so nothing is armed") }
        do {
            guard let status = try await AppModel.sendFaultRequest(.init(op: .faultStatus), to: vm.instanceDir).faultStatus else {
                throw Failure.invalid(Self.noAnswer)
            }
            return status
        } catch let failure as DriverControl.Failure {
            throw Failure.invalid(Self.english(failure))
        }
    }

    /// Runs `body`, in the app's one slot for looks at guest files if `draft` names any. A
    /// cancelled job stops the look.
    private func lookingAtFiles<T: Sendable>(of draft: FaultScenarioDraft, _ name: String, jobID: String,
                                             _ body: @escaping @MainActor () async throws -> T) async throws -> T {
        guard !draft.fileSteps.isEmpty else { return try await body() }
        guard model.isReady(name) else { throw Failure.invalid("the VM isn't ready yet, so its files can't be looked at") }
        let watch = Task {
            // Runs once the look below holds the slot. Only that look is stopped, never a later one.
            let own = model.faultScenarioProbe?.id
            while !Task.isCancelled, stillWanted(jobID) { try? await Task.sleep(for: .milliseconds(300)) }
            if !Task.isCancelled, let own, model.faultScenarioProbe?.id == own { model.cancelFaultScenarioProbe(name) }
        }
        defer { watch.cancel() }
        guard let result = try await model.withFaultScenarioProbe(name, body) else {
            throw Failure.invalid("the app is looking at guest files for another scenario, or waits for the user to confirm one; try again")
        }
        return result
    }

    /// Errors of the shared code in English. The app words most of them for the person; those left
    /// are rare, and one naming a file of the Mac is held back.
    static func english(_ error: Error) -> String {
        switch error {
        case Failure.invalid(let message): message
        case let problem as FaultScenario.Problem: problem.english
        case let file as AppModel.ScenarioFileError:
            "step \(file.step): \(file.path.replacing("\t", with: " ")): "
                + (file.reason?.english ?? "the guest couldn't be asked about the file (no answer in 10 s, or the VM changed); try again")
        case is AppModel.SectorTableChanged: "STALE: the bad-sector table changed; inspect faults and try again"
        case is CancellationError: "cancelled while looking at the guest's files; nothing was changed"
        case let failure as DriverControl.Failure where failure.isRefusal:
            failure.description == "unknown request" ? oldDriver : "the driver refused: \(FaultInspection.reason(failure.description))"
        case let failure as FaultCutRecord.Failure: FaultInspection.reason(failure.description)
        case let problem as FaultReplayProblem: problem.description
        case is DriverControl.Failure: noAnswer
        default: FaultInspection.reason((error as? BadSectorTable.Failure)?.description ?? error.localizedDescription)
        }
    }

    // MARK: - Running

    func runFault(_ work: FaultWork, on target: FaultTarget, jobID: String) async {
        let vm = target.vm, name = vm.name
        // The VM as asked: it may have been renamed, or deleted and made again, while this waited.
        guard let now = model.instance(named: name), now.instanceDir == vm.instanceDir,
              recordID(of: vm) == target.id, isMCPs(now, target.id) == target.owned else {
            return fail(jobID, name, "STALE: the VM changed or disappeared")
        }
        /// Asked right before each change: a cancel may come during the checks.
        func wanted() -> Bool {
            if stillWanted(jobID) { return true }
            fail(jobID, name, Self.withdrawn)
            return false
        }
        func done(_ message: String) {
            state.jobs.record(jobID, JobTargetResult(target: name, outcome: "done", message: message))
        }
        switch work {
        case .create(let bytes):
            if let reason = createBlock(name) { return fail(jobID, name, "STALE: " + reason) }
            guard wanted() else { return }
            do {
                try await model.changeFaultDiskNow(name, .create(bytes))
                guard let id = model.faultDiskID(name) else { return fail(jobID, name, "the disk isn't in the VM's settings") }
                done("added; from the next start the guest has it, empty, as \(FaultDiskRequest.guestPath(for: id))")
            } catch {
                fail(jobID, name, Self.english(error))
            }
        case .start(let draft, let runID, let usb, let replay):
            await runFaultStart(draft, vm, runID: runID, usb: usb, replay: replay, jobID: jobID)
        case .clear(let clear, let fault):
            // Only what was asked about, sent once: a repeat could end a later fault.
            guard let now = try? await faultStatus(vm), now.runID == clear.runID, now.phase != .cut,
                  now.scenario.flatMap({ $0.result == nil ? $0.id : nil }) == clear.scenarioID,
                  // A scenario moves from fault to fault; a single one is told apart by what it is.
                  clear.scenarioID != nil || (Self.fault(now) == fault && now.armRequestID == clear.armRequestID) else {
                return fail(jobID, name, "STALE: it ended or changed; inspect faults again")
            }
            guard wanted() else { return }
            do {
                _ = try await AppModel.sendFaultRequest(.init(op: .faultClear, faultClear: clear), to: vm.instanceDir)
                done("cleared; bad sectors stay")
            } catch let failure as DriverControl.Failure where !failure.isRefusal {
                state.jobs.record(jobID, JobTargetResult(target: name, outcome: "unverified", message: "no answer to the clear; inspect faults"))
            } catch {
                fail(jobID, name, Self.english(error))
            }
            await model.pollFaultDisk(name)
        case .clearSectors(let disk):
            if vm.isRunning { await model.refreshDriverStatus(vm) }
            if let reason = sectorsBlock(name) { return fail(jobID, name, "STALE: " + reason) }
            guard wanted() else { return }
            do {
                let table = try await model.editBadSectorsNow(disk, .removeAll)
                done("removed \(disk.table.entries.count) entries, revision \(table.revision)")
            } catch let failure as DriverControl.Failure where !failure.isRefusal {
                state.jobs.record(jobID, JobTargetResult(target: name, outcome: "unverified",
                                                         message: "no answer; see whether the table is empty (inspect faults) before trying again"))
            } catch {
                fail(jobID, name, Self.english(error))
            }
            if vm.isRunning { await model.pollFaultDisk(name) }
        }
    }

    private func runFaultStart(_ draft: FaultScenarioDraft, _ vm: LimaInstance, runID: String, usb: FaultCommand.USBUse,
                               replay: FaultCutStore.Loaded?, jobID: String) async {
        let name = vm.name, dir = vm.instanceDir
        // The VM as it is now: the person may have taken minutes to approve.
        func blocked() async -> String? {
            let answer = await model.refreshDriverStatus(vm)
            if draft.endsInPowerCut, usb == .none, FaultCommand.USBUse(answer) != .none {
                return "a USB device was attached meanwhile; start again with a new key (the user is asked)"
            }
            if let reason = startBlock(name) { return reason }
            return model.armableStatus(name)?.runID == runID ? nil : "the VM was started again"
        }
        if let reason = await blocked() { return fail(jobID, name, "STALE: " + reason) }
        guard stillWanted(jobID), let status = model.armableStatus(name) else { return fail(jobID, name, Self.withdrawn) }
        let start: FaultScenarioStart
        do {
            start = try await lookingAtFiles(of: draft, name, jobID: jobID) { [model] in
                try await model.prepareFaultScenario(vm, draft, status: status, approved: replay).start
            }
        } catch { return fail(jobID, name, Self.english(error)) }
        // Looking at files, at the sector table or at the record took time.
        if let reason = await blocked() { return fail(jobID, name, "STALE: " + reason) }
        guard stillWanted(jobID) else { return fail(jobID, name, Self.withdrawn) }
        let id = start.requestID
        do {
            try await model.sendFaultScenario(start, to: dir)
            state.jobs.setNote(jobID, Self.accepted(id))
        } catch {
            // Refused, unless a resend was refused because the first one had already cut the power.
            // No answer: `follow` finds out.
            let lost = (error as? DriverControl.Failure)?.isRefusal == false
            if !lost, await Self.record(of: id, dir) == nil { return fail(jobID, name, Self.english(error)) }
        }
        await model.pollFaultDisk(name)
        await follow(start, vm, watchingUSB: draft.endsInPowerCut && usb == .none, jobID: jobID)
    }

    private static func accepted(_ id: String) -> String { "accepted: scenario \(id)" }

    @concurrent private nonisolated static func record(of id: String, _ dir: URL) async -> DiskFaultEvent.ScenarioInfo? {
        DiskFaultEvent.lastRecord(ofScenario: id, instanceDir: dir)
    }

    @concurrent private nonisolated static func powerCut(of id: String, _ dir: URL) async -> DiskFaultEvent? {
        DiskFaultEvent.powerCut(ofScenario: id, instanceDir: dir)
    }

    @concurrent private nonisolated static func cutImage(ofRun id: String, _ dir: URL) async -> DiskFaultEvent? {
        DiskFaultEvent.cutImage(ofRun: id, instanceDir: dir)
    }

    /// Waits for the scenario's end, from the driver or, once that is gone, from the VM's events,
    /// and records it. A cancelled job ends the scenario and reports how that went; so does a USB
    /// device attached when `watchingUSB`: a power cut that nobody approved.
    private func follow(_ start: FaultScenarioStart, _ vm: LimaInstance, watchingUSB: Bool, jobID: String) async {
        let name = vm.name, dir = vm.instanceDir, id = start.requestID, jobs = state.jobs
        var cancelSent = false, usbSeen = false, usbCancelled = false, silent = 0
        func unverified(_ message: String) {
            jobs.record(jobID, JobTargetResult(target: name, outcome: "unverified", message: message))
        }
        func ended(_ result: FaultScenarioRun.Result, step: Int, total: Int, failure: String? = nil) async {
            // The next `vm start` must not come too early.
            let stopped = result == .powerCut ? await stops(vm) : true
            if usbCancelled, result == .cancelled {
                return fail(jobID, name, "cancelled (step \(step)/\(total)): a USB device was attached to the VM; start again with a new key (the user is asked)")
            }
            let cut = result == .powerCut ? await Self.powerCut(of: id, dir) : nil
            let asked = start.scenario.powerCut
            let image = asked?.keepImage == true ? await Self.cutImage(ofRun: start.runID, dir) : nil
            var row = FaultScenarioReport.result(vm: name, result, step: step, total: total, failure: failure, asked: asked, cut: cut, image: image)
            if usbSeen, result == .powerCut { row.message = (row.message.map { $0 + "; " } ?? "") + "a USB device was attached before the end, too late to cancel: tell the user" }
            // Its start was never answered. Not as the note: that would let the call return "running".
            if jobs.job(jobID)?.note == nil { row.message = (row.message.map { $0 + "; " } ?? "") + "scenario \(id)" }
            jobs.record(jobID, row)
            if !stopped { unverified("the power was cut, but the VM isn't reported stopped yet") }
        }
        while true {
            let asked = jobs.job(jobID)?.cancelRequested == true
            // Only a device seen: no answer may be a passing delay, and would end the test for nothing.
            if watchingUSB, !usbSeen, !asked {
                usbSeen = FaultCommand.USBUse(try? await AppModel.sendFaultRequest(.init(op: .status), to: dir)) == .attached
            }
            if !cancelSent, usbSeen || asked {
                let clear = FaultDiskClear(runID: start.runID, scenarioID: id)
                cancelSent = (try? await AppModel.sendFaultRequest(.init(op: .faultClear, faultClear: clear), to: dir)) != nil
                usbCancelled = cancelSent && usbSeen && !asked
            }
            let status = try? await AppModel.sendFaultRequest(.init(op: .faultStatus), to: dir).faultStatus
            if let status, status.runID == start.runID {
                silent = 0
                guard let scenario = status.scenario, scenario.id == id else {
                    if let record = await Self.record(of: id, dir), let result = record.result {
                        return await ended(result, step: record.step, total: record.total)
                    }
                    return status.scenario == nil ? fail(jobID, name, "the driver didn't get it; nothing was started")
                        : unverified("another scenario runs now; see inspect faults")
                }
                if jobs.job(jobID)?.note == nil { jobs.setNote(jobID, Self.accepted(id)) }
                if let result = scenario.result {
                    return await ended(result, step: scenario.step, total: scenario.total, failure: scenario.failure)
                }
                jobs.setCurrent(jobID, FaultScenarioReport.progress(scenario, phase: status.phase))
            } else {
                silent += 1
                // Another run of the VM, or none.
                let over = status != nil || model.instance(named: name).map { $0.status == .stopped } ?? true
                if over || silent % 5 == 3, let record = await Self.record(of: id, dir), let result = record.result {
                    return await ended(result, step: record.step, total: record.total)
                }
                if silent >= (over ? 3 : 30) { return unverified("the driver is gone and left no record of the end; see inspect faults") }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// Whether Lima reports the VM stopped within `stopTime`.
    private func stops(_ vm: LimaInstance) async -> Bool {
        let deadline = ContinuousClock.now + Self.stopTime
        while true {
            if await model.refreshAndReadList()?.first(where: { $0.name == vm.name })?.status == .stopped { return true }
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .seconds(1))
        }
    }
}
