import AgentKit
import Foundation
import LimaKit
import MCPKit
import NetworkKit
import WirelessKit

/// The `plan`, `apply` and `delete` tools (docs/14 §2, §4, stage 2): builds new guest-only
/// networks and VMs from a declaration, and deletes what MCP made. Plans live in memory for
/// ten minutes; jobs and the ledger of what MCP made are kept by `AgentState`.
@MainActor
@Observable
final class BuildJobs {
    enum Failure: Error { case invalid(String) }

    struct StoredPlan {
        let id: String
        let spec: TopologySpec
        let plan: TopologyPlan
        let expires: Date
    }

    /// A job waiting for the person (docs/14 §6.1): every delete, and a build that needs it
    /// (more memory than the Mac has, say).
    struct ApprovalRequest: Identifiable {
        enum Kind {
            /// The record id each VM had when the person was asked: a VM made again under the
            /// same name since is not the one approved. Networks have the job that made them, likewise.
            case delete(vms: [String], vmIDs: [String: UUID], networks: [String: String], wireless: [WirelessNetwork])
            case build(spec: TopologySpec, plan: TopologyPlan)
        }
        let jobID: String
        let kind: Kind
        var id: String { jobID }
    }

    static let planLifetime: TimeInterval = 600

    private(set) var awaitingApproval: [ApprovalRequest] = []
    @ObservationIgnored private var plans: [String: StoredPlan] = [:]
    @ObservationIgnored private unowned let model: AppModel
    @ObservationIgnored private let state: AgentState

    init(model: AppModel, state: AgentState) {
        self.model = model
        self.state = state
        state.observe { [weak self] in self?.pruneDeletes() }
    }

    /// The job already filed under `key` (a retry), checked before anything else.
    private func existing(key: String, tool: String, input: MCPKit.JSONValue) throws -> Job? {
        do { return try state.jobs.existing(key: key, tool: tool, input: input) } catch JobStoreError.keyConflict(let id) {
            throw Failure.invalid("key already used by job \(id) with different arguments")
        }
    }

    // MARK: - plan

    func plan(_ arguments: MCPKit.JSONValue) throws -> String {
        guard let object = arguments.objectValue else { throw Failure.invalid("arguments must be an object") }
        if let unknown = object.keys.first(where: { !["spec"].contains($0) }) { throw Failure.invalid("unknown argument: \(unknown)") }
        guard let json = object["spec"] else { throw Failure.invalid("spec is required") }
        let (spec, problems) = TopologySpec.decode(json)
        guard let spec else {
            return (["plan -\tblocked"] + problems.map(Self.problemLine)).joined(separator: "\n")
        }
        let plan = TopologyPlanner.plan(spec, facts: facts())
        // Unique across launches: a counter starting again at p1 made an `apply` retried with an
        // old key and "p1" look like that old request, which then answered with its old job.
        plans = plans.filter { $0.value.expires > .now }
        var id = Self.newPlanID()
        while plans[id] != nil { id = Self.newPlanID() }  // short for the client; never two alike
        let stored = StoredPlan(id: id, spec: spec, plan: plan, expires: Date.now.addingTimeInterval(Self.planLifetime))
        plans[id] = stored
        return plan.text(planID: id, expires: stored.expires)
    }

    static func newPlanID() -> String {
        "p" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
    }

    private static func problemLine(_ p: PlanProblem) -> String {
        "problem\t\(p.code)\t\(p.path)\t\(p.message)" + (p.alternative.map { "\talternative: \($0)" } ?? "")
    }

