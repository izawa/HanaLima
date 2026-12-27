import Foundation
import LimaKit
import NetworkKit

/// Makes simulated Wi-Fi networks and changes the losses between their VMs (docs/35).
@main
struct HanaLimaWireless {
    static func main() async {
        do {
            try await HanaLimaWireless().run(Command(Array(CommandLine.arguments.dropFirst())))
        } catch let error as UsageError {
            complain("\(error.message)\n\n\(Command.usage)")
            exit(2)
        } catch {
            complain("error: \(error.localizedDescription)")
            exit(1)
        }
    }

    private static func complain(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    /// `Contents/Helpers` of the app, also when started through a link.
    private let helpers = Bundle.main.executableURL!.resolvingSymlinksInPath().deletingLastPathComponent()
    private let agents = LaunchAgentManager()

    private func run(_ command: Command) async throws {
        // All but these may register the helper, "show" too.
        if command != .help, command != .list { try WirelessNetwork.lockAll() }
        switch command {
        case .help: print(Command.usage)
        case .create(let name): try create(name)
        case .list: try await list()
        case .show(let reference):
            let network = try find(reference), radios = try await radios(of: network)
            print(try radios.report(network, try ask(network)), terminator: "")
        case .attach(let reference, let vm):
            let network = try find(reference)
            let instance = try await self.vm(vm)
            guard instance.wirelessOption == nil else { throw Refusal("\(vm) already has a wireless NIC; detach it first") }
            try await set(RadioSetting.new(in: network.id), of: instance) { try register(network.id) }
            print("\(vm) has a radio in \(network.name) from its next start.")
        case .detach(let vm):
            let instance = try await self.vm(vm)
            guard instance.wirelessOption != nil else { throw Refusal("\(vm) has no wireless NIC") }
            try await set(nil, of: instance)
            print("\(vm) has no radio any more. /etc/systemd/network/10-hanalima-*.link may be left in the guest; it does nothing there.")
        case .loss(let reference, let from, let to, let dB, let oneWay):
            let network = try find(reference)
            let changes = try await radios(of: network).changes(from: from, to: to, dB: dB, oneWay: oneWay)
            _ = try ask(network, changes)
            let value = Radios.decimal(dB ?? network.defaultLoss)
            print("\(from) \(oneWay ? "->" : "<->") \(to): \(value) dB, until the network's helper ends (\"save\" keeps it)")
        case .save(let reference):
            var network = try find(reference)
            let vms = try await client().list()
            try Radios.checkReadable(vms)
            network.losses = Radios(of: network.id, among: vms).current(try ask(network).losses)
            try network.save()
            print("Saved the losses of \(network.name).")
        case .delete(let reference):
            // A definition that can't be read any more can still be deleted by its UUID.
            let id = try UUID(uuidString: reference) ?? find(reference).id
            let definition = WirelessNetwork.definition(of: id)
            guard FileManager.default.fileExists(atPath: definition.path) else { throw Refusal("no wireless network \(reference)") }
            try Radios.checkUnused(id, among: try await client().list())
            agents.unregisterWireless(id)
            try FileManager.default.removeItem(at: definition)
            print("Deleted \(reference).")
        }
    }

    private func create(_ name: String) throws {
        guard !name.isEmpty, !name.hasPrefix("-"), !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }),
              UUID(uuidString: name) == nil else { throw Refusal("this can't be a network's name") }
        guard try !WirelessNetwork.all().networks.contains(where: { $0.name == name }) else { throw Refusal("there is already a wireless network \(name)") }
        let network = WirelessNetwork(name: name)
        try network.save()
        do {
            try register(network.id)
        } catch {
            agents.unregisterWireless(network.id)
            try? FileManager.default.removeItem(at: WirelessNetwork.definition(of: network.id))
            throw error
        }
        print("Created \(name) (\(network.id.uuidString.lowercased())), \(Radios.decimal(network.defaultLoss)) dB between any two VMs.")
    }

    private func list() async throws {
        let (networks, unreadable) = try WirelessNetwork.all()
        guard !networks.isEmpty || !unreadable.isEmpty else { return print("No wireless networks.") }
        let vms = try await client().list()
        print(Radios.table([["NAME", "UUID", "VMS"]] + networks.map { network in
            let names = Radios(of: network.id, among: vms).radios.map(\.vm.name)
            return [network.name, network.id.uuidString.lowercased(), names.isEmpty ? "-" : names.joined(separator: ", ")]
        } + unreadable.map { ["(can't be read)", $0.uuidString.lowercased(), "-"] }), terminator: "")
    }

    private func find(_ reference: String) throws -> WirelessNetwork {
        if let id = UUID(uuidString: reference) { return try WirelessNetwork.load(id) }
        let found = try WirelessNetwork.all().networks.filter { $0.name == reference }
        guard let network = found.first else { throw Refusal("no wireless network \(reference)") }
        guard found.count == 1 else { throw Refusal("several networks are named \(reference); use the UUID") }
        return network
    }

    private func radios(of network: WirelessNetwork) async throws -> Radios {
        Radios(of: network.id, among: try await client().list())
    }

    private func vm(_ name: String) async throws -> LimaInstance {
        guard let vm = try await client().list().first(where: { $0.name == name }) else { throw Refusal("no VM \(name)") }
        return vm
    }

    /// Writes or removes `vmOpts.hanalima.wireless`, after `prepare` once it is clear that it can be.
    private func set(_ radio: JSONValue?, of vm: LimaInstance, prepare: () throws -> Void = {}) async throws {
        try vm.checkEditable()
        let client = try client()
        let written = try JSONValue.parseYAML(client.configYAML(of: vm))["vmOpts"]?["hanalima"]?["wireless"]
        // Not the address: YAML parsers disagree about 12:34:56:10:20:30, which some take for a number.
        guard RadioSetting(written) == nil || RadioSetting(written) == RadioSetting(vm.wirelessOption) else { throw Refusal(Self.overridden) }
        let config = try client.config(of: vm)
        try prepare()
        var changed = config
        changed.wireless = radio
        for try await _ in client.edit(vm.name, set: changed.setExpressions(comparedTo: config)) {}
        guard try await self.vm(vm.name).wirelessOption == radio else {
            throw Refusal(Self.overridden)
        }
    }

    private static let overridden = "Lima doesn't use the VM's own wireless setting: _config/override.yaml or default.yaml sets vmOpts.hanalima"

    private func ask(_ network: WirelessNetwork, _ changes: [LossTable.Change]? = nil) throws -> WirelessControl.Response {
        try register(network.id)
        return try WirelessControl.send(.init(changes: changes), to: network.id)
    }

    private func register(_ id: UUID) throws {
        try agents.registerWireless(id, bundled: helpers.appending(path: "hanalima-netd"))
    }

    private func client() throws -> LimaClient {
        guard let limactl = LimaClient.locate() else { throw Refusal("limactl not found") }
        var environment = ProcessInfo.processInfo.environment
        // The driver of the same app: an older one leaves the setting out without a word.
        let drivers = helpers.appending(path: "HanaLimaDriver.app/Contents/MacOS").path
        environment["LIMA_DRIVERS_PATH"] = [drivers, environment["LIMA_DRIVERS_PATH"]].compactMap { $0 }.joined(separator: ":")
        return LimaClient(limactlURL: limactl, environment: environment)
    }
}
