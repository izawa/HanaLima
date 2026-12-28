import AgentKit
import Foundation
import LimaKit
import MCPKit
import NetworkKit
import WirelessKit

enum WirelessWork {
    case loss(from: String, to: String, dB: Double?, oneWay: Bool, changes: [LossTable.Change])
    /// `scenario` is the draft with the NICs that the VMs had when it was asked.
    case run(ScenarioDraft, scenario: LossScenario)
    case stop(UUID)
}

/// The `wireless` tool (docs/14 §12): the losses of a simulated Wi-Fi network, and its scenarios.
/// A `run` job lasts as long as its scenario; the call returns once the helper took it.
/// A change needs the person's approval unless MCP made the network and every VM in it: others share its air.
extension DeviceJobs {
    private static let acceptTime: Duration = .seconds(15)

    func wireless(_ arguments: MCPKit.JSONValue, asked: Int) async throws -> String {
        try await call("wireless", arguments, asked: asked, noted: Self.acceptTime) { [self] args in
            // Off the main thread: a long scenario takes a second to read.
            let command = try await Task.detached { try WirelessCommand(args) }.value
            do {
                let network = try WirelessInspection.find(command.network, among: try WirelessNetwork.all().networks)
                let vms = try await vms()
                let (work, summary) = try await plan(command.action, network, Radios(of: network.id, among: vms))
                let isMCPs = isMCPs(network.id, among: vms)
                return (.wireless(network, work, unasked: isMCPs), "wireless \(summary) in \(network.name)", !isMCPs)
            } catch { throw Failure.invalid(Self.wirelessMessage(error)) }
        }
    }

    private func plan(_ action: WirelessCommand.Action, _ network: WirelessNetwork, _ radios: Radios) async throws -> (WirelessWork, String) {
        // Only asked: nothing is registered or started anew before the approval. Without an answer the job finds out.
        let running = await Self.answer(of: network.id)?.scenario?.id
        switch action {
        case .loss(let from, let to, let dB, let oneWay):
            let changes = try radios.changes(from: from, to: to, dB: dB, oneWay: oneWay)
            guard running == nil else { throw WirelessRefusal.scenarioRunning }
            let value = WirelessInspection.number(dB ?? network.defaultLoss)
            return (.loss(from: from, to: to, dB: dB, oneWay: oneWay, changes: changes), "loss \(from) \(oneWay ? "->" : "<->") \(to) \(value) dB")
        case .run(let draft):
            let scenario = try draft.resolved(radios)
            guard running == nil else { throw WirelessRefusal.scenarioRunning }
            return (.run(draft, scenario: scenario), "run \(WirelessInspection.number(scenario.duration)) s")
        case .stop(let run):
            guard running == run else { throw Failure.invalid("that run isn't running") }
            return (.stop(run), "stop")
        }
    }

    /// The VMs as Lima has them now: a terminal may have changed them.
    private func vms() async throws -> [LimaInstance] {
        guard let vms = await model.refreshAndReadList() else { throw Failure.invalid("can't read the VMs from Lima now; nothing was changed, try again") }
        return vms
    }

    /// Whether MCP made the network and every VM that is in it, or might be.
    private func isMCPs(_ network: UUID, among vms: [LimaInstance]) -> Bool {
        guard state.ownsWireless(network), (try? Radios.checkReadable(vms)) != nil else { return false }
        return Radios(of: network, among: vms).radios.allSatisfy { radio in
            model.metadata[radio.vm.name].map { model.agentGains(of: radio.vm, id: $0.id)?.isEmpty == true } == true
        }
    }

    /// In English, and without a path of the Mac.
    static func wirelessMessage(_ error: Error) -> String {
        if case Failure.invalid(let message) = error { return message }
        if case BuildJobs.Failure.invalid(let message) = error { return message }
        let text = error.localizedDescription
        guard error is WirelessRefusal || error is LossScenario.Problem || (error is NetdControl.Failure && !text.contains("/")) else {
            return "the network's helper can't be started or reached; the user can look at the network in HanaLima (Networks)"
        }
        return text
    }

    /// Off the main thread: it waits for launchd and the helper.
    private func change<T: Sendable>(_ body: @escaping @Sendable (WirelessNetworks) async throws -> T) async throws -> T {
        guard let tool = AppModel.wirelessTool else { throw Failure.invalid("this build has no helper for Wi-Fi networks") }
        return try await Task.detached { try await body(tool) }.value
    }

    // MARK: - Running