    private func facts(_ read: [LimaInstance]? = nil) -> PlannerFacts {
        let vms = read ?? model.instances
        return PlannerFacts(
            vms: vms.map { inst in
                let id = model.metadata[inst.name]?.id
                // Its forwards, and its SSH port (fixed in its config, or the one it has while running).
                let ssh = [inst.config?["ssh"]?["localPort"]?.intValue, inst.isRunning ? inst.sshLocalPort : nil]
                    .compactMap { $0 }.filter { $0 > 0 }.map { $0...$0 }
                let ports = PlannerFacts.ExistingVM.hostPorts(inst.config) + ssh
                let nics = (inst.networks ?? []).compactMap { n in
                    n.socket.flatMap { socket in n.macAddress.flatMap(DHCPReservation.normalizedMAC).map { "\(socket) \($0)" } }
                }
                guard let id, let entry = state.ownedVMs[id] else {
                    return .init(name: inst.name, id: id, ownedByMCP: false, hostPorts: ports, nics: nics)
                }
                return .init(name: inst.name, id: id, ownedByMCP: true,
                             made: .init(fingerprint: entry.fingerprint, madeSettings: entry.settings,
                                         settings: PlannerFacts.Made.settings(of: inst), usernet: inst.usesUsernet,
                                         group: model.metadata[inst.name]?.group, bootstrapPending: entry.bootstrapped != true,
                                         hasNoShares: inst.hasNoShares, wireless: RadioSetting(inst.wirelessOption)?.network),
                             hostPorts: ports, nics: nics)
            },
            networks: model.virtualNetworks,
            ownedNetworks: Set(model.virtualNetworks.map(\.name).filter(state.ownsNetwork)),
            templates: model.templates,
            physicalMemory: Int64(ProcessInfo.processInfo.physicalMemory),
            runningMemory: vms.filter(\.isRunning).reduce(0) { $0 + ($1.memory ?? 0) },
            hasDriver: AppModel.hasDriver, canUseCustomDevices: AppModel.hasWireless,
            // From the disk: `hanalima-wireless` changes them too.
            wireless: ((try? WirelessNetwork.all().networks) ?? []).map {
                .init(id: $0.id, name: $0.name, ownedByMCP: state.ownsWireless($0.id), vms: Radios(of: $0.id, among: vms).radios.map(\.vm.name))
            })
    }

    // MARK: - apply

    func apply(_ arguments: MCPKit.JSONValue) throws -> String {
        guard let object = arguments.objectValue else { throw Failure.invalid("arguments must be an object") }
        if let unknown = object.keys.first(where: { !["plan", "key"].contains($0) }) { throw Failure.invalid("unknown argument: \(unknown)") }
        guard let key = object["key"]?.stringValue, !key.isEmpty else { throw Failure.invalid("key is required") }
        guard let planID = object["plan"]?.stringValue else { throw Failure.invalid("plan is required") }
        if let job = try existing(key: key, tool: "apply", input: arguments) { return JobStore.text(job, detail: false) }
        guard let stored = plans[planID], stored.expires > .now else { throw Failure.invalid("unknown or expired plan; call plan again") }
        guard stored.plan.problems.isEmpty else { throw Failure.invalid("the plan is blocked by its problems; fix the spec and plan again") }
        // The Mac may have changed since the plan (a name taken, a network made).
        let now = TopologyPlanner.plan(stored.spec, facts: facts())
        guard now.fingerprint == stored.plan.fingerprint, now.problems.isEmpty else {
            throw Failure.invalid("PLAN_STALE: the Mac changed since the plan; call plan again")
        }
        if let error = state.saveError { throw Failure.invalid("HanaLima can't save its MCP state (\(error)); nothing was started") }
        // One build at a time: two would save networks.json over each other.
        if state.jobs.jobs.contains(where: { $0.tool == "apply" && !$0.state.isFinished }) {
            throw Failure.invalid("another build is running; wait for it with job, then plan again")
        }
        let summary = "build " + ([stored.plan.group].compactMap { $0 } + stored.plan.vms.map(\.name)).joined(separator: " ")
        let needsApproval = !now.approvals.isEmpty
        let (job, _) = try state.jobs.submit(key: key, tool: "apply", input: arguments, summary: summary, needsApproval: needsApproval)
        if needsApproval {
            enqueue(ApprovalRequest(jobID: job.id, kind: .build(spec: stored.spec, plan: now)))
        } else {
            Task { await run(stored.spec, now, jobID: job.id) }
        }
        return JobStore.text(job, detail: false)
    }

