import AgentKit
import Foundation
import LimaKit
import MCPKit
import NetworkKit

/// Single-operation jobs that may need the person's approval in the app.
@MainActor
@Observable
final class DeviceJobs {
    typealias Failure = DeviceArguments.Failure

    struct Request: Identifiable {
        enum Kind {
            case captureStart(network: CaptureTarget)
            case captureStop(network: CaptureTarget, capture: String)
            /// A change to the USB routes, with what saving it takes away from the VMs using it.
            case usbRoutes(PendingUSBRoutes, USBChange)
            /// Detach `device` from `vm` and let it come back, while the routes are still at `revision`.
            case usbReattach(device: USBDeviceRow, vm: String, revision: String)
            case fault(FaultTarget, FaultWork)
            /// `unasked`: all in it is MCP's, so nobody approves it.
            case wireless(WirelessNetwork, WirelessWork, unasked: Bool)
        }
        let jobID: String
        let kind: Kind
        var id: String { jobID }
    }

    struct CaptureTarget {
        let network: VirtualNetwork
        let runID: String?
        let owned: Bool
    }

    private(set) var awaitingApproval: [Request] = []
    @ObservationIgnored unowned let model: AppModel
    @ObservationIgnored let state: AgentState
    @ObservationIgnored private var activeWaits = 0
    /// Fewer than `VMJobs.maxWaits`: both together must leave connections free for `job` cancel.
    private static let maxWaits = 4
    /// Counts the times AI operations were turned off (`cancelAll`).
    @ObservationIgnored private(set) var generation = 0

    /// Only captures started through MCP during this launch, keyed by network.
    @ObservationIgnored private var started: [String: CaptureTool.Started] = [:]

    init(model: AppModel, state: AgentState) {
        self.model = model
        self.state = state
        state.observe { [weak self] in self?.pruneApprovals() }
    }

    /// Files the job `plan` describes (or finds the one already filed under the key) and waits
    /// for it as `wait` says. `plan` may take a moment (asking the drivers): a retry that
    /// overtakes it gets the same job from `submit`. `noted`: whatever `wait` says, first wait this
    /// long for the job's note or its end, when what comes next depends on it.
    func call(_ tool: String, _ arguments: MCPKit.JSONValue, asked: Int, noted: Duration = .zero,
              plan: (DeviceArguments) async throws -> (kind: Request.Kind, summary: String, needsApproval: Bool)) async throws -> String {
        let jobs = state.jobs
        jobs.expireStale()
        let args = try DeviceArguments(arguments)
        let job: Job
        do {
            if let existing = try jobs.existing(key: args.key, tool: tool, input: args.input) {
                job = existing
            } else {
                let planned = try await plan(args)
                // Turned off while the plan asked the drivers: nothing is filed for a later approval.
                guard asked == generation else { throw Failure.invalid("AI operations were turned off in HanaLima") }
                guard state.saveError == nil else { throw Failure.invalid("HanaLima can't save its MCP state") }
                let filed = try jobs.submit(key: args.key, tool: tool, input: args.input, summary: planned.summary,
                                            needsApproval: planned.needsApproval)
                job = filed.job
                let request = Request(jobID: job.id, kind: planned.kind)
                if !filed.isNew {
                    // A retry filed it while this call was planning.
                } else if planned.needsApproval {
                    awaitingApproval.append(request)
                    #if DEBUG
                    if ProcessInfo.processInfo.environment["HANALIMA_MCP_AUTO_APPROVE"] == "1" { approve(request) }
                    #endif
                } else {
                    Task { await run(request) }
                }
            }
        } catch JobStoreError.keyConflict(let id) {
            throw Failure.invalid("key already used by job \(id) with different arguments")
        }
        var current = jobs.job(job.id) ?? job
        if current.state == .running, activeWaits < Self.maxWaits {
            activeWaits += 1
            defer { activeWaits -= 1 }
            let start = ContinuousClock.now
            while current.state == .running, !Task.isCancelled {
                let wait = current.note == nil ? max(noted, .seconds(args.wait)) : .seconds(args.wait)
                let left = start + wait - .now
                guard left > .zero, let next = await jobs.wait(job.id, after: current.seq, timeout: left) else { break }
                current = next
            }
        }
        return JobStore.text(current, detail: true)
    }

    func approve(_ request: Request) {
        guard (try? state.jobs.approve(request.jobID)) != nil else { return }
        Task { await run(request) }
    }

    func deny(_ request: Request) {
        try? state.jobs.deny(request.jobID)
    }

