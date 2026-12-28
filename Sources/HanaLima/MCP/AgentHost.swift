import Darwin
import Foundation
import MCPKit

/// The app's end of HanaLima's MCP server (docs/14 §3): `hanalima-mcp` (started by the MCP
/// client) answers `initialize` and `tools/list` itself and brings each tool call here, one per
/// connection on `~/.hanalima/agent.sock`. Listening is off unless the user turns on the setting.
@MainActor
@Observable
final class AgentHost {
    enum State: Equatable {
        case off
        case listening
        /// Another HanaLima (e.g. a development build) holds the socket.
        case otherInstance
        case failed(String)
    }

    private(set) var state: State = .off
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var server: UnixSocketServer?
    @ObservationIgnored private var lock: ListenerLock?
    @ObservationIgnored private let paths = MCPPaths.current()
    /// Jobs and the ledger of what MCP made, kept across launches.
    @ObservationIgnored let agentState: AgentState
    /// The `vm` and `job` tools' jobs and the approvals they wait for.
    let vmJobs: VMJobs
    /// `plan`, `apply` and `delete`.
    let buildJobs: BuildJobs
    let deviceJobs: DeviceJobs

    /// The app's host, for the app delegate's quit check (it has no model of its own).
    @ObservationIgnored static weak var current: AgentHost?

    /// MCP jobs that quitting would interrupt (docs/14 §7.1).
    var unfinishedJobs: [Job] { agentState.jobs.jobs.filter { $0.state == .running } }

    init(model: AppModel) {
        self.model = model
        let paths = MCPPaths.current()
        try? paths.ensureHome()
        agentState = AgentState(url: paths.home.appendingPathComponent("agent-state.json"))
        vmJobs = VMJobs(model: model, state: agentState)
        buildJobs = BuildJobs(model: model, state: agentState)
        deviceJobs = DeviceJobs(model: model, state: agentState)
        Self.current = self
    }

    /// At launch: points `mcp.json` at this app's helper and starts listening if the setting is on.
    func launch() {
        // Screenshot runs (DebugSnapshot) leave the user's mcp.json alone.
        // Except one with its own MCP home, to write an approval sheet to PNG.
        let environment = ProcessInfo.processInfo.environment
        guard environment["HANALIMA_SNAPSHOT"] == nil || environment["HANALIMA_MCP_HOME"] != nil else { return }
        writeConfigFile()
        update()
    }

    /// Follows the setting.
    func update() {
        if AppSettings.acceptsAIOperations { start() } else { stop() }
    }