    private func run(_ spec: TopologySpec, _ plan: TopologyPlan, jobID id: String) async {
        let jobs = state.jobs
        func record(_ target: String, _ error: String?) {
            jobs.record(id, JobTargetResult(target: target, outcome: error == nil ? "done" : "failed", message: error))
        }
        // Once more with what Lima says now: the app's list can be behind a terminal by some seconds.
        let reusesAir = plan.wireless.contains { $0.action == .unchanged }
        if reusesAir || plan.vms.contains(where: { $0.action == .unchanged }) {
            guard let vms = await model.refreshAndReadList(), !reusesAir || (try? Radios.checkReadable(vms)) != nil else {
                record("plan", "a VM's settings can't be read; nothing was started")
                return finish(id)
            }
            let now = TopologyPlanner.plan(spec, facts: facts(vms))
            guard now.isStill(plan) else {
                record("plan", "PLAN_STALE: the Mac changed since the plan; plan again")
                return finish(id)
            }
        }
        /// The VMs this build is about: whatever is under one of the names later must be the same VM.
        /// Taken before the first wait since the plan was checked.
        var ids: [String: UUID] = [:]
        for vm in plan.vms where vm.action == .unchanged { ids[vm.name] = model.metadata[vm.name]?.id }
        // 1. Networks, with every reservation and the router in place before any VM starts:
        //    saving a network restarts its netd, which would cut running VMs off.
        for net in plan.networks where net.action == .create {
            if jobs.job(id)?.cancelRequested == true { return finish(id) }
            jobs.setCurrent(id, net.network.name)
            let error = await model.saveVirtualNetwork(net.network, replacing: nil) { jobs.job(id)?.cancelRequested == true ? Self.cancelled : nil }
            if error == nil { state.recordNetwork(net.network.name, job: id) }
            record(net.network.name, error)
            if error != nil { return finish(id) }
        }
        var air = Dictionary(uniqueKeysWithValues: plan.wireless.compactMap { net in net.id.map { (net.name, $0) } })
        for net in plan.wireless where net.action == .create {
            if jobs.job(id)?.cancelRequested == true { return finish(id) }
            jobs.setCurrent(id, net.name)
            do {
                guard let tool = AppModel.wirelessTool else { throw Failure.invalid("this build has no helper for Wi-Fi networks") }
                let made = try await Task.detached { try await tool.create(net.name) }.value
                state.recordWireless(made.id, job: id)
                air[net.name] = made.id
                await model.refreshWirelessNetworks()
                record(net.name, nil)
            } catch {
                record(net.name, DeviceJobs.wirelessMessage(error))
                return finish(id)
            }
        }
        // 2. VMs, stopped. A group that didn't exist is the build's, so a delete can remove it
        //    once it's empty.
        let groupIsNew = plan.group.map { model.groupLayout.index(ofGroup: $0) == nil } ?? false
        var failed: Set<String> = [], skipped: Set<String> = [], passed: Set<String> = []
        func isStill(_ name: String) -> Bool { ids[name].map { model.holds(name, $0) } == true }
        for vm in plan.vms where vm.action == .create {
            if jobs.job(id)?.cancelRequested == true { return finish(id) }
            if let error = state.saveError {
                record(vm.name, "not created: HanaLima can't save its MCP state (\(error))")
                return finish(id)
            }
            jobs.setCurrent(id, vm.name)
            if let error = await model.createNow(vm.options, template: vm.template, group: plan.group) {
                // A limactl error can quote the --set expression, including the script or the passphrase.
                record(vm.name, vm.bootScript == nil && vm.wifi == nil ? "create: \(error)" : "create failed (details withheld to protect bootScript and passphrases)")
                failed.insert(vm.name)
            } else if model.instance(named: vm.name).map({ isAsDeclared($0, vm) }) != true {
                // Never started, nor put in the ledger, which would exempt it from approval.
                record(vm.name, "created but not started: it shares Mac folders, has a NIC that wasn't declared, or its config can't be read (Lima's _config/default.yaml or override.yaml?); it is the user's VM now, to delete in the app")
                failed.insert(vm.name)
            } else if let recordID = model.metadata[vm.name]?.id, model.holds(vm.name, recordID) {
                ids[vm.name] = recordID
                func recordMade(settings: String?) {
                    state.recordVM(recordID, name: vm.name, job: id, fingerprint: vm.fingerprint, settings: settings, reach: Self.reach(vm))
                }
                // Without its settings until the fault disk and the radio are on: a build that ends in between
                // leaves a VM the next plan refuses to call unchanged.
                if vm.faultDiskGiB != nil || vm.wifi != nil { recordMade(settings: nil) }
                if let size = vm.faultDiskGiB {
                    do { try await model.changeFaultDiskNow(vm.name, .create(Int64(size) << 30)) } catch {
                        record(vm.name, "add the fault disk: \(DeviceJobs.english(error))")
                        failed.insert(vm.name)
                    }
                }
                if let wifi = vm.wifi, !failed.contains(vm.name) {
                    do {
                        guard let network = air[wifi.network] else { throw WirelessRefusal.noNetwork(wifi.network) }
                        try await model.changeRadio(of: vm.name, to: network)
                    } catch {
                        record(vm.name, "add the radio: \(DeviceJobs.wirelessMessage(error))")
                        failed.insert(vm.name)
                    }
                }
                if !failed.contains(vm.name), !isStill(vm.name) { record(vm.name, Self.replaced); failed.insert(vm.name) }
                if !failed.contains(vm.name) { recordMade(settings: model.instance(named: vm.name).flatMap(PlannerFacts.Made.settings)) }
                // Only once a VM made it exist.
                if groupIsNew, let group = plan.group, !state.ownsGroup(group), model.groupLayout.index(ofGroup: group) != nil {
                    state.recordGroup(group, job: id)
                }
            } else {
                record(vm.name, "created but not started: the new VM's record can't be read, so it can't be told from another; it is the user's VM now, to delete in the app")
                failed.insert(vm.name)
            }
        }
        // 3. Start in order; a failed router leaves the rest waiting (they'd have no way out).
        let routers = Set(plan.networks.compactMap { net in
            plan.vms.first { vm in vm.nics.contains { $0.network == net.network.name && $0.ip == net.network.router } }?.name
        })
        // A router that couldn't even be created fails its network's other VMs too.
        var routerFailed = !failed.isDisjoint(with: routers)
        for vm in plan.vms where !failed.contains(vm.name) {
            if jobs.job(id)?.cancelRequested == true { return finish(id) }
            if routerFailed && !routers.contains(vm.name) {
                jobs.record(id, JobTargetResult(target: vm.name, outcome: "skipped", message: "a router failed; not started"))
                skipped.insert(vm.name)
                continue
            }
            if vm.wifi?.role == .station, plan.vms.allSatisfy({ $0.wifi?.role != .ap || $0.wifi?.network != vm.wifi?.network || failed.contains($0.name) || skipped.contains($0.name) }) {
                jobs.record(id, JobTargetResult(target: vm.name, outcome: "skipped", message: "no access point of its network started; not started"))
                skipped.insert(vm.name)
                continue
            }
            jobs.setCurrent(id, vm.name)
            // An existing network may have been changed since the plan (made a bridge, say).
            // An uplink made a bridge would put the simulated Wi-Fi on the Mac's LAN.
            let changed = plan.networks.first { planned in
                guard vm.nics.contains(where: { $0.network == planned.network.name }) else { return false }
                let now = model.virtualNetworks.first { $0.name == planned.network.name }
                return planned.action == .existing && now != planned.network
                    || TopologyPlan.isUplink(planned.network.name, of: vm) && now?.mode != .guestOnly
            }?.network
            if let changed {
                record(vm.name, "\(changed.name) changed since the plan; not started (plan again)")
                failed.insert(vm.name)
                if routers.contains(vm.name) { routerFailed = true }
                continue
            }
            let error = await start(vm, id: ids[vm.name])
            if error != nil, routers.contains(vm.name) { routerFailed = true }
            if let error { record(vm.name, error); failed.insert(vm.name) }
        }
        // 4. Check what can be checked without running anything in the guests.
        jobs.setCurrent(id, nil)
        for vm in plan.vms where !failed.contains(vm.name) && !skipped.contains(vm.name) {
            let error = isStill(vm.name) ? await verify(vm, in: plan) : Self.replaced
            let disk = model.faultDiskID(vm.name).map { "fault disk \(FaultDiskRequest.guestPath(for: $0))" }
            jobs.record(id, JobTargetResult(target: vm.name, outcome: error == nil ? "done" : "failed", message: error ?? disk))
            if error == nil { passed.insert(vm.name) } else { failed.insert(vm.name) }
        }
        // guestOnlyL2 NICs, all within one wait. A guest may send nothing on one until it is
        // configured, which looks the same as a NIC that isn't connected: say so, don't fail it.
        var silent = plan.vms.filter { passed.contains($0.name) }.flatMap { vm in
            vm.nics.filter { plan.isL2($0.network) }.map { (vm.name, $0) }
        }
        for _ in 0..<30 where !silent.isEmpty {
            if jobs.job(id)?.cancelRequested == true { return finish(id) }
            var heard: [String: Set<String>] = [:]
            for network in Set(silent.map(\.1.network)) { heard[network] = await Self.heardMACs(on: network) }
            silent.removeAll { _, nic in DHCPReservation.normalizedMAC(nic.mac).map { heard[nic.network]?.contains($0) == true } == true }
            if !silent.isEmpty { try? await Task.sleep(for: .seconds(1)) }
        }
        for (vm, nic) in silent {
            jobs.record(id, JobTargetResult(target: "\(vm) l2:\(nic.network)", outcome: "unverified",
                                            message: "no frame from the NIC seen on the switch; a guest that sends nothing looks the same"))
        }
        // Who is on the air, by what the helper hears.
        for net in plan.wireless {
            guard let network = air[net.name] else { continue }
            let members = plan.vms.filter { passed.contains($0.name) && $0.wifi?.network == net.name }
            var waiting: [String: String] = [:]
            let deadline = ContinuousClock.now + .seconds(60)
            while true {
                if jobs.job(id)?.cancelRequested == true { return finish(id) }
                waiting = await Self.waiting(members, for: Set(plan.vms.filter { $0.wifi?.role == .ap && $0.wifi?.network == net.name }.map(\.name)), on: network, among: model.instances)
                if waiting.isEmpty || ContinuousClock.now > deadline { break }
                try? await Task.sleep(for: .seconds(1))
            }
            for vm in members {
                jobs.record(id, JobTargetResult(target: "\(vm.name) radio:\(net.name)", outcome: waiting[vm.name] == nil ? "done" : "unverified", message: waiting[vm.name]))
            }
        }
        // 5. Traffic, from inside the guests (docs/14 §2.3). A check that didn't pass is
        //    "unverified", not "can't reach": ICMP may be filtered, the site may be down.
        let checkScripts = TopologyVerification.scripts(for: plan)
        for (vm, entry) in checkScripts.sorted(by: { $0.key < $1.key }) {
            if jobs.job(id)?.cancelRequested == true { return finish(id) }
            jobs.setCurrent(id, vm)
            var runError: String? = failed.contains(vm) ? "not built" : isStill(vm) ? nil : Self.replaced
            var output = ""
            if runError == nil {
                let result = await model.runGuestScript(vm, script: entry.script, timeout: .seconds(60), keepBytes: 8192)
                output = result.output
                runError = result.error
            }
            for check in TopologyVerification.results(checks: entry.checks, output: output, runError: runError) {
                jobs.record(id, JobTargetResult(target: "\(check.check.vm) \(check.check.id)",
                                                outcome: check.verified ? "done" : "unverified", message: check.reason))
            }
        }
        // Only a topology with a router has a way out to check.
        if plan.networks.contains(where: { $0.network.routerAddress != nil }), !checkScripts.values.contains(where: { $0.checks.contains { $0.id == "outside" } }) {
            jobs.record(id, JobTargetResult(target: "- outside", outcome: "unverified",
                                            message: plan.verifyOutside == nil ? "no verifyOutside given" : "no VM is wired to the network with the router to check from"))
        }
        // The short answer counts rows; say which are the traffic checks, so the client
        // needn't ask for the details or check again itself.
        let checks = jobs.job(id)?.results.filter { $0.target.contains(" ") && !$0.target.contains(" l2:") } ?? []
        let verified = checks.filter { $0.outcome == "done" }.count
        let attached = plan.networks.filter { $0.action == .existing }.count
        jobs.setNote(id, "built \(plan.networks.count + plan.wireless.count - attached) network(s)" + (attached > 0 ? " and attached to \(attached) existing" : "")
            + ", \(plan.vms.count) VM(s); traffic checks verified \(verified) of \(checks.count)"
            + (plan.verifyOutside.map { " (outside: \($0))" } ?? "")
            + (plan.networks.contains { $0.network.mode == .guestOnlyL2 }
               ? "; guestOnlyL2 NICs checked by a frame on the switch only (their addresses are set in the guests)"
                 + (silent.isEmpty ? "" : ", \(silent.count) silent") : ""))
        finish(id)
    }

