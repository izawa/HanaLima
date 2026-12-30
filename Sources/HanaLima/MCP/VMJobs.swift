import AgentKit
import Foundation
import LimaKit
import MCPKit
import NetworkKit

/// The `vm` and `job` tools (docs/14 §4, §7): operations on existing VMs, run as jobs that a
/// person approves in the app first (every VM is the user's until MCP can create its own).
///
/// Start, stop and hibernate reuse the group operations' planner and runner (`GroupPlan`,
/// `GroupRunner`, the model's `recheck`/`performStep`), so the checks and the confirmations
/// (deleted-network NICs, the socket_vmnet mix) are the same as in the app. The other actions
/// run through the same runner with steps that need no confirmation.
@MainActor
@Observable
final class VMJobs {
    enum Action: String, CaseIterable {
        case start, stop, restart, pause, resume, hibernate
        case snapshotCreate = "snapshot_create", snapshotRestore = "snapshot_restore"
        /// The end of one VM's logs from its last start (BootLogs): why it failed or isn't ready.
        case bootLogs = "boot_logs"
        /// One stopped VM copied as `newName` (the app's copy): stopped, in the source's group.
        case copy
        /// The network map's reachability checks (docs/16 §5) in each target, results kept as the
        /// screen's are (inspect checks reads them).
        case check
        /// One guest file copied into a Mac folder the person picks in the app, every time. The
        /// path on the Mac isn't returned.
        case fetchFile = "fetch_file"
        /// How much slower than the Mac's a stopped VM's clock runs from its next start on (docs/36).
        case setClock = "set_clock"
        /// The `exec` tool (not a `vm` action): a script in each target.
        case exec

        /// The group operation with the same checks, if there is one.
        var groupAction: GroupAction? {
            switch self {
            case .start: .start
            case .stop: .stop
            case .hibernate: .hibernate
            default: nil
            }
        }
    }

    /// A submitted job's plan: what the approval sheet shows and the runner follows.
    /// set_clock: what to change; the rest stays.
    struct ClockChange: Equatable {
        var divisor: Int?
        /// .some(nil): back to the Mac's date.
        var start: Date??

        func applied(to clock: GuestClock.Setting) -> GuestClock.Setting {
            GuestClock.Setting(divisor: divisor ?? clock.divisor, start: start ?? clock.start)
        }
        var text: String {
            [divisor.map { "clock divisor \($0)" }, start.map { $0 == nil ? "the Mac's date" : "from \(GuestClock.text($0))" }]
                .compactMap(\.self).joined(separator: ", ")
        }
    }

    struct Plan {
        var jobID: String
        let action: Action
        let summary: String
        let steps: [GroupPlan.Step]
        let skipped: [GroupPlan.Skip]
        let tag: String?
        /// snapshot_restore: the snapshot each VM was planned to go back to, by id (one made
        /// again under the same name while waiting for approval is not the one approved).
        var snapshotIDs: [String: UUID] = [:]
        /// exec: what to run and its limits.
        var exec: ExecRequest?
        /// copy: the new VM's name.
        var newName: String?
        /// check: an IPv4 address outside to ping too, if given.
        var outside: String?
        /// fetch_file: the guest file.
        var fetchPath: String?
        var clock: ClockChange?
        /// check: the guests' addresses read just before the probes.
        var observed: [String: [String: [String]]] = [:]
        /// VMs MCP made that reach more now than it gave them, which is why this asks.
        var gains: [String: [AgentReach.Gain]] = [:]
        /// The VMs that were MCP's then: nobody was asked about them as the person's.
        var made: Set<UUID> = []
    }

    struct ExecRequest {
        let script: String
        let timeout: Duration
        /// Output kept per target, in bytes (the response's budget split among the targets).
        let keepBytes: Int
    }

    /// check: probes reached and run, by "job/VM", from `perform` until its row is recorded.
    @ObservationIgnored private var checkCounts: [String: (Int, Int, Bool)] = [:]

    /// The output of exec jobs, by job and target: in memory only, never in the state file or
    /// the call log (it may hold secrets).
    @ObservationIgnored private var outputs: [String: [String: String]] = [:]

    enum Failure: Error { case invalid(String) }

    let store: JobStore
    @ObservationIgnored private let state: AgentState
    /// Plans of the jobs waiting for approval, oldest first; the sheet shows the first.
    private(set) var awaitingApproval: [Plan] = []
    /// The copy of an allowed fetch_file, shown in the approval sheet's place until closed.
    var fetchRun: ScriptRun?
    /// Waits hold a socket connection each; past this many, a wait answers at once so that
    /// get and cancel always find a free connection (AgentHost.maxConnections).
    static let maxWaits = 8
    @ObservationIgnored private var activeWaits = 0
    @ObservationIgnored private unowned let model: AppModel

    init(model: AppModel, state: AgentState) {
        self.model = model
        self.state = state
        store = state.jobs
        // An approval that expired or was cancelled by the client leaves the sheet.
        state.observe { [weak self] in self?.pruneApprovals() }
    }