    func cancelAll() {
        generation += 1
        for job in state.jobs.jobs where !job.state.isFinished && ["capture", "usb", "fault", "wireless"].contains(job.tool) {
            _ = try? state.jobs.cancel(job.id)
        }
    }

    private func pruneApprovals() {
        guard !awaitingApproval.isEmpty else { return }
        awaitingApproval.removeAll { state.jobs.job($0.jobID)?.state != .awaitingApproval }
    }

    private func run(_ request: Request) async {
        let id = request.jobID
        defer { state.jobs.finish(id) }
        guard state.jobs.job(id)?.cancelRequested == false else { return }
        switch request.kind {
        case .captureStart(let target):
            await runCapture(target, capture: nil, jobID: id)
        case .captureStop(let target, let capture):
            await runCapture(target, capture: capture, jobID: id)
        case .usbRoutes(let pending, let change):
            await runUSBRoutes(pending, change, jobID: id)
        case .usbReattach(let device, let vm, let revision):
            await runUSBReattach(device, vm: vm, revision: revision, jobID: id)
        case .fault(let target, let work):
            await runFault(work, on: target, jobID: id)
        case .wireless(let network, let work, let unasked):
            await runWireless(work, in: network, unasked: unasked, jobID: id)
        }
    }

    // MARK: - capture

    func capture(_ arguments: MCPKit.JSONValue, asked: Int) async throws -> String {
        try await call("capture", arguments, asked: asked) { args in
            let command = try CaptureTool(args)
            let name = command.network
            guard let network = model.virtualNetworks.first(where: { $0.name == name }) else { throw Failure.invalid("network not found") }
            guard network.isGuestOnly else { throw Failure.invalid("not a guest-only network") }
            let reading = NetworkObservation.Reading.load(network: name)
            let sample = Self.sample(reading)
            let target = CaptureTarget(network: network, runID: sample?.runID, owned: state.ownsNetwork(name))
            if let id = command.capture {
                let automatic = target.owned && started[name]?.id == id && started[name]?.isCurrent(sample) == true
                return (.captureStop(network: target, capture: id), "capture stop \(name)", !automatic)
            }
            if let reason = startBlock(name, reading) { throw Failure.invalid(reason) }
            return (.captureStart(network: target), "capture start \(name)", true)
        }
    }

    private static func sample(_ reading: NetworkObservation.Reading) -> NetworkObservation? {
        if case .sample(let sample) = reading { return sample }
        return nil
    }

    private func startBlock(_ name: String, _ reading: NetworkObservation.Reading) -> String? {
        if reading == .olderHelper || !FileManager.default.fileExists(atPath: NetworkPaths.control(for: name).path) {
            return "older helper: stop every VM on this network to replace the helper"
        }
        if case .sample(let sample) = reading,
           sample.capture.map(CaptureTool.isRecording) == true || started[name]?.isCurrent(sample) == true {
            return "a capture is already running"
        }
        return nil
    }

    private func runCapture(_ target: CaptureTarget, capture id: String?, jobID: String) async {
        let name = target.network.name
        let jobs = state.jobs
        func fail(_ message: String) {
            jobs.record(jobID, JobTargetResult(target: name, outcome: "failed", message: message))
        }
        guard state.saveError == nil else { return fail("HanaLima can't save its MCP state") }
        guard model.virtualNetworks.first(where: { $0.name == name }) == target.network, state.ownsNetwork(name) == target.owned else {
            return fail("STALE: network changed or disappeared")
        }
        let reading = NetworkObservation.Reading.load(network: name)
        let sample = Self.sample(reading)
        guard sample?.runID == target.runID else { return fail("STALE: helper changed") }
        let request: NetdControl.Request
        if let id {
            let remembered = started[name]?.id == id && started[name]?.isCurrent(sample) == true
            let recording = sample?.capture.map { $0.id == id && CaptureTool.isRecording($0) } == true
            guard remembered || recording else {
                return fail("STALE: no such capture running")
            }
            request = .init(op: .stopCapture, capture: id)
        } else {
            if let reason = startBlock(name, reading) { return fail("STALE: " + reason) }
            request = .init(op: .startCapture)
        }
        do {
            let reply = try await model.control(name, request)
            guard let capture = reply.capture else { return fail("missing capture in the helper's response") }
            if id == nil {
                started[name] = CaptureTool.Started(id: capture.id, sample: Self.sample(.load(network: name)))
            } else if started[name]?.id == id {
                started[name] = nil
            }
            jobs.setNote(jobID, CaptureTool.result(capture, stopping: id != nil))
            jobs.record(jobID, JobTargetResult(target: name, outcome: "done"))
        } catch {
            fail(CaptureTool.failure(error))
        }
    }
}