    @concurrent private nonisolated static func waiting(_ members: [TopologyPlan.PlannedVM], for accessPoints: Set<String>, on network: UUID, among vms: [LimaInstance]) async -> [String: String] {
        guard let definition = try? WirelessNetwork.load(network), let now = try? WirelessControl.send(.init(), to: network, timeout: 3),
              let board = try? WirelessBoard(definition, Radios(of: network, among: vms), now: now) else {
            return Dictionary(uniqueKeysWithValues: members.map { ($0.name, "no answer from the network's helper") })
        }
        return DeclaredWiFi.waiting(members, for: accessPoints, on: board)
    }

    private func finish(_ id: String) {
        state.jobs.setCurrent(id, nil)
        state.jobs.finish(id)
    }

    private static let cancelled = "not begun: the job was cancelled"
    private static let replaced = "it isn't the VM this build made (deleted and made again?); left alone"
    private static func reach(_ vm: TopologyPlan.PlannedVM) -> AgentState.Reach {
        .init(usernet: vm.keepsUsernet, networks: vm.nics.map(\.network))
    }

    /// Whether the VM reaches only what its declaration says: Lima's `_config` can add to it, and so can the person.
    /// `booted`: its boot with NIC 0 is over.
    private func isAsDeclared(_ inst: LimaInstance, _ vm: TopologyPlan.PlannedVM, booted: Bool = false) -> Bool {
        var made = Self.reach(vm)
        if !booted { made.usernet = vm.startsWithUsernet }
        return AgentReach.gains(of: inst, made: made, networks: model.virtualNetworks, ownsWireless: state.ownsWireless).isEmpty
    }