    private func start() {
        guard server == nil else { return }
        do {
            try paths.ensureHome()
            guard let lock = ListenerLock.acquire(at: paths.lock) else {
                state = .otherInstance
                return
            }
            // A request belongs to the listening that took it: once AI operations are turned off it
            // does nothing, also when they are on again.
            let session = deviceJobs.generation
            let server = UnixSocketServer(path: paths.socket.path, maxConnections: VMJobs.maxWaits * 2) { [weak self] line, peer in
                await self?.handle(line, peer: peer, session: session) ?? Self.encode(AgentResponse(text: "HanaLima is shutting down.", isError: true))
            }
            try server.start()
            self.lock = lock
            self.server = server
            state = .listening
            // A launch by hanalima-mcp may open no window, and the window is what starts the
            // model; the tools need the VM list.
            if let model { Task { await model.bootstrap() } }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func stop() {
        vmJobs.cancelAll()
        buildJobs.cancelAll()
        deviceJobs.cancelAll()
        server?.stop()
        server = nil
        lock?.release()
        lock = nil
        state = .off
    }

    /// Writes `~/.hanalima/mcp.json` for the MCP client, when this app carries the helper.
    private func writeConfigFile() {
        let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/hanalima-mcp")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { return }
        do {
            try paths.ensureHome()
            _ = try MCPConfigFile.update(at: paths.config, helper: helper)
        } catch {
            NSLog("HanaLima: could not write %@: %@", paths.config.path, "\(error)")
        }
    }

    // MARK: - Calls

    private func handle(_ line: Data, peer: PeerInfo, session: Int) async -> Data {
        let start = Date()
        let response: AgentResponse
        if let request = try? JSONDecoder().decode(AgentRequest.self, from: line) {
            response = await call(request, session: session)
            ToolCallLog.append(ToolCallRecord(
                date: start, tool: request.tool,
                argumentBytes: request.arguments.jsonString().utf8.count,
                resultBytes: response.text.utf8.count,
                durationMs: Date().timeIntervalSince(start) * 1000,
                isError: response.isError, peerPID: peer.pid,
                peerExecutable: peer.pid.flatMap(Self.executablePath(of:))), to: paths.callLog)
        } else {
            response = AgentResponse(text: "Malformed request.", isError: true)
        }
        return Self.encode(response)
    }

    private func call(_ request: AgentRequest, session: Int) async -> AgentResponse {
        let turnedOff = AgentResponse(text: "AI operations were turned off in HanaLima.", isError: true)
        guard session == deviceJobs.generation else { return turnedOff }
        guard let model else { return AgentResponse(text: "HanaLima is shutting down.", isError: true) }
        guard ToolCatalog.tool(named: request.tool) != nil else {
            return AgentResponse(text: "Unknown tool: \(request.tool)", isError: true)
        }
        // A fresh launch loads the VMs, networks and templates a moment later.
        guard await model.waitUntilBootstrapped(timeout: .seconds(20)) else {
            switch model.availability {
            case .missing: return AgentResponse(text: "Lima (limactl) is not installed on this Mac.", isError: true)
            case .failed(let message): return AgentResponse(text: "HanaLima can't run limactl: \(message)", isError: true)
            default: return AgentResponse(text: "HanaLima is still loading; try again in a few seconds.", isError: true)
            }
        }
        // Whether these need approval depends on the VMs' settings, which a terminal may have changed.
        if [ToolCatalog.vm.name, ToolCatalog.exec.name, ToolCatalog.fault.name].contains(request.tool),
           await model.refreshAndReadList() == nil,
           // A key already used files nothing new: it gets its job, or the conflict.
           !agentState.jobs.jobs.contains(where: { $0.key == request.arguments["key"]?.stringValue }) {
            return AgentResponse(text: "can't read the VMs from Lima now; nothing was done, try again", isError: true)
        }
        guard session == deviceJobs.generation else { return turnedOff }
        do {
            let text: String
            switch request.tool {
            case ToolCatalog.inspect.name:
                var tool = InspectTool(model: model)
                let asked = try InspectTool.Arguments(request.arguments)
                if asked.topics.contains("usb") { tool.usb = await model.usbInspection() }
                if asked.topics.contains("faults") { tool.faults = await model.faultInspections(asked.ids, comparing: try asked.records) }
                if asked.topics.contains("wireless") { tool.wireless = try await model.wirelessInspection(asked) }
                text = try tool.run(request.arguments)
            case ToolCatalog.vm.name: text = try await vmJobs.call("vm", request.arguments)
            case ToolCatalog.job.name: text = try await vmJobs.job(request.arguments)
            case ToolCatalog.exec.name: text = try await vmJobs.call("exec", request.arguments)
            case ToolCatalog.capture.name: text = try await deviceJobs.capture(request.arguments, asked: session)
            case ToolCatalog.usb.name: text = try await deviceJobs.usb(request.arguments, asked: session)
            case ToolCatalog.fault.name: text = try await deviceJobs.fault(request.arguments, asked: session)
            case ToolCatalog.wireless.name: text = try await deviceJobs.wireless(request.arguments, asked: session)
            case ToolCatalog.plan.name: text = try buildJobs.plan(request.arguments)
            case ToolCatalog.apply.name: text = try buildJobs.apply(request.arguments)
            case ToolCatalog.delete.name: text = try buildJobs.delete(request.arguments)
            default: return AgentResponse(text: "Not available in this version: \(request.tool)", isError: true)
            }
            return AgentResponse(text: text, isError: false)
        } catch InspectTool.Failure.invalid(let message) {
            return AgentResponse(text: message, isError: true)
        } catch VMJobs.Failure.invalid(let message) {
            return AgentResponse(text: message, isError: true)
        } catch BuildJobs.Failure.invalid(let message) {
            return AgentResponse(text: message, isError: true)
        } catch DeviceJobs.Failure.invalid(let message) {
            return AgentResponse(text: message, isError: true)
        } catch {
            return AgentResponse(text: "\(error)", isError: true)
        }
    }

    nonisolated private static func encode(_ response: AgentResponse) -> Data {
        (try? JSONEncoder().encode(response)) ?? Data(#"{"text":"encoding failed","isError":true}"#.utf8)
    }

    /// The peer's executable, for the call log (who is driving HanaLima).
    nonisolated private static func executablePath(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
}