    func runWireless(_ work: WirelessWork, in network: WirelessNetwork, unasked: Bool, jobID: String) async {
        func record(_ outcome: String, _ message: String) {
            state.jobs.record(jobID, JobTargetResult(target: network.name, outcome: outcome, message: message))
        }
        do {
            // First, since it may have to wait for others that change networks.
            try await change { try await $0.registerIfDefined(network.id) }
            // The person may have taken minutes to approve, or connected a VM of theirs without being asked.
            let vms = try await vms(), radios = Radios(of: network.id, among: vms)
            guard !unasked || isMCPs(network.id, among: vms) else { throw Failure.invalid("STALE: a VM that MCP didn't make joined the network; try again, which asks for approval") }
            switch work {
            case .loss(let from, let to, let dB, let oneWay, let changes):
                guard (try? radios.changes(from: from, to: to, dB: dB, oneWay: oneWay)) == changes else { throw Failure.invalid(Self.stale) }
                guard stillWanted(jobID) else { throw Failure.invalid(Self.withdrawn) }
                let failure = await sent { _ = try await $0.ask(network.id, changes) }
                let now = await Self.answer(of: network.id)
                if let failure {
                    guard let now else { return record("unverified", Self.unverified) }
                    guard changes.allSatisfy({ change in now.losses.first { $0.direction == change.direction }?.dB == change.dB }) else { throw failure }
                    // A scenario that started meanwhile may have refused what was already so, or have come after the change.
                    guard now.scenario == nil else { return record("unverified", "a scenario is running: inspect wireless after it to see whether the loss changed") }
                }
                record("done", "set until the network's helper ends (10 minutes after its last VM stops); the user can save it in the app" + Self.silence(now))
            case .run(let draft, let scenario):
                guard (try? draft.resolved(radios))?.tracks == scenario.tracks else { throw Failure.invalid(Self.stale) }
                guard stillWanted(jobID) else { throw Failure.invalid(Self.withdrawn) }
                let failure = await sent { try await $0.run(scenario, names: radios.names, in: network.id) }
                let now = await Self.answer(of: network.id)
                // Although the answer got lost it may have started, and even ended. One that is refused leaves no record.
                if let failure, now?.scenario?.id != scenario.id, await Self.record(of: scenario.id, in: network.id) == nil { throw failure }
                let accepted = "accepted: run \(scenario.id.uuidString.lowercased()), lasts \(WirelessInspection.number(scenario.duration)) s" + Self.silence(now)
                if failure == nil { state.jobs.setNote(jobID, accepted) }
                await follow(scenario.id, in: network, jobID: jobID, accepted: failure == nil ? nil : accepted)
            case .stop(let run):
                guard stillWanted(jobID) else { throw Failure.invalid(Self.withdrawn) }
                if let failure = await sent({ try await $0.stopScenario(run, in: network.id) }) {
                    guard let now = await Self.answer(of: network.id) else { return record("unverified", Self.unverified) }
                    guard now.scenario?.id != run else { throw failure }
                }
                record("done", "stopped, or already over; the losses are what they were before")
            }
        } catch {
            fail(jobID, network.name, Self.wirelessMessage(error))
        }
    }

    /// Why a change failed, or seems to: the helper may have made it although its answer got lost.
    private func sent(_ body: @escaping @Sendable (WirelessNetworks) async throws -> Void) async -> Error? {
        do { try await change(body); return nil } catch { return error }
    }

    /// Nobody hears a change on empty air.
    private static func silence(_ now: WirelessControl.Response?) -> String {
        now?.connected.isEmpty == true ? "; no VM of this network is on the air now" : ""
    }

    private static let unverified = "no answer from the network's helper: inspect wireless to see whether it changed"
    private static let stale = "STALE: the VMs' radios changed; inspect wireless and try again"
    private static let withdrawn = "cancelled, or HanaLima can't save its MCP state; nothing was changed"

    /// Waits for the end of a run and records it. A cancelled job stops the run.
    /// `accepted` is the note still to give, once the run is seen.
    private func follow(_ run: UUID, in network: WirelessNetwork, jobID: String, accepted: String?) async {
        var accepted = accepted
        var silent = 0
        while true {
            if state.jobs.job(jobID)?.cancelRequested == true {
                _ = try? await change { try await $0.stopScenario(run, in: network.id) }
            }
            // Only those of the network's own socket: a deleted network must not come back.
            let answer = await Self.answer(of: network.id)
            if let answer, answer.scenario?.id != run {
                guard let record = await Self.record(of: run, in: network.id) else {
                    return state.jobs.record(jobID, JobTargetResult(target: network.name, outcome: "unverified", message: "it's over, but its record can't be read"))
                }
                var result = WirelessRunReport.result(record, network: network.name)
                if result.outcome == "done" {
                    // The note: `job` leaves out the messages of what went well, unless asked for.
                    result.message.map { state.jobs.setNote(jobID, $0) }
                    result.message = nil
                }
                return state.jobs.record(jobID, result)
            }
            if answer != nil, let note = accepted {
                state.jobs.setNote(jobID, note)
                accepted = nil
            }
            silent = answer == nil ? silent + 1 : 0
            if silent == 10 {
                return state.jobs.record(jobID, JobTargetResult(target: network.name, outcome: "unverified", message: "no answer from the network's helper: inspect wireless"))
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    @concurrent private nonisolated static func answer(of network: UUID) async -> WirelessControl.Response? {
        try? WirelessControl.send(.init(), to: network, timeout: 3)
    }

    @concurrent private nonisolated static func record(of run: UUID, in network: UUID) async -> ScenarioRecord? {
        ScenarioRecord.all(of: network).first { $0.id == run }
    }
}