    /// Starts `vm`; a bootstrap VM boots once with NIC 0, then loses it (docs/14 §2). Decided
    /// from the VM's config, not from whether it runs: a build interrupted after the first boot
    /// leaves it running with NIC 0, and only removing NIC 0 finishes it.
    private func start(_ vm: TopologyPlan.PlannedVM, id: UUID?) async -> String? {
        guard let client = model.client else { return "not found" }
        // Settings may have changed since it was made: other VMs were made in between.
        guard let inst = await model.refreshAndReadList()?.first(where: { $0.name == vm.name }) else { return "not found, or Lima's list can't be read; not started" }
        guard let id, model.holds(vm.name, id), let made = state.ownedVMs[id] else { return Self.replaced }
        guard isAsDeclared(inst, vm, booted: made.bootstrapped == true) else { return "it shares Mac folders, has a NIC that wasn't declared, or its config can't be read; not started" }
        let isolate = vm.bootstrapUsernet && inst.usesUsernet
        model.agentBuildBoots.insert(id)
        defer { model.agentBuildBoots.remove(id) }
        // NIC 0 already off: an earlier build removed it, even if it ended before recording that.
        if vm.bootstrapUsernet && !inst.usesUsernet { state.markBootstrapped(id) }
        if !inst.isRunning, let error = await model.perform(.start, on: vm.name, client.start(vm.name)) { return startFailure("start", vm.name, error) }
        guard isolate else { return nil }
        guard model.holds(vm.name, id) else { return Self.replaced }
        if let error = await model.perform(.stop, on: vm.name, client.stop(vm.name)) { return "stop after the first boot: \(error)" }
        guard model.holds(vm.name, id) else { return Self.replaced }
        if let error = await model.perform(.edit, on: vm.name, client.edit(vm.name, set: [".vmOpts.hanalima.usernet = false"])) {
            return "remove NIC 0: \(error)"
        }
        // An override.yaml can keep it.
        guard let isolated = await model.refreshAndReadList()?.first(where: { $0.name == vm.name }), !isolated.usesUsernet else {
            return "NIC 0 is still attached after removing it (Lima's _config/override.yaml?); not started again"
        }
        guard model.holds(vm.name, id) else { return Self.replaced }
        guard isAsDeclared(isolated, vm, booted: true) else { return "it got a share or a NIC that wasn't declared during the first boot; not started again" }
        state.markBootstrapped(id)
        if let error = await model.perform(.start, on: vm.name, client.start(vm.name)) { return startFailure("start without NIC 0", vm.name, error) }
        return nil
    }

