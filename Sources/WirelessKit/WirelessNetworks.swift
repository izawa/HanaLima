import Foundation
import LimaKit
import NetworkKit

/// Makes, changes and deletes simulated Wi-Fi networks. Blocks for as long as launchd and the helper take.
public struct WirelessNetworks: Sendable {
    /// The `hanalima-netd` of the app that this is part of.
    let bundledHelper: URL
    private let agents = LaunchAgentManager()

    public init(bundledHelper: URL) { self.bundledHelper = bundledHelper }

    @discardableResult
    public func create(_ name: String) async throws -> WirelessNetwork {
        let lock = try await WirelessNetwork.lock()
        defer { try? lock.close() }
        try Self.check(name, for: nil)
        let network = WirelessNetwork(name: name)
        try network.save()
        do {
            try register(network.id)
        } catch {
            agents.unregisterWireless(network.id)
            try? FileManager.default.removeItem(at: WirelessNetwork.definition(of: network.id))
            throw error
        }
        return network
    }

    public func rename(_ id: UUID, to name: String) async throws {
        try await change(id) { network in
            try Self.check(name, for: id)
            network.name = name
        }
    }

    public func setAccessPoint(_ nic: UUID?, of id: UUID) async throws { try await change(id) { $0.accessPoint = nic } }

    /// Keeps the losses as they are now for the next time. `vms` lists all of Lima's.
    public func saveLosses(of id: UUID, vms: () async throws -> [LimaInstance]) async throws {
        let lock = try await WirelessNetwork.lock()
        defer { try? lock.close() }
        var network = try WirelessNetwork.load(id)
        let vms = try await vms()
        try Radios.checkReadable(vms)
        try register(id)
        let now = try WirelessControl.send(.init(), to: id)
        guard now.scenario == nil else { throw WirelessRefusal.scenarioRunning }
        network.losses = Radios(of: id, among: vms).current(now.losses)
        try network.save()
    }

    /// Also a network whose definition can't be read any more. `vms` lists all of Lima's.
    public func delete(_ id: UUID, vms: () async throws -> [LimaInstance]) async throws {
        let lock = try await WirelessNetwork.lock()
        defer { try? lock.close() }
        let definition = WirelessNetwork.definition(of: id)
        guard FileManager.default.fileExists(atPath: definition.path) else { throw WirelessRefusal.noNetwork(id.uuidString.lowercased()) }
        try Radios.checkUnused(id, among: try await vms())
        agents.unregisterWireless(id)
        // First what the definition stands for, so that a failure can be tried again.
        let records = ScenarioRecord.directory(of: id)
        if FileManager.default.fileExists(atPath: records.path) { try FileManager.default.removeItem(at: records) }
        try FileManager.default.removeItem(at: definition)
    }

    /// Changes the losses of the running network, or only asks. Starts its helper if need be.
    @discardableResult
    public func ask(_ id: UUID, _ changes: [LossTable.Change]? = nil) async throws -> WirelessControl.Response {
        try await registerIfDefined(id)
        return try WirelessControl.send(.init(changes: changes), to: id)
    }

    /// Starts a scenario in the running network; its helper takes it from there. `names` are for the record.
    public func run(_ scenario: LossScenario, names: [String: String], in id: UUID) async throws {
        try await registerIfDefined(id)
        guard try WirelessControl.send(.init(), to: id).scenario == nil else { throw WirelessRefusal.scenarioRunning }
        // An older helper that is still running takes this for a question.
        guard try WirelessControl.send(.init(scenario: scenario, names: names), to: id).scenario?.id == scenario.id else {
            throw WirelessRefusal.oldHelper
        }
    }

    /// Stops this one, or whichever runs.
    public func stopScenario(_ scenario: UUID? = nil, in id: UUID) async throws {
        try await registerIfDefined(id)
        guard let running = try WirelessControl.send(.init(), to: id).scenario?.id, scenario == nil || scenario == running else { throw WirelessRefusal.noScenario }
        guard try WirelessControl.send(.init(stops: running), to: id).scenario?.id != running else { throw WirelessRefusal.oldHelper }
    }