    // MARK: - Tools

    /// `vm` and `exec` as the client calls them: file the job, then, with `wait` (seconds), wait
    /// for it to finish so a short operation needs no `job` call (docs/14 §5.3). A job waiting
    /// for the person's approval answers at once: the client should tell them.
    func call(_ tool: String, _ arguments: MCPKit.JSONValue) async throws -> String {
        var rest = arguments
        var seconds = 0
        if case .object(var o) = arguments, let raw = o.removeValue(forKey: "wait") {
            guard let n = raw.intValue, (0...120).contains(n) else { throw Failure.invalid("wait must be an integer in 0...120") }
            seconds = n
            rest = .object(o)
        }
        var job = tool == "exec" ? try submitExec(rest) : try submit(rest)
        // A wait holds a socket connection, like `job` wait: past the cap, answer at once.
        if seconds > 0, job.state == .running, activeWaits < Self.maxWaits {
            activeWaits += 1
            defer { activeWaits -= 1 }
            let deadline = ContinuousClock.now + .seconds(seconds)
            while job.state == .running, ContinuousClock.now < deadline,
                  let next = await store.wait(job.id, after: job.seq, timeout: deadline - ContinuousClock.now) {
                job = next
            }
        }
        let text = JobStore.text(job, detail: job.results.count <= 3)
        let hasOutput = job.tool == "exec" || job.summary.hasPrefix(Action.bootLogs.rawValue + " ")
        return hasOutput && job.state.isFinished ? text + "\n" + outputText(job.id) : text
    }