    private func startFailure(_ what: String, _ name: String, _ error: String) -> String {
        "\(what): " + [model.bootNoteForAgent(name), error].compactMap { $0 }.joined(separator: "; error: ")
    }

    /// Ready, NIC 0 as planned, and each NIC with a planned address holds a DHCP lease for it
    /// (others: any lease). NICs on guestOnlyL2 networks, where nothing is leased, are checked
    /// afterwards for all VMs at once.
    private func verify(_ vm: TopologyPlan.PlannedVM, in plan: TopologyPlan) async -> String? {
        guard model.isReady(vm.name), let inst = model.instance(named: vm.name) else { return "not ready" }
        let wantsUsernet = vm.keepsUsernet
        if inst.usesUsernet != wantsUsernet { return wantsUsernet ? "NIC 0 is missing" : "NIC 0 is still attached" }
        var missing: [TopologyPlan.PlannedNIC] = []
        for _ in 0..<30 {
            await model.refreshNetworkStates()
            missing = vm.nics.filter { nic in
                // A network whose mode changed since the plan fails, rather than pass by the other check.
                guard let net = model.virtualNetworks.first(where: { $0.name == nic.network }),
                      (net.mode == .guestOnlyL2) == plan.isL2(nic.network) else { return true }
                if TopologyPlan.isUplink(nic.network, of: vm) { return net.mode != .guestOnly }
                if plan.isL2(nic.network) { return false }
                let address = model.address(of: inst, on: net)
                return nic.ip.map { address != $0 } ?? (address == nil)
            }
            if missing.isEmpty { return nil }
            try? await Task.sleep(for: .seconds(1))
        }
        return "no DHCP lease seen, or the network changed since the plan, on: " + missing.map(\.network).joined(separator: ", ")
    }

