import CryptoKit
import Foundation

/// Registers each virtual network as a per-user LaunchAgent. launchd owns the listening
/// socket and starts `hanalima-netd` on the first connection, so networks work whether or
/// not the app is running, including for VMs started with plain `limactl start`.
public struct LaunchAgentManager: Sendable {
    public enum State: Sendable, Equatable {
        /// Not registered with launchd.
        case notLoaded
        /// Registered; the helper starts on the next connection.
        case waiting
        case running(pid: Int32)
        /// Registered, but the helper's last run failed (see the log).
        case failed(exitCode: Int32)
    }

    public struct Failure: Error, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    public let uid = getuid()
    public var domain: String { "gui/\(uid)" }

    public init() {}

    /// What one registration of the helper consists of.
    struct Agent {
        var label: String
        var arguments: [String]
        /// By the name the helper asks launchd for. The VMs connect to "Listener".
        var sockets: [String: URL]
        var log: URL
        var plist: URL { NetworkPaths.launchAgentsDirectory.appending(path: "\(label).plist") }
    }

    func agent(for network: VirtualNetwork) -> Agent {
        var sockets = ["Listener": URL(fileURLWithPath: network.socketPath)]
        // The control socket is for guest-only networks (docs/17).
        if network.isGuestOnly { sockets["Control"] = NetworkPaths.control(for: network.name) }
        return Agent(label: network.launchLabel, arguments: ["--network", network.name], sockets: sockets, log: NetworkPaths.log(for: network.name))
    }

    /// The LaunchAgent property list for `network`.
    public func plist(for network: VirtualNetwork, helper: URL = NetworkPaths.installedHelper) -> [String: Any] {
        plist(for: agent(for: network), helper: helper)
    }

    func plist(for agent: Agent, helper: URL) -> [String: Any] {
        var env: [String: String] = [:]
        if let dir = ProcessInfo.processInfo.environment["HANALIMA_SUPPORT_DIR"], !dir.isEmpty {
            env["HANALIMA_SUPPORT_DIR"] = dir
        }
        var plist: [String: Any] = [
            "Label": agent.label,
            "ProgramArguments": [helper.path] + agent.arguments,
            "Sockets": agent.sockets.mapValues { ["SockPathName": $0.path, "SockPathMode": 0o600] as [String: Any] },
            "StandardOutPath": agent.log.path,
            "StandardErrorPath": agent.log.path,
            // Background QoS would starve packet forwarding.
            "ProcessType": "Interactive",
        ]
        if !env.isEmpty { plist["EnvironmentVariables"] = env }
        return plist
    }

    /// Writes the plist and (re)loads it. Any running helper is stopped, so attached VMs lose
    /// this network until they are restarted.
    public func install(_ network: VirtualNetwork, helper: URL = NetworkPaths.installedHelper) throws {
        // Written by the previous helper.
        try install(agent(for: network), helper: helper, stale: [NetworkPaths.control(for: network.name), NetworkPaths.status(for: network.name)])
    }

    /// Registers a simulated Wi-Fi network (docs/35) with a copy of `bundled`, unless it is already,
    /// or its helper is running: the VMs would lose it for a moment.
    public func registerWireless(_ id: UUID, bundled: URL) throws {
        let agent = WirelessNetwork.agent(of: id)
        let helper = try HelperInstaller.installIfNeeded(from: bundled, into: WirelessNetwork.helperDirectory)
        if needsRegistration(agent) || (registeredProgram(in: agent.plist) != helper.path && !isRunning(agent)) {
            try install(agent, helper: helper, stale: [])
        }
        HelperInstaller.removeUnusedCopies(in: WirelessNetwork.helperDirectory, inUse: programsInUse())
    }

