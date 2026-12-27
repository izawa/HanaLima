import Foundation
import LimaKit
import NetworkKit

/// Why something can't be done with a simulated Wi-Fi network (docs/35). The description is the
/// command's; the app has words of its own.
public enum WirelessRefusal: Error, Equatable, LocalizedError {
    case badName, nameTaken(String), noNetwork(String), ambiguousName(String)
    case noVM(String), wrongDriver(String), notLinux(String), notStopped(String, status: String), hibernated(String)
    case alreadyAttached(String), notAttached(String)
    /// Lima's `_config` decides over the VM's own setting.
    case overridden
    case notInNetwork(String), sameVM, sameNIC(String, String), outOfRange
    case unreadableVM(String), inUse([String])
    /// The helper that runs is of an older app, and knows no scenarios.
    case oldHelper
    case scenarioRunning, noScenario

    public var errorDescription: String? {
        switch self {
        case .badName: "this can't be a network's name"
        case .nameTaken(let name): "there is already a wireless network \(name)"
        case .noNetwork(let name): "no wireless network \(name)"
        case .ambiguousName(let name): "several networks are named \(name); use the UUID"
        case .noVM(let vm): "no VM \(vm)"
        case .wrongDriver(let vm): "\(vm) doesn't use HanaLima's driver (vmType: hanalima)"
        case .notLinux(let vm): "\(vm) isn't a Linux VM"
        case .notStopped(let vm, let status): "\(vm) must be stopped first (it is \(status))"
        case .hibernated(let vm): "\(vm) is hibernated; start it and shut it down first"
        case .alreadyAttached(let vm): "\(vm) already has a wireless NIC; detach it first"
        case .notAttached(let vm): "\(vm) has no wireless NIC"
        case .overridden: "Lima doesn't use the VM's own wireless setting: _config/override.yaml or default.yaml sets vmOpts.hanalima"
        case .notInNetwork(let vm): "\(vm) isn't attached to this network"
        case .sameVM: "the two VMs must differ"
        case .sameNIC(let a, let b): "\(a) and \(b) have the same wireless NIC (one is a copy); detach and attach one of them"
        case .outOfRange: "a loss must be from \(Int(LossTable.range.lowerBound)) to \(Int(LossTable.range.upperBound)) dB"
        case .unreadableVM(let vm): "can't read the settings of \(vm), which may use this network"
        case .inUse(let vms): "still used by \(vms.joined(separator: ", ")); detach first"
        case .oldHelper: "the network's helper is an older one, which knows no scenarios; shut down the network's VMs to have it replaced"
        case .scenarioRunning: "a scenario is running; stop it first"
        case .noScenario: "no scenario is running"
        }
    }
}

/// `vmOpts.hanalima.wireless`.
public struct RadioSetting: Equatable, Sendable {
    public var network: UUID
    public var nic: UUID

    public init?(_ value: JSONValue?) {
        guard let network = value?["network"]?.stringValue.flatMap(UUID.init(uuidString:)),
              let nic = value?["nic"]?.stringValue.flatMap(UUID.init(uuidString:)) else { return nil }
        self.network = network; self.nic = nic
    }

    /// A NIC of its own for a VM.
    public static func new(in network: UUID) -> JSONValue {
        .object(["network": .string(network.uuidString.lowercased()), "nic": .string(UUID().uuidString.lowercased()),
                 "mac": .string(MACBytes.randomRadio().description)])
    }

    /// For `limactl clone`: a NIC of its own in the same network, when the source has one in its own lima.yaml.
    public static func cloneExpressions(sourceConfig: String) -> [String] {
        guard let option = try? JSONValue.parseYAML(sourceConfig)["vmOpts"]?["hanalima"]?["wireless"],
              let source = RadioSetting(option) else { return [] }
        return [".vmOpts.hanalima.wireless = \(new(in: source.network).yqText)"]
    }
}

extension LimaInstance {
    /// Also with a value the driver would refuse, or another driver: that VM may come back.
    public var wirelessOption: JSONValue? {
        let value = config?["vmOpts"]?["hanalima"]?["wireless"]
        return value == .null ? nil : value
    }

    /// Why the VM can't have a radio.
    public func checkCanHaveRadio() throws(WirelessRefusal) {
        guard usesHanaLimaDriver else { throw .wrongDriver(name) }
        guard isLinuxGuest else { throw .notLinux(name) }
    }

    /// Why the VM's radio can't be added or removed now.
    public func checkWirelessEditable() throws(WirelessRefusal) {
        guard status == .stopped else { throw .notStopped(name, status: status.rawValue) }
        guard !SavedState.exists(instanceDir: instanceDir) else { throw .hibernated(name) }
    }
}

/// The VMs that have a radio in one network.
public struct Radios: Sendable {
    public struct Radio: Sendable { public var vm: LimaInstance; public var nic: UUID }
    public let radios: [Radio]

    public init(of network: UUID, among vms: [LimaInstance]) {
        radios = vms.compactMap { vm in
            RadioSetting(vm.wirelessOption).flatMap { $0.network == network ? Radio(vm: vm, nic: $0.nic) : nil }
        }.sorted { $0.vm.name < $1.vm.name }
    }

    /// The VMs by the UUIDs of their NICs, but for copies that share one.
    public var names: [String: String] {
        Dictionary(grouping: radios, by: \.nic.uuidString).compactMapValues { $0.count == 1 ? $0[0].vm.name : nil }
    }

    /// The NIC of a VM, unless a copy of the VM has the same.
    public func nic(of vm: String) throws(WirelessRefusal) -> UUID {
        guard let radio = radios.first(where: { $0.vm.name == vm }) else { throw .notInNetwork(vm) }
        if let other = radios.first(where: { $0.nic == radio.nic && $0.vm.name != vm }) { throw .sameNIC(vm, other.vm.name) }
        return radio.nic
    }

    public func changes(from: String, to: String, dB: Double?, oneWay: Bool) throws(WirelessRefusal) -> [LossTable.Change] {
        guard from != to else { throw .sameVM }
        if let dB, !LossTable.range.contains(dB) { throw .outOfRange }
        let there = LossTable.Direction(from: try nic(of: from), to: try nic(of: to))
        return (oneWay ? [there] : [there, there.reversed]).map { .init($0, dB: dB) }
    }

    /// Of `losses`, those between VMs that are still attached.
    public func current(_ losses: [LossTable.Change]) -> [LossTable.Change] {
        let nics = Set(radios.map(\.nic))
        return losses.filter { nics.contains($0.direction.from) && nics.contains($0.direction.to) }
            .sorted { ($0.direction.from.uuidString, $0.direction.to.uuidString) < ($1.direction.from.uuidString, $1.direction.to.uuidString) }
    }

    /// A VM whose settings can't be read may have a radio in any network.
    public static func checkReadable(_ vms: [LimaInstance]) throws(WirelessRefusal) {
        if let vm = vms.first(where: { $0.config?.objectValue == nil }) { throw .unreadableVM(vm.name) }
    }

    /// Deleting is refused as long as a VM would lose its network, or might.
    public static func checkUnused(_ network: UUID, among vms: [LimaInstance]) throws(WirelessRefusal) {
        try checkReadable(vms)
        let users = Radios(of: network, among: vms).radios.map(\.vm.name)
        guard users.isEmpty else { throw .inUse(users) }
    }
}