    /// The MACs that connected ports of an L2 network's switch have heard, in a fresh sample of
    /// its helper (a Linux guest sends on a link that comes up, IPv6 neighbor discovery at least).
    /// Nothing less counts: the config only says what was asked for, and another VM's port says
    /// nothing about this NIC.
    @concurrent private nonisolated static func heardMACs(on network: String) async -> Set<String> {
        guard case .sample(let o) = NetworkObservation.Reading.load(network: network), !o.isStale(at: .now) else { return [] }
        return Set(o.ports.filter(\.connected).flatMap(\.macs).compactMap(DHCPReservation.normalizedMAC))
    }

    // MARK: - delete

    func delete(_ arguments: MCPKit.JSONValue) throws -> String {
        guard let object = arguments.objectValue else { throw Failure.invalid("arguments must be an object") }
        if let unknown = object.keys.first(where: { !["key", "vms", "networks", "wireless"].contains($0) }) { throw Failure.invalid("unknown argument: \(unknown)") }
        guard let key = object["key"]?.stringValue, !key.isEmpty else { throw Failure.invalid("key is required") }
        if let job = try existing(key: key, tool: "delete", input: arguments) { return JobStore.text(job, detail: false) }
        func names(_ field: String) throws -> [String] {
            guard let raw = object[field] else { return [] }
            guard let list = raw.arrayValue?.compactMap(\.stringValue), list.count == raw.arrayValue?.count else {
                throw Failure.invalid("\(field) must be an array of strings")
            }
            guard Set(list).count == list.count else { throw Failure.invalid("\(field) names one twice") }
            return list
        }
        let vms = try names("vms"), networks = try names("networks")
        let air = try names("wireless").map { name in
            do { return try WirelessInspection.find(name, among: WirelessNetwork.all().networks) } catch { throw Failure.invalid(DeviceJobs.wirelessMessage(error)) }
        }
        guard Set(air.map(\.id)).count == air.count else { throw Failure.invalid("wireless names one twice") }
        guard !vms.isEmpty || !networks.isEmpty || !air.isEmpty else { throw Failure.invalid("give vms, networks and/or wireless") }
        var vmIDs: [String: UUID] = [:]
        for name in vms {
            guard let id = model.metadata[name]?.id, state.ownsVM(id) else { throw Failure.invalid("\(name) was not made through MCP; delete it in the app") }
            if model.instance(named: name)?.protected == true { throw Failure.invalid("\(name) is protected from deletion; the person can turn that off in the app") }
            vmIDs[name] = id
        }
        if let error = state.saveError { throw Failure.invalid("HanaLima can't save its MCP state (\(error)); nothing was started") }
        for name in networks where !state.ownsNetwork(name) {
            throw Failure.invalid("\(name) was not made through MCP; delete it in the app")
        }
        for network in air where !state.ownsWireless(network.id) {
            throw Failure.invalid("\(network.name) was not made through MCP; delete it in the app")
        }
        let summary = "delete " + (vms + networks + air.map(\.name)).joined(separator: " ")
        let (job, _) = try state.jobs.submit(key: key, tool: "delete", input: arguments, summary: summary, needsApproval: true)
        enqueue(ApprovalRequest(jobID: job.id, kind: .delete(vms: vms, vmIDs: vmIDs, networks: Dictionary(uniqueKeysWithValues: networks.map { ($0, state.networkJob($0) ?? "") }), wireless: air)))
        return JobStore.text(job, detail: false)
    }

    /// Queues `request` for the sheet; a debug build run with HANALIMA_MCP_AUTO_APPROVE=1 (the
    /// MCP E2E test) allows it at once instead.
    private func enqueue(_ request: ApprovalRequest) {
        awaitingApproval.append(request)
        #if DEBUG
        if ProcessInfo.processInfo.environment["HANALIMA_MCP_AUTO_APPROVE"] == "1" { approve(request) }
        #endif
    }