    private func install(_ agent: Agent, helper: URL, stale: [URL]) throws {
        let fm = FileManager.default, socket = agent.sockets["Listener"]!
        try fm.createDirectory(at: NetworkPaths.launchAgentsDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: socket.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: NetworkPaths.logDirectory, withIntermediateDirectories: true)

        let url = agent.plist
        let data = try PropertyListSerialization.data(fromPropertyList: plist(for: agent, helper: helper),
                                                      format: .xml, options: 0)
        try data.write(to: url, options: .atomic)

        bootoutAndWait(label: agent.label)
        // launchd refuses to bind over a stale socket file.
        for file in Set(agent.sockets.values).union(stale) { try? fm.removeItem(at: file) }
        var out = launchctl(["bootstrap", domain, url.path])
        for _ in 0..<5 where out.status != 0 {
            Thread.sleep(forTimeInterval: 0.5)
            out = launchctl(["bootstrap", domain, url.path])
        }
        guard out.status == 0 else {
            throw Failure(message: String(localized: "launchctl bootstrap に失敗しました: \(out.output.trimmingCharacters(in: .whitespacesAndNewlines))"))
        }
        // launchd creates the socket asynchronously; wait so a VM started right away can connect.
        // The first registration of a new helper file can take several seconds (Background Task
        // Management checks it), more so when several agents register at once.
        for _ in 0..<300 where !fm.fileExists(atPath: socket.path) {
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard fm.fileExists(atPath: socket.path) else {
            throw Failure(message: String(localized: "launchd がソケット \(socket.path) を作成しませんでした"))
        }
    }

    /// Unloads the agent and removes its plist, socket and status file.
    public func uninstall(_ name: String) {
        bootoutAndWait(label: NetworkPaths.launchLabel(for: name))
        let fm = FileManager.default
        try? fm.removeItem(at: NetworkPaths.launchAgentPlist(for: name))
        try? fm.removeItem(at: NetworkPaths.socket(for: name))
        try? fm.removeItem(at: NetworkPaths.control(for: name))
        try? fm.removeItem(at: NetworkPaths.status(for: name))
        try? fm.removeItem(at: NetworkPaths.leases(for: name))
    }

    /// Whether the plist names another helper than the current copy, or is missing. Reads only
    /// files: whether launchd still knows it is for `registerWireless`, at the app's start.
    public func isWirelessOutdated(_ id: UUID) -> Bool {
        registeredProgram(in: WirelessNetwork.agent(of: id).plist) != NetworkPaths.currentHelper(in: WirelessNetwork.helperDirectory).path
    }

    /// Ends a simulated Wi-Fi network's registration and removes its log. Its definition stays.
    public func unregisterWireless(_ id: UUID) {
        let agent = WirelessNetwork.agent(of: id)
        bootoutAndWait(label: agent.label)
        for file in [agent.plist, agent.log] + agent.sockets.values { try? FileManager.default.removeItem(at: file) }
    }

    /// Stops the helper without unregistering; launchd starts it again on the next connection.
    public func restart(_ name: String) {
        _ = launchctl(["kill", "SIGTERM", "\(domain)/\(NetworkPaths.launchLabel(for: name))"])
    }

    /// The program path in `name`'s plist on disk.
    public func registeredProgram(of name: String) -> String? {
        registeredProgram(in: NetworkPaths.launchAgentPlist(for: name))
    }

    private func registeredProgram(in plist: URL) -> String? {
        guard let data = try? Data(contentsOf: plist),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let args = plist["ProgramArguments"] as? [String] else { return nil }
        return args.first
    }

    /// Re-registers agents that point at an older helper copy, but only while their helper is not
    /// running, so attached VMs keep their network; the rest are retried on a later call.
    /// Returns the names that were re-registered.
    @discardableResult
    public func upgradeIdleAgents(_ networks: [VirtualNetwork], helper: URL = NetworkPaths.installedHelper) -> [String] {
        var upgraded: [String] = []
        for network in networks where isInstalled(network.name) && registeredProgram(of: network.name) != helper.path {
            if case .running = state(of: network.name) { continue }
            if (try? install(network, helper: helper)) != nil { upgraded.append(network.name) }
        }
        return upgraded
    }

    public func state(of name: String) -> State { state(ofLabel: NetworkPaths.launchLabel(for: name)) }

    private func isRunning(_ agent: Agent) -> Bool {
        if case .running = state(ofLabel: agent.label) { true } else { false }
    }

    private func state(ofLabel label: String) -> State {
        let out = launchctl(["print", "\(domain)/\(label)"])
        guard out.status == 0 else { return .notLoaded }
        return Self.parseState(out.output)
    }

    public func isInstalled(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: NetworkPaths.launchAgentPlist(for: name).path)
    }

    /// Whether launchd doesn't know the network now or won't at the next login. The plist alone
    /// isn't enough: a job can be removed from launchd while its plist stays (`launchctl bootout`).
    /// Only launchctl's "could not find service" (113) counts: registering again stops a running
    /// helper, so any other failure must not lead to it.
    public func needsRegistration(_ name: String) -> Bool {
        needsRegistration(plist: NetworkPaths.launchAgentPlist(for: name), label: NetworkPaths.launchLabel(for: name))
    }

    private func needsRegistration(_ agent: Agent) -> Bool { needsRegistration(plist: agent.plist, label: agent.label) }

    private func needsRegistration(plist: URL, label: String) -> Bool {
        !FileManager.default.fileExists(atPath: plist.path) || launchctl(["print", "\(domain)/\(label)"]).status == 113
    }