    /// Makes sure that launchd starts this app's helper for the network, unless one is running.
    public func registerIfDefined(_ id: UUID) async throws {
        let lock = try await WirelessNetwork.lock()
        defer { try? lock.close() }
        guard FileManager.default.fileExists(atPath: WirelessNetwork.definition(of: id).path) else { throw WirelessRefusal.noNetwork(id.uuidString.lowercased()) }
        try register(id)
    }

    // MARK: - The VMs' radios

    /// Gives a stopped VM a radio in the network from its next start; `replacing` the one it has, if any.
    public func attach(_ vm: String, to id: UUID, replacing: Bool = false, client: LimaClient, log: @escaping @Sendable (LogEntry) async -> Void = { _ in }) async throws {
        let lock = try await WirelessNetwork.lock()
        defer { try? lock.close() }
        _ = try WirelessNetwork.load(id)
        let instance = try await Self.instance(vm, client)
        try instance.checkCanHaveRadio()
        guard replacing || instance.wirelessOption == nil else { throw WirelessRefusal.alreadyAttached(vm) }
        try await set(RadioSetting.new(in: id), of: instance, client: client, log: log) { try register(id) }
    }

    /// Takes the VM's radio away, also one of a network that is gone.
    public func detach(_ vm: String, client: LimaClient, log: @escaping @Sendable (LogEntry) async -> Void = { _ in }) async throws {
        let lock = try await WirelessNetwork.lock()
        defer { try? lock.close() }
        let instance = try await Self.instance(vm, client)
        guard instance.wirelessOption != nil else { throw WirelessRefusal.notAttached(vm) }
        try await set(nil, of: instance, client: client, log: log) {}
    }

    /// Writes or removes `vmOpts.hanalima.wireless`, after `prepare` once it is clear that it can be.
    private func set(_ radio: JSONValue?, of vm: LimaInstance, client: LimaClient, log: @Sendable (LogEntry) async -> Void, prepare: () throws -> Void) async throws {
        try vm.checkWirelessEditable()
        let written = try JSONValue.parseYAML(client.configYAML(of: vm))["vmOpts"]?["hanalima"]?["wireless"]
        // Not the address: YAML parsers disagree about 12:34:56:10:20:30, which some take for a number.
        guard RadioSetting(written) == nil || RadioSetting(written) == RadioSetting(vm.wirelessOption) else { throw WirelessRefusal.overridden }
        let config = try client.config(of: vm)
        try prepare()
        var changed = config
        changed.wireless = radio
        for try await entry in client.edit(vm.name, set: changed.setExpressions(comparedTo: config)) { await log(entry) }
        guard try await Self.instance(vm.name, client).wirelessOption == radio else { throw WirelessRefusal.overridden }
    }

    private static func instance(_ name: String, _ client: LimaClient) async throws -> LimaInstance {
        guard let vm = try await client.list().first(where: { $0.name == name }) else { throw WirelessRefusal.noVM(name) }
        return vm
    }

    // MARK: -

    private func register(_ id: UUID) throws { try agents.registerWireless(id, bundled: bundledHelper) }

    private func change(_ id: UUID, _ body: (inout WirelessNetwork) throws -> Void) async throws {
        let lock = try await WirelessNetwork.lock()
        defer { try? lock.close() }
        var network = try WirelessNetwork.load(id)
        try body(&network)
        try network.save()
    }

    /// Whether `name` can be the name of the network `id`, or of a new one.
    private static func check(_ name: String, for id: UUID?) throws {
        let forbidden = CharacterSet.controlCharacters.union(.newlines)
        guard name.contains(where: { !$0.isWhitespace }), !name.hasPrefix("-"), !name.unicodeScalars.contains(where: forbidden.contains),
              UUID(uuidString: name) == nil else { throw WirelessRefusal.badName }
        guard try !WirelessNetwork.all().networks.contains(where: { $0.name == name && $0.id != id }) else { throw WirelessRefusal.nameTaken(name) }
    }
}