    func approve(_ request: ApprovalRequest) {
        awaitingApproval.removeAll { $0.jobID == request.jobID }
        guard (try? state.jobs.approve(request.jobID)) != nil else { return }
        switch request.kind {
        case .delete(let vms, let vmIDs, let networks, let wireless):
            Task { await runDelete(jobID: request.jobID, vms: vms, vmIDs: vmIDs, networks: networks, wireless: wireless) }
        case .build(let spec, let plan):
            // The Mac may have changed while the person decided.
            let now = TopologyPlanner.plan(spec, facts: facts())
            guard now.isStill(plan) else {
                state.jobs.record(request.jobID, JobTargetResult(target: "plan", outcome: "failed", message: "PLAN_STALE: the Mac changed; plan again"))
                return finish(request.jobID)
            }
            // The plan the person saw: its reasons are the ones that are approved.
            Task { await run(spec, plan, jobID: request.jobID) }
        }
    }

    func deny(_ request: ApprovalRequest) {
        awaitingApproval.removeAll { $0.jobID == request.jobID }
        try? state.jobs.deny(request.jobID)
    }

    /// The person turned AI operations off: deny waiting deletes, stop builds after their step.
    func cancelAll() {
        for job in state.jobs.jobs where !job.state.isFinished && ["apply", "delete"].contains(job.tool) {
            _ = try? state.jobs.cancel(job.id)
        }
        awaitingApproval.removeAll()
    }

    private func pruneDeletes() {
        if awaitingApproval.contains(where: { state.jobs.job($0.jobID)?.state != .awaitingApproval }) {
            awaitingApproval.removeAll { state.jobs.job($0.jobID)?.state != .awaitingApproval }
        }
    }

    private func runDelete(jobID id: String, vms: [String], vmIDs: [String: UUID], networks: [String: String], wireless: [WirelessNetwork]) async {
        func stopped() -> Bool { state.jobs.job(id)?.cancelRequested == true }
        for name in vms {
            if stopped() { return finish(id) }
            state.jobs.setCurrent(id, name)
            let error: String?
            if let approved = vmIDs[name], model.metadata[name]?.id == approved, model.holds(name, approved), state.ownsVM(approved) {
                error = await model.deleteNow(name)
            } else {
                error = "not the VM that was approved (renamed or made again); left alone"
            }
            state.jobs.record(id, JobTargetResult(target: name, outcome: error == nil ? "done" : "failed", message: error))
        }
        // Groups a build made and this delete emptied go too.
        for group in model.groupLayout.groups.map(\.name) where state.ownsGroup(group) && (model.groupMembers(group) ?? []).isEmpty {
            model.ungroup(group)
            state.forgetGroup(group)
            state.jobs.record(id, JobTargetResult(target: "group \(group)", outcome: "done"))
        }
        for (name, approved) in networks.sorted(by: { $0.key < $1.key }) {
            if stopped() { return finish(id) }
            state.jobs.setCurrent(id, name)
            let error = await model.deleteVirtualNetworkNow(name) { [model, state] in
                if stopped() { return Self.cancelled }
                // Deleting it took it off the ledger; one made since, by the user or a build, is another.
                guard state.networkJob(name) == approved else { return "not the network that was approved (deleted or made again); left alone" }
                let users = model.virtualNetworks.first { $0.name == name }.map(model.instances(using:)) ?? []
                return users.isEmpty ? nil : "still used by \(users.map(\.name).joined(separator: ", "))"
            }
            state.jobs.record(id, JobTargetResult(target: name, outcome: error == nil ? "done" : "failed", message: error))
        }
        for network in wireless {
            if stopped() { return finish(id) }
            state.jobs.setCurrent(id, network.name)
            var error: String?
            do {
                guard let tool = AppModel.wirelessTool, let client = model.client else { throw Failure.invalid("this build has no helper for Wi-Fi networks") }
                try await Task.detached { try await tool.delete(network.id) { try await client.list() } }.value
                state.forgetWireless(network.id)
            } catch let failure { error = DeviceJobs.wirelessMessage(failure) }
            state.jobs.record(id, JobTargetResult(target: network.name, outcome: error == nil ? "done" : "failed", message: error))
        }
        if !wireless.isEmpty { await model.refreshWirelessNetworks() }
        finish(id)
    }
}