    /// Labels of all HanaLima network agents currently on disk.
    public func installedNetworkNames() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: NetworkPaths.launchAgentsDirectory.path)) ?? []
        return files.compactMap { file in
            guard file.hasPrefix(NetworkPaths.labelPrefix), file.hasSuffix(".plist") else { return nil }
            return String(file.dropFirst(NetworkPaths.labelPrefix.count).dropLast(".plist".count))
        }
    }

    /// The helper copies that any registration uses, those of simulated Wi-Fi networks included.
    func programsInUse() -> [String] {
        let dir = NetworkPaths.launchAgentsDirectory
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { ($0.hasPrefix(NetworkPaths.labelPrefix) || $0.hasPrefix(WirelessNetwork.labelPrefix)) && $0.hasSuffix(".plist") }
            .compactMap { registeredProgram(in: dir.appending(path: $0)) }
    }

    static func parseState(_ output: String) -> State {
        var pid: Int32?
        var running = false
        var lastExit: Int32?
        for line in output.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t == "state = running" { running = true }
            if t.hasPrefix("pid = "), let p = Int32(t.dropFirst("pid = ".count)) { pid = p }
            if t.hasPrefix("last exit code = "), let c = Int32(t.dropFirst("last exit code = ".count)) { lastExit = c }
        }
        if running, let pid { return .running(pid: pid) }
        if let lastExit, lastExit != 0 { return .failed(exitCode: lastExit) }
        return .waiting
    }

    /// The last error line the helper logged, for showing next to a failed network.
    public func lastError(of name: String) -> String? {
        guard let text = try? String(contentsOf: NetworkPaths.log(for: name), encoding: .utf8) else { return nil }
        return text.split(separator: "\n").last { $0.contains("error:") }
            .map { String($0.split(separator: " ", maxSplits: 1).last ?? $0) }
    }

    /// `bootout` can return while the job is still exiting: a helper with VMs attached stops its
    /// vmnet interfaces on SIGTERM first. Bootstrapping the same label meanwhile fails with
    /// "Bootstrap failed: 5: Input/output error", so wait (up to 10 s) until launchd forgets it.
    private func bootoutAndWait(label: String) {
        let service = "\(domain)/\(label)"
        launchctl(["bootout", service])
        for _ in 0..<200 where launchctl(["print", service]).status == 0 {
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    @discardableResult
    private func launchctl(_ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// Installs the helper bundled in the app as a copy whose name contains a hash of its contents.
///
/// launchd pins a LaunchAgent to the code signature (cdhash) of its program when the agent is
/// registered: if the file is later replaced by a different build, launchd refuses to spawn it
/// ("spawn failed", last exit code 78) until the agent is registered again. So a new helper never
/// overwrites the old one. Agents are re-registered onto the new copy while their helper is not
/// running (`LaunchAgentManager.upgradeIdleAgents`), and old copies are removed once no agent uses them.
public enum HelperInstaller {
    /// Copies `bundled` into the helper directory unless that version is already there, and
    /// makes it the current helper. Returns the installed copy.
    @discardableResult
    public static func installIfNeeded(from bundled: URL, into dir: URL = NetworkPaths.helperDirectory) throws -> URL {
        let fm = FileManager.default
        let data = try Data(contentsOf: bundled)
        let name = "hanalima-netd-" + SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
        let dest = dir.appending(path: name)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if !fm.contentsEqual(atPath: bundled.path, andPath: dest.path) {
            let tmp = dir.appending(path: ".\(name).\(UUID().uuidString)")
            try fm.copyItem(at: bundled, to: tmp)
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: tmp, to: dest)
        }
        if NetworkPaths.currentHelper(in: dir) != dest {
            try Data(name.utf8).write(to: dir.appending(path: "current"), options: .atomic)
        }
        return dest
    }

    /// Deletes helper copies that are neither current nor used by a registered agent.
    public static func removeUnusedCopies(agents: LaunchAgentManager = LaunchAgentManager()) {
        removeUnusedCopies(in: NetworkPaths.helperDirectory, inUse: agents.programsInUse())
    }

    static func removeUnusedCopies(in dir: URL, inUse programs: [String]) {
        let fm = FileManager.default
        var keep: Set<String> = [NetworkPaths.currentHelper(in: dir).lastPathComponent]
        for program in programs { keep.insert(URL(fileURLWithPath: program).lastPathComponent) }
        let files = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        for file in files where file.hasPrefix("hanalima-netd") && !keep.contains(file) {
            try? fm.removeItem(at: dir.appending(path: file))
        }
    }
}