    /// The kept output of an exec job, VM by VM.
    private func outputText(_ id: String) -> String {
        if let kept = outputs[id], !kept.isEmpty { return GuestOutput.text(kept.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }) }
        guard let job = store.job(id), job.state.isFinished else { return "--- no output yet: the job is still running" }
        // Reading logs again is harmless; running a script again may not be.
        return job.summary.hasPrefix(Action.bootLogs.rawValue + " ")
            ? "--- the excerpt isn't kept (HanaLima restarted): ask again with a new key"
            : "--- no output kept (not an exec job, or HanaLima restarted)"
    }

    /// `vm`: validates, plans, and files a job waiting for approval.
    func submit(_ arguments: MCPKit.JSONValue) throws -> Job {
        store.expireStale()
        guard let object = arguments.objectValue else { throw Failure.invalid("arguments must be an object") }
        let known: Set = ["key", "targets", "group", "action", "tag", "newName", "outside", "path", "clockDivisor", "clockStart"]
        if let unknown = object.keys.first(where: { !known.contains($0) }) { throw Failure.invalid("unknown argument: \(unknown)") }
        guard let key = object["key"]?.stringValue, !key.isEmpty else { throw Failure.invalid("key is required (any string unique to this request)") }
        guard let raw = object["action"]?.stringValue, let action = Action(rawValue: raw) else {
            throw Failure.invalid("action must be one of \(Action.allCases.map(\.rawValue).joined(separator: ","))")
        }
        do {
            // A retry finds its job even if the VMs it named were renamed or deleted since.
            if let job = try store.existing(key: key, tool: "vm", input: arguments) { return job }
        } catch JobStoreError.keyConflict(let id) {
            throw Failure.invalid("key already used by job \(id) with different arguments")
        }
        let names = try targets(object, action: action)
        if action == .bootLogs, names.count != 1 { throw Failure.invalid("boot_logs takes one VM in targets") }
        let newName = object["newName"]?.stringValue
        if action == .copy {
            guard names.count == 1 else { throw Failure.invalid("copy takes one VM in targets") }
            guard let newName, TopologyPlanner.isValidVMName(newName) else {
                throw Failure.invalid("newName is required: lowercase letters, digits and single hyphens, starting with a letter")
            }
            if object["tag"] != nil { throw Failure.invalid("copy copies the VM as it is now; tag isn't supported") }
            if model.instance(named: newName) != nil || model.isBusy(newName) { throw Failure.invalid("a VM named \(newName) exists") }
            if let block = model.copyBlock(names[0]) { throw Failure.invalid("can't copy \(names[0]): \(block.reason)") }
        } else if object["newName"] != nil {
            throw Failure.invalid("newName is only for copy")
        }
        let outside = object["outside"]?.stringValue
        if action == .check {
            guard names.count <= 16 else { throw Failure.invalid("at most 16 targets") }
            if object["tag"] != nil { throw Failure.invalid("check takes no tag") }
            if let raw = object["outside"], raw.stringValue.flatMap(IPv4.init) == nil {
                throw Failure.invalid("outside must be an IPv4 address (the screen's check pings an address, not a name)")
            }
        } else if object["outside"] != nil {
            throw Failure.invalid("outside is only for check")
        }
        let path = object["path"]?.stringValue
        if action == .fetchFile {
            guard names.count == 1 else { throw Failure.invalid("fetch_file takes one VM in targets") }
            if object["tag"] != nil { throw Failure.invalid("fetch_file takes no tag") }
            guard let path, FileTransfer.isValidGuestPath(path), FileTransfer.guestName(path)?.isEmpty == false,
                  !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else {
                throw Failure.invalid("path is required: one guest file, starting with / or ~/, with a file name, no control characters")
            }
            if FileTransfer.hasPatternCharacters(path) { throw Failure.invalid("path can't hold *, ?, [ or a backslash (scp expands them in the guest)") }
            if !model.offersTransfer(names[0]) { throw Failure.invalid("files can't be fetched from a Windows guest") }
            // One file, one VM: nothing else to do instead, so a VM that can't serve it is refused now.
            if let inst = model.instance(named: names[0]) {
                if !inst.isRunning { throw Failure.invalid("can't fetch from \(names[0]): not running") }
                if model.isPaused(names[0]) { throw Failure.invalid("can't fetch from \(names[0]): paused") }
                if !model.isReady(names[0]) { throw Failure.invalid("can't fetch from \(names[0]): still booting") }
            }
        } else if object["path"] != nil {
            throw Failure.invalid("path is only for fetch_file")
        }
        var clock: ClockChange?
        if action == .setClock {
            if object["tag"] != nil { throw Failure.invalid("set_clock takes no tag") }
            clock = try Self.clockChange(object)
        } else if object["clockDivisor"] != nil || object["clockStart"] != nil {
            throw Failure.invalid("clockDivisor and clockStart are only for set_clock")
        }
        let tag = object["tag"]?.stringValue
        if [.snapshotCreate, .snapshotRestore].contains(action), (tag ?? "").isEmpty {
            throw Failure.invalid("tag is required for \(action.rawValue)")
        }
        // Shown in the approval sheet: it must not look like something else there.
        if let tag, tag.count > 100 || !VisibleText.isPlainLine(tag) {
            throw Failure.invalid("tag must be one line of at most 100 characters, without control or invisible ones")
        }
        let summary = "\(action.rawValue) \(names.joined(separator: ", "))" + (tag.map { " (\($0))" } ?? "")
            + (newName.map { " → \($0)" } ?? "") + (outside.map { " (outside: \($0))" } ?? "") + (path.map { " \($0)" } ?? "")
            + (clock.map { " (\($0.text))" } ?? "")
        var plan = makePlan(action: action, names: names, tag: tag, clock: clock, summary: summary)
        plan.clock = clock
        plan.newName = newName
        plan.outside = outside.flatMap(IPv4.init)?.description
        plan.fetchPath = path
        return try file(plan, key: key, tool: "vm", input: arguments)
    }

    /// Files `draft` as a job: at once, after the person's approval, or (nothing to do) finished.
    private func file(_ draft: Plan, key: String, tool: String, input arguments: MCPKit.JSONValue) throws -> Job {
        // Nothing to do (all already running, say): no approval to ask for, just the reasons.
        // VMs MCP made need no approval either (docs/14 §6.1), except to roll a disk back or to
        // stop a disposable VM (its run's changes go; the person ticks that in the sheet).
        // A fetch always waits: the person picks the folder on the Mac every time.
        // Nothing left to run (all skipped) asks nothing: the job ends with the reasons at once.
        // One the person has since given a shared folder or another network asks as theirs do.
        var plan = draft
        plan.made = Set(draft.steps.map(\.id).filter(state.ownsVM))
        for step in draft.steps {
            guard let inst = model.instance(named: step.name), let gains = model.agentGains(of: inst, id: step.id) else { continue }
            if !gains.isEmpty { plan.gains[step.name] = gains }
        }
        let needsApproval = !draft.steps.isEmpty && (!plan.gains.isEmpty || draft.action == .snapshotRestore || draft.action == .fetchFile
            || draft.steps.contains { !state.ownsVM($0.id) || $0.confirmations[.discardDisposable] != nil })
        if let error = state.saveError { throw Failure.invalid("HanaLima can't save its MCP state (\(error)); nothing was started") }
        let (job, _) = try store.submit(key: key, tool: tool, input: arguments, summary: draft.summary, needsApproval: needsApproval)
        plan.jobID = job.id
        if plan.steps.isEmpty {
            recordSkips(plan)
            store.finish(job.id)
        } else if needsApproval {
            awaitingApproval.append(plan)
            #if DEBUG
            // The MCP E2E test: a debug build run with HANALIMA_MCP_AUTO_APPROVE=1 allows at once.
            let environment = ProcessInfo.processInfo.environment
            if environment["HANALIMA_MCP_AUTO_APPROVE"] == "1" {
                if plan.action != .fetchFile {
                    approve(plan, confirmations: [:])
                } else if let folder = environment["HANALIMA_MCP_FETCH_FOLDER"], let path = plan.fetchPath, let name = plan.steps.first?.name {
                    // No sheet: the folder the test gives, and of the sheet's checks only the one
                    // that keeps a copy from overwriting (the guest-side checks aren't run).
                    let transfer = TransferPlan(instance: name, direction: .fetch, hostURL: URL(filePath: folder),
                                                guestPath: path, name: FileTransfer.guestName(path) ?? "")
                    var isFolder: ObjCBool = false
                    if !FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder) || !isFolder.boolValue
                        || FileTransfer.hostItemExists(URL(filePath: transfer.destination)) {
                        refuseFetch(plan, "no such folder, or it already has a file of that name")
                    } else {
                        _ = startFetch(plan, transfer)
                    }
                }
            }
            #endif
        } else {
            Task { await run(plan, confirmations: [:]) }
        }
        return store.job(job.id) ?? job
    }

    /// `exec`: a script in each target, as a job (approval rules as `vm`).
    func submitExec(_ arguments: MCPKit.JSONValue) throws -> Job {
        store.expireStale()
        guard let object = arguments.objectValue else { throw Failure.invalid("arguments must be an object") }
        let known: Set = ["key", "targets", "script", "timeoutSeconds", "outputBytes"]
        if let unknown = object.keys.first(where: { !known.contains($0) }) { throw Failure.invalid("unknown argument: \(unknown)") }
        guard let key = object["key"]?.stringValue, !key.isEmpty else { throw Failure.invalid("key is required") }
        do {
            if let job = try store.existing(key: key, tool: "exec", input: arguments) { return job }
        } catch JobStoreError.keyConflict(let id) {
            throw Failure.invalid("key already used by job \(id) with different arguments")
        }
        guard let script = object["script"]?.stringValue, !script.isEmpty, script.utf8.count <= 64 * 1024, !script.contains("\0") else {
            throw Failure.invalid("script is required (UTF-8, up to 64 KiB)")
        }
        let timeout = try Self.integer(object["timeoutSeconds"], "timeoutSeconds", 1...600, default: 60)
        let budget = try Self.integer(object["outputBytes"], "outputBytes", 1...16384, default: 4096)
        let names = try targets(object, action: .exec)
        guard names.count <= 16 else { throw Failure.invalid("at most 16 targets") }
        let summary = "exec \(names.joined(separator: ", "))"
        var plan = makePlan(action: .exec, names: names, tag: nil, summary: summary)
        plan.exec = ExecRequest(script: script, timeout: .seconds(timeout), keepBytes: budget / max(names.count, 1))
        return try file(plan, key: key, tool: "exec", input: arguments)
    }

    private static func integer(_ value: MCPKit.JSONValue?, _ name: String, _ range: ClosedRange<Int>, default fallback: Int) throws -> Int {
        guard let value else { return fallback }
        guard let n = value.intValue, range.contains(n) else { throw Failure.invalid("\(name) must be an integer in \(range.lowerBound)...\(range.upperBound)") }
        return n
    }

    /// `job`: get, wait or cancel.
    func job(_ arguments: MCPKit.JSONValue) async throws -> String {
        store.expireStale()
        guard let object = arguments.objectValue else { throw Failure.invalid("arguments must be an object") }
        let known: Set = ["id", "action", "after", "waitSeconds", "detail", "output"]
        if let unknown = object.keys.first(where: { !known.contains($0) }) { throw Failure.invalid("unknown argument: \(unknown)") }
        guard let id = object["id"]?.stringValue, store.job(id) != nil else { throw Failure.invalid("unknown job id") }
        let detail = object["detail"]?.boolValue ?? false
        let withOutput = object["output"]?.boolValue ?? false
        switch object["action"]?.stringValue ?? "get" {
        case "get":
            let text = JobStore.text(store.job(id)!, detail: detail)
            guard withOutput else { return text }
            return text + "\n" + outputText(id)
        case "wait":
            let after = object["after"]?.intValue ?? store.job(id)!.seq
            let seconds = activeWaits < Self.maxWaits ? min(max(object["waitSeconds"]?.intValue ?? 120, 1), 120) : 0
            activeWaits += 1
            defer { activeWaits -= 1 }
            let job = await store.wait(id, after: after, timeout: .seconds(seconds))
            return job.map { JobStore.text($0, detail: detail) } ?? "unknown job id"
        case "cancel":
            let job = try store.cancel(id)
            dropApproval(id)
            return JobStore.text(job, detail: detail)
        default:
            throw Failure.invalid("action must be get, wait or cancel")
        }
    }

    // MARK: - Approval (the sheet)

    func approve(_ plan: Plan, confirmations: [String: Set<GroupConfirmation>]) {
        guard (try? store.approve(plan.jobID)) != nil else { dropApproval(plan.jobID); return }
        dropApproval(plan.jobID)
        Task { await run(plan, confirmations: confirmations) }
    }

    /// fetch_file: the person chose the folder in the sheet and pressed fetch, which allows the
    /// job. Starts the copy of one file (no -r: scp refuses a folder) and finishes the job when
    /// limactl exits. Returns the run for the sheet, or why it can't start.
    func startFetch(_ plan: Plan, _ transfer: TransferPlan) -> Result<ScriptRun, Failure> {
        let id = plan.jobID
        guard store.job(id)?.state == .awaitingApproval else { dropApproval(id); return .failure(.invalid(String(localized: "この依頼はもう終わっています。"))) }
        // One copy at a time: its output stays reachable until the person closes it.
        if fetchRun?.isRunning == true { return .failure(.invalid(String(localized: "前の取り出しが終わるまで待ってください。"))) }
        guard isFetchTargetCurrent(plan), recheck(plan.steps[0], action: .fetchFile, tag: nil) == nil else {
            return .failure(.invalid(String(localized: "仮想マシンが依頼のときと変わりました。")))
        }
        guard (try? store.approve(id)) != nil else { dropApproval(id); return .failure(.invalid(String(localized: "この依頼はもう終わっています。"))) }
        let step = plan.steps[0]
        store.setCurrent(id, step.name)
        let run = model.startTransfer(transfer, recursive: false) { [weak self] state in
            guard let self else { return }
            let outcome: JobTargetResult = switch state {
            case .finished(let exit) where exit == 0: JobTargetResult(target: step.name, outcome: "done", message: "saved one file in the folder the person chose")
            case .finished(let exit): JobTargetResult(target: step.name, outcome: "failed", message: "copy failed (exit \(exit)), nothing was saved; a folder or a missing file is refused")
            case .cancelled: JobTargetResult(target: step.name, outcome: "failed", message: "cancelled; nothing was saved")
            case .failed, .running: JobTargetResult(target: step.name, outcome: "failed", message: "copy failed")
            }
            self.store.record(id, outcome)
            // Stopped in the app, the job is cancelled as one stopped by the client is.
            if state == .cancelled { _ = try? self.store.cancel(id) }
            self.store.setCurrent(id, nil)
            self.store.finish(id)
        }
        defer { dropApproval(id) }
        guard let run else {
            store.record(id, JobTargetResult(target: step.name, outcome: "failed", message: "couldn't start (busy, or not ready)"))
            store.finish(id)
            return .failure(.invalid(model.transferBlocker(transfer.instance) ?? String(localized: "開始できませんでした。")))
        }
        fetchRun = run
        // A cancel from the client (or AI operations turned off) stops the copy.
        Task { [weak self, weak run] in
            while let run, run.isRunning {
                if self?.store.job(id)?.cancelRequested ?? true { run.cancel() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        return .success(run)
    }

    /// fetch_file: whether the VM asked about is still the one under its name (by its record),
    /// not one made again: nothing is read from or run in another VM.
    /// The request must still be waiting, too (an expired one reads nothing).
    func isFetchTargetCurrent(_ plan: Plan) -> Bool {
        store.expireStale()
        guard store.job(plan.jobID)?.state == .awaitingApproval, let step = plan.steps.first,
              model.currentName(of: step) == step.name else { return false }
        return true
    }

    /// fetch_file: the guest file can't be fetched as asked (missing, in a shared folder). The
    /// person can't change the path, so the job ends with why (no Mac path in it).
    func refuseFetch(_ plan: Plan, _ reason: String) {
        guard (try? store.approve(plan.jobID)) != nil else { dropApproval(plan.jobID); return }
        dropApproval(plan.jobID)
        store.record(plan.jobID, JobTargetResult(target: plan.steps.first?.name ?? "-", outcome: "failed", message: reason))
        store.finish(plan.jobID)
    }

    func deny(_ plan: Plan) {
        try? store.deny(plan.jobID)
        dropApproval(plan.jobID)
    }

    /// Drops plans whose jobs ended while waiting (expired, cancelled by the client).
    private func pruneApprovals() {
        // Output of jobs the store has let go of (keep limit) goes with them.
        if outputs.keys.contains(where: { store.job($0) == nil }) {
            outputs = outputs.filter { store.job($0.key) != nil }
        }
        if awaitingApproval.contains(where: { store.job($0.jobID)?.state != .awaitingApproval }) {
            awaitingApproval.removeAll { store.job($0.jobID)?.state != .awaitingApproval }
        }
    }

    /// The person turned AI operations off: deny what waits, stop running jobs after their
    /// current step.
    func cancelAll() {
        for job in store.jobs where !job.state.isFinished { _ = try? store.cancel(job.id) }
        awaitingApproval.removeAll()
    }

    private func dropApproval(_ id: String) {
        awaitingApproval.removeAll { $0.jobID == id }
    }

    // MARK: - Planning and running

    private func targets(_ object: [String: MCPKit.JSONValue], action: Action) throws -> [String] {
        if let group = object["group"] {
            guard object["targets"] == nil else { throw Failure.invalid("give targets or group, not both") }
            guard action.groupAction != nil else { throw Failure.invalid("group works only with start, stop and hibernate") }
            guard let name = group.stringValue, let members = model.groupMembers(name) else { throw Failure.invalid("unknown group") }
            guard !members.isEmpty else { throw Failure.invalid("the group has no VMs") }
            return members
        }
        guard let array = object["targets"]?.arrayValue, !array.isEmpty else { throw Failure.invalid("targets (VM names) or group is required") }
        let names = array.compactMap(\.stringValue)
        guard names.count == array.count else { throw Failure.invalid("targets must be an array of strings") }
        guard Set(names).count == names.count else { throw Failure.invalid("targets has duplicates") }
        if let missing = names.first(where: { model.instance(named: $0) == nil }) { throw Failure.invalid("unknown VM: \(missing)") }
        return names
    }

    private static func clockChange(_ object: [String: MCPKit.JSONValue]) throws -> ClockChange {
        var change = ClockChange()
        if let value = object["clockDivisor"] {
            guard let divisor = value.intValue, divisor == 1 || GuestClock.divisors.contains(divisor) else {
                throw Failure.invalid("clockDivisor must be 1 (the Mac's speed) or \(GuestClock.divisors.map(String.init).joined(separator: ", "))")
            }
            change.divisor = divisor
        }
        if let value = object["clockStart"] {
            guard let text = value.stringValue else { throw Failure.invalid("clockStart must be text") }
            do { change.start = .some(try GuestClock.start(.string(text))) }
            catch { throw Failure.invalid(error.localizedDescription) }
            if let start = change.start ?? nil, start <= .now { throw Failure.invalid("clockStart must be later than the Mac's date") }
        }
        guard change != ClockChange() else { throw Failure.invalid("set_clock needs clockDivisor, clockStart or both") }
        return change
    }

    /// The plan before it has a job (jobID is filled in once filed).
    private func makePlan(action: Action, names: [String], tag: String?, clock: ClockChange? = nil, summary: String) -> Plan {
        if let group = action.groupAction {
            let plan = GroupPlan.make(group, members: model.memberFacts(names, for: group))
            return Plan(jobID: "", action: action, summary: summary, steps: plan.steps, skipped: plan.skipped, tag: tag)
        }
        // The same checks as just before each step, so the sheet asks only about what can run.
        var steps: [GroupPlan.Step] = []
        var skipped: [GroupPlan.Skip] = []
        var snapshotIDs: [String: UUID] = [:]
        for name in names {
            guard let id = model.metadata[name]?.id else {
                skipped.append(GroupPlan.Skip(name: name, reason: .refused("no HanaLima record yet; open the app once")))
                continue
            }
            let step = GroupPlan.Step(name: name, id: id, memory: model.instance(named: name)?.memory ?? 0, confirmations: [:], resumes: false)
            if let reason = recheck(step, action: action, tag: tag, clock: clock) {
                skipped.append(GroupPlan.Skip(name: name, reason: .refused(reason)))
            } else {
                steps.append(step)
                if action == .snapshotRestore, let inst = model.instance(named: name) {
                    snapshotIDs[name] = DiskSnapshot.list(instanceDir: inst.instanceDir).first { $0.name == tag }?.id
                }
            }
        }
        return Plan(jobID: "", action: action, summary: summary, steps: steps, skipped: skipped, tag: tag, snapshotIDs: snapshotIDs)
    }

    private func recordSkips(_ plan: Plan) {
        for skip in plan.skipped {
            store.record(plan.jobID, JobTargetResult(target: skip.name, outcome: "skipped", message: GroupRunSheet.text(skip.reason)))
        }
    }

    private func run(_ submitted: Plan, confirmations: [String: Set<GroupConfirmation>]) async {
        let id = submitted.jobID
        recordSkips(submitted)
        var draft = submitted
        if draft.action == .check {
            // Every approved VM's own addresses first, as on the screen, so peers can be pinged.
            // Each VM is found by its record just before its read: one made again under the name isn't run in.
            let stop: @MainActor @Sendable () -> Bool = { [weak self] in self?.store.job(id)?.cancelRequested ?? true }
            for step in draft.steps where !stop() {
                guard await gainedSince(step, submitted) == nil,
                      let name = model.currentName(of: step), recheck(step, action: .check, tag: nil) == nil else { continue }
                store.setCurrent(id, name)
                draft.observed[name] = await model.mapCheckAddresses(of: name, stop: stop)
            }
        }
        let plan = draft
        _ = await GroupRunner.run(
            plan.steps, approved: confirmations,
            isCancelled: { await MainActor.run { self.store.job(id)?.cancelRequested ?? true } },
            recheck: { step in
                if let reason = await self.gainedSince(step, plan) { return reason }
                return await self.recheck(step, action: plan.action, tag: plan.tag, clock: plan.clock)
            },
            perform: { step, approvals in
                await MainActor.run { self.store.setCurrent(id, step.name) }
                return await self.perform(step, plan, approvals: approvals)
            },
            progress: { result in
                await MainActor.run {
                    var row = Self.targetResult(result)
                    if case .failed(let why) = result.outcome, plan.action == .start || plan.action == .restart,
                       let name = plan.steps.first(where: { $0.name == result.name }).flatMap(self.model.currentName(of:)),
                       let note = self.model.bootNoteForAgent(name) { row.message = "\(note); error: \(why)" }
                    // A check that ran: how many probes got replies; one without is unverified (docs/14 §2.3).
                    if case .done = result.outcome, let (reached, total, outside) = self.checkCounts.removeValue(forKey: "\(id)/\(result.name)") {
                        let skippedOutside = plan.outside != nil && !outside
                        row.message = total == 0 ? "nothing to ping (addresses read only)" : "\(reached) of \(total) reached"
                        if skippedOutside { row.message! += "; outside not pinged (the map pings it only over NIC 0, vzNAT or a guestOnly router)" }
                        if total == 0 || reached < total || skippedOutside { row.outcome = "unverified" }
                    }
                    self.store.record(id, row)
                }
            })
        store.setCurrent(id, nil)
        store.finish(id)
    }

    /// Why a VM MCP made can't be operated under what was asked: it reaches more than it did then
    /// (the steps before it can take minutes).
    private func gainedSince(_ step: GroupPlan.Step, _ plan: Plan) async -> String? {
        guard plan.made.contains(step.id) else { return nil }
        guard let vms = await model.refreshAndReadList() else { return "can't read its settings from Lima now" }
        guard state.ownsVM(step.id) else { return "STALE: it isn't MCP's any more (renamed outside HanaLima?); ask again for the user's approval" }
        guard let name = model.currentName(of: step), let inst = vms.first(where: { $0.name == name }) else { return "not found (deleted or made again)" }
        let gains = Set(model.agentGains(of: inst, id: step.id) ?? [])
        return gains.isSubset(of: plan.gains[step.name] ?? []) ? nil : "STALE: it reaches more now (a share or a network was added); ask again for the user's approval"
    }

    private func recheck(_ step: GroupPlan.Step, action: Action, tag: String?, clock: ClockChange? = nil) -> String? {
        if let group = action.groupAction { return model.recheck(step, action: group) }
        guard let name = model.currentName(of: step), let inst = model.instance(named: name) else {
            return "not found (deleted or made again)"
        }
        // Reading the logs works in any state, starting included: that is when they are wanted.
        if action == .bootLogs { return nil }
        if model.isBusy(name) { return "busy with another operation" }
        switch action {
        case .restart:
            if !inst.isRunning { return "not running" }
            if model.isDisposable(name) { return "disposable (a restart discards its changes); restart it in the app, or stop it" }
            return model.diskUnusableReason(name)?.title
        case .pause: return model.isPaused(name) ? "already paused" : model.pauseBlocker(name)
        case .resume: return model.isPaused(name) ? nil : "not paused"
        case .check: return model.mapCheckBlock(name)?.rawValue
        case .fetchFile:
            if !inst.isRunning { return "not running" }
            if model.isPaused(name) { return "paused" }
            return model.isReady(name) ? nil : "still booting"
        case .exec:
            if !inst.isRunning { return "not running" }
            if model.isPaused(name) { return "paused" }
            return model.isReady(name) ? nil : "still booting"
        case .snapshotCreate, .snapshotRestore:
            let policy: FaultDiskPolicy = action == .snapshotCreate ? .snapshotCreate : .snapshotApply
            if policy.refused(with: inst.faultDiskID) { return policy.reason }
            if inst.isRunning { return "stop the VM first" }
            if model.isHibernated(name) { return "hibernated; start or discard the saved state first" }
            if let owner = model.sharedDiskOwners[name] { return "shares its disk with \(owner); make it independent in the app first" }
            if action == .snapshotRestore, let tag {
                let matches = DiskSnapshot.list(instanceDir: inst.instanceDir).filter { $0.name == tag }
                if matches.count != 1 { return matches.isEmpty ? "no snapshot named \(tag)" : "\(matches.count) snapshots are named \(tag); restore one in the app" }
                if model.isDisposable(name) { return "disposable; turn disposable mode off in the app first" }
            }
            return inst.usesVirtualization ? nil : "only vz and hanalima VMs (QEMU snapshots are made in the app)"
        case .setClock:
            if !inst.usesHanaLimaDriver { return "only VMs on HanaLima's driver (vmType hanalima)" }
            if inst.status != .stopped { return "not stopped (its clock can be set only while it is)" }
            guard let clock else { return "nothing to change" }
            let changed = clock.applied(to: model.clock(name))
            if changed == AppModel.clockSetting(inst) { return "already set to \(clock.text)" }
            return changed.isTheMacs ? nil : model.guestClockBlocker(name)
        // Checked as the step runs, so a copy that can't be made fails rather than being skipped.
        case .start, .stop, .hibernate, .bootLogs, .copy: return nil
        }
    }

    private func perform(_ step: GroupPlan.Step, _ plan: Plan, approvals: Set<GroupConfirmation>) async -> GroupStepReport {
        if let group = plan.action.groupAction { return await model.performStep(step, action: group, approvals: approvals) }
        guard let name = model.currentName(of: step) else { return .failed("not found") }
        let error: String?
        switch plan.action {
        case .restart: error = await model.restartNow(name)
        case .pause: error = await model.sendPauseOp(.pause, kind: .pause, to: name)
        case .resume: error = await model.sendPauseOp(.resume, kind: .resume, to: name)
        case .snapshotCreate:
            let tag = plan.tag ?? ""
            error = await model.performDiskSnapshot(.snapshotCreate, name) { dir in _ = try DiskSnapshot.create(instanceDir: dir, name: tag) }
        case .snapshotRestore:
            guard let inst = model.instance(named: name), let id = plan.snapshotIDs[step.name],
                  let snapshot = DiskSnapshot.list(instanceDir: inst.instanceDir).first(where: { $0.id == id }) else {
                return .failed("the snapshot approved is gone")
            }
            error = await model.performDiskSnapshot(.snapshotApply, name) { dir in try DiskSnapshot.restore(snapshot, of: dir, into: dir) }
        case .exec:
            guard let exec = plan.exec else { return .failed("no script") }
            let id = plan.jobID
            let result = await model.runGuestScript(name, script: exec.script, timeout: exec.timeout, keepBytes: exec.keepBytes,
                                                    stop: { [weak self] in self?.store.job(id)?.cancelRequested ?? true })
            outputs[plan.jobID, default: [:]][step.name] = result.output
            if let failure = result.error { error = failure }
            else if let exit = result.exit, exit != 0 { error = "exit \(exit)" }
            else { error = nil }
        case .bootLogs:
            guard let inst = model.instance(named: name) else { return .failed("not found") }
            let (dir, vmType, id) = (inst.instanceDir, inst.vmType, step.id)
            // The folder must still hold the VM that was approved (one made again under the name is not).
            let text = await Task.detached { () -> String? in
                guard InstanceMetadata.load(instanceDir: dir)?.id == id else { return nil }
                return BootLogs.excerpt(instanceDir: dir, vmType: vmType)
            }.value
            guard let text else { return .failed("not the VM approved (deleted or made again)") }
            outputs[plan.jobID, default: [:]][step.name] = text
            error = nil
        case .copy:
            guard let newName = plan.newName else { return .failed("no new name") }
            if let block = model.copyBlock(name) { return .failed("can't copy: \(block.reason)") }
            if model.instance(named: newName) != nil || model.isBusy(newName) { return .failed("a VM named \(newName) exists") }
            do {
                let record = try await model.copyNow(name, as: newName, note: "")
                // A copy of a VM MCP made is MCP's too. One of the person's VMs stays theirs: its
                // disk is theirs, and MCP may not read it without asking (docs/14 §6.1).
                // Nor is it MCP's when another VM took the source's name before the copy.
                if let made = state.ownedVMs[step.id], model.holds(name, step.id) { state.recordVM(record.id, name: newName, job: plan.jobID, reach: made.reach) }
                error = nil
            } catch let failure {
                error = "copy: \(failure.localizedDescription) (\(newName) may remain; check it in the app)"
            }
        case .check:
            let id = plan.jobID
            switch await model.checkOneVM(name, bus: nil, outside: plan.outside, observed: plan.observed,
                                          stop: { [weak self] in self?.store.job(id)?.cancelRequested ?? true }) {
            case .checked(let reached, let total, let outside):
                checkCounts["\(id)/\(step.name)"] = (reached, total, outside)
                error = nil
            case .skipped(let why): return .failed("not checked: \(why)")
            case .failed(let why): error = why
            }
        case .setClock:
            guard let clock = plan.clock else { return .failed("nothing to change") }
            // What `_config` gives the VM is written along with the setting, so it must be today's.
            guard await model.refreshAndReadList() != nil else { return .failed("can't read its settings from Lima now") }
            guard model.currentName(of: step) == name else { return .failed("not found (deleted or made again)") }
            if let reason = await gainedSince(step, plan) { return .failed(reason) }
            if let reason = recheck(step, action: .setClock, tag: nil, clock: clock) { return .failed(reason) }
            error = await model.setClockNow(name, clock.applied(to: model.clock(name)))
        // Run by the transfer sheet (startFetch), never through the runner.
        case .start, .stop, .hibernate, .fetchFile: error = nil
        }
        return error.map(GroupStepReport.failed) ?? .done
    }

    private static func targetResult(_ result: GroupStepResult) -> JobTargetResult {
        switch result.outcome {
        case .done: JobTargetResult(target: result.name, outcome: "done", message: nil)
        case .skipped(let why): JobTargetResult(target: result.name, outcome: "skipped", message: why)
        case .notConfirmed: JobTargetResult(target: result.name, outcome: "notConfirmed", message: "the person didn't tick its confirmation")
        case .failed(let why): JobTargetResult(target: result.name, outcome: "failed", message: why)
        case .notRun: JobTargetResult(target: result.name, outcome: "notRun", message: "cancelled before it")
        }
    }
}
