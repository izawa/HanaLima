import Foundation
import LimaKit
import NetworkKit
import WirelessKit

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

    private static func complain(_ text: String) { FileHandle.standardError.write(Data((Report.printable(text) + "\n").utf8)) }

    private func say(_ text: String, terminator: String = "\n") { print(Report.printable(text), terminator: terminator) }

    /// `Contents/Helpers` of the app, also when started through a link.
    private static let helpers = Bundle.main.executableURL!.resolvingSymlinksInPath().deletingLastPathComponent()
    private let networks = WirelessNetworks(bundledHelper: helpers.appending(path: "hanalima-netd"))

    private func run(_ command: Command) async throws {
        switch command {
        case .help: say(Command.usage)
        case .create(let name):
            let network = try await networks.create(name)
            say("Created \(name) (\(network.id.uuidString.lowercased())), \(Report.decimal(network.defaultLoss)) dB between any two VMs.")
        case .list: try await list()
        case .show(let reference):
            let network = try find(reference), radios = Radios(of: network.id, among: try await client().list())
            say(Report.text(network.name, network.id, try WirelessBoard(network, radios, now: try await networks.ask(network.id))), terminator: "")
        case .attach(let reference, let vm):
            let network = try find(reference)
            try await networks.attach(vm, to: network.id, client: try client())
            say("\(vm) has a radio in \(network.name) from its next start.")
        case .detach(let vm):
            try await networks.detach(vm, client: try client())
            say("\(vm) has no radio any more. /etc/systemd/network/10-hanalima-*.link may be left in the guest; it does nothing there.")
        case .loss(let reference, let from, let to, let dB, let oneWay):
            let network = try find(reference)
            let changes = try Radios(of: network.id, among: try await client().list()).changes(from: from, to: to, dB: dB, oneWay: oneWay)
            try await networks.ask(network.id, changes)
            let value = Report.decimal(dB ?? network.defaultLoss)
            say("\(from) \(oneWay ? "->" : "<->") \(to): \(value) dB, until the network's helper ends (\"save\" keeps it)")
        case .run(let reference, let file):
            let network = try find(reference), draft = try ScenarioDraft(yaml: String(contentsOf: URL(filePath: file), encoding: .utf8))
            let radios = Radios(of: network.id, among: try await client().list()), scenario = try draft.resolved(radios)
            try await networks.run(scenario, names: radios.names, in: network.id)
            say("Started, for \(Report.decimal(scenario.duration)) s. Then the losses go back to what they were (\"stop\" ends it early).")
        case .stop(let reference):
            try await networks.stopScenario(in: find(reference).id)
            say("Stopped. The losses are what they were before.")
        case .record(let reference, let number, let csv):
            let records = ScenarioRecord.all(of: try find(reference).id)
            guard number <= records.count else {
                throw NetdControl.Failure(message: records.isEmpty ? "no scenario has run here yet" : "only the last \(records.count) runs are kept")
            }
            let record = records[number - 1]
            say(csv ? record.csv : Report.text(record, number: number, of: records.count), terminator: "")
        case .save(let reference):
            let network = try find(reference)
            try await networks.saveLosses(of: network.id) { try await client().list() }
            say("Saved the losses of \(network.name).")
        case .delete(let reference):
            // A definition that can't be read any more can still be deleted by its UUID.
            try await networks.delete(try UUID(uuidString: reference) ?? find(reference).id) { try await client().list() }
            say("Deleted \(reference).")
        }
    }

    private func list() async throws {
        let (networks, unreadable) = try WirelessNetwork.all()
        guard !networks.isEmpty || !unreadable.isEmpty else { return say("No wireless networks.") }
        let vms = try await client().list()
        say(Report.table([["NAME", "UUID", "VMS"]] + networks.map { network in
            let names = Radios(of: network.id, among: vms).radios.map(\.vm.name)
            return [network.name, network.id.uuidString.lowercased(), names.isEmpty ? "-" : names.joined(separator: ", ")]
        } + unreadable.map { ["(can't be read)", $0.uuidString.lowercased(), "-"] }), terminator: "")
    }

    private func find(_ reference: String) throws -> WirelessNetwork {
        if let id = UUID(uuidString: reference) { return try WirelessNetwork.load(id) }
        let found = try WirelessNetwork.all().networks.filter { $0.name == reference }
        guard let network = found.first else { throw WirelessRefusal.noNetwork(reference) }
        guard found.count == 1 else { throw WirelessRefusal.ambiguousName(reference) }
        return network
    }

    private func client() throws -> LimaClient {
        guard let limactl = LimaClient.locate() else { throw NetdControl.Failure(message: "limactl not found") }
        var environment = ProcessInfo.processInfo.environment
        // The driver of the same app: an older one leaves the setting out without a word.
        let drivers = Self.helpers.appending(path: "HanaLimaDriver.app/Contents/MacOS").path
        environment["LIMA_DRIVERS_PATH"] = [drivers, environment["LIMA_DRIVERS_PATH"]].compactMap { $0 }.joined(separator: ":")
        return LimaClient(limactlURL: limactl, environment: environment)
    }
}
