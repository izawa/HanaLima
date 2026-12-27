import Foundation
import LimaKit
import NetworkKit

struct Refusal: Error, LocalizedError, Equatable {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// `vmOpts.hanalima.wireless`.
struct RadioSetting: Equatable {
    var network: UUID
    var nic: UUID

    init?(_ value: JSONValue?) {
        guard let network = value?["network"]?.stringValue.flatMap(UUID.init(uuidString:)),
              let nic = value?["nic"]?.stringValue.flatMap(UUID.init(uuidString:)) else { return nil }
        self.network = network; self.nic = nic
    }

    /// A NIC of its own for a VM.
    static func new(in network: UUID) -> JSONValue {
        .object(["network": .string(network.uuidString.lowercased()), "nic": .string(UUID().uuidString.lowercased()),
                 "mac": .string(MACBytes.randomRadio().description)])
    }
}

extension LimaInstance {
    var wirelessOption: JSONValue? {
        let value = config?["vmOpts"]?["hanalima"]?["wireless"]
        return value == .null ? nil : value
    }

    /// Why the VM's radio can't be added or removed now.
    func checkEditable() throws(Refusal) {
        guard usesHanaLimaDriver else { throw Refusal("\(name) doesn't use HanaLima's driver (vmType: hanalima)") }
        guard isLinuxGuest else { throw Refusal("\(name) isn't a Linux VM") }
        guard status == .stopped else { throw Refusal("\(name) must be stopped first (it is \(status.rawValue))") }
        guard !SavedState.exists(instanceDir: instanceDir) else { throw Refusal("\(name) is hibernated; start it and shut it down first") }
    }
}

/// The VMs that have a radio in one network.
struct Radios {
    struct Radio { var vm: LimaInstance; var nic: UUID }
    let radios: [Radio]

    init(of network: UUID, among vms: [LimaInstance]) {
        radios = vms.compactMap { vm in
            RadioSetting(vm.wirelessOption).flatMap { $0.network == network ? Radio(vm: vm, nic: $0.nic) : nil }
        }.sorted { $0.vm.name < $1.vm.name }
    }

    /// The NIC of a VM, unless a copy of the VM has the same.
    func nic(of vm: String) throws(Refusal) -> UUID {
        guard let radio = radios.first(where: { $0.vm.name == vm }) else { throw Refusal("\(vm) isn't attached to this network") }
        if let other = radios.first(where: { $0.nic == radio.nic && $0.vm.name != vm }) {
            throw Refusal("\(vm) and \(other.vm.name) have the same wireless NIC (one is a copy); detach and attach one of them")
        }
        return radio.nic
    }

    func changes(from: String, to: String, dB: Double?, oneWay: Bool) throws(Refusal) -> [LossTable.Change] {
        guard from != to else { throw Refusal("the two VMs must differ") }
        if let dB, !LossTable.range.contains(dB) {
            throw Refusal("a loss must be from \(Int(LossTable.range.lowerBound)) to \(Int(LossTable.range.upperBound)) dB")
        }
        let there = LossTable.Direction(from: try nic(of: from), to: try nic(of: to))
        return (oneWay ? [there] : [there, there.reversed]).map { .init($0, dB: dB) }
    }

    /// Of `losses`, those between VMs that are still attached.
    func current(_ losses: [LossTable.Change]) -> [LossTable.Change] {
        let nics = Set(radios.map(\.nic))
        return losses.filter { nics.contains($0.direction.from) && nics.contains($0.direction.to) }
            .sorted { ($0.direction.from.uuidString, $0.direction.to.uuidString) < ($1.direction.from.uuidString, $1.direction.to.uuidString) }
    }

    /// A VM whose settings can't be read may have a radio in any network.
    static func checkReadable(_ vms: [LimaInstance]) throws(Refusal) {
        if let vm = vms.first(where: { $0.config?.objectValue == nil }) { throw Refusal("can't read the settings of \(vm.name), which may use this network") }
    }

    /// Deleting is refused as long as a VM would lose its network, or might.
    static func checkUnused(_ network: UUID, among vms: [LimaInstance]) throws(Refusal) {
        try checkReadable(vms)
        let users = Radios(of: network, among: vms).radios.map(\.vm.name)
        guard users.isEmpty else { throw Refusal("still used by \(users.joined(separator: ", ")); detach first") }
    }

    /// The state of the network for a person to read.
    func report(_ network: WirelessNetwork, _ now: WirelessControl.Response) throws -> String {
        let saved = try network.lossTable()
        var running = try LossTable(defaultLoss: now.defaultLoss)
        try running.apply(now.losses)
        let connected = Dictionary(now.connected.map { ($0.id, $0.addresses) }) { a, _ in a }
        let statistics = Dictionary(now.links.map { ($0.direction, $0.statistics) }) { a, _ in a }
        var out = "\(network.name)  \(network.id.uuidString.lowercased())\ndefault loss \(Self.decimal(now.defaultLoss)) dB\n\n"

        var absent = false
        out += Self.table([["VM", "STATE", "ADDRESS"]] + radios.map { radio in
            let addresses = connected[radio.nic]
            let state: String
            switch (radio.vm.status, addresses) {
            case (.running, nil): state = "no radio"; absent = true
            case (.running, _): state = "connected"
            default: state = radio.vm.status.rawValue.lowercased()
            }
            return [radio.vm.name, state, radio.vm.isRunning ? addresses?.last ?? "-" : "-"]
        })
        if absent { out += "no radio: the VM runs without one. Its driver may be older than this command; start it with the driver in the same app.\n" }

        var unsaved = false
        var rows: [[String]] = []
        for from in radios {
            for to in radios where to.nic != from.nic {
                let loss = running[from.nic, to.nic], differs = loss != saved[from.nic, to.nic]
                if differs { unsaved = true }
                var row = [from.vm.name, to.vm.name, Self.decimal(loss) + (differs ? "*" : ""), Self.decimal(RadioModel.signal(loss: loss))]
                if let s = statistics[.init(from: from.nic, to: to.nic)] {
                    row += [s.rate ?? "-", s.mbps.map(Self.decimal) ?? "-", "\(s.frames)", "\(s.tries > s.frames ? s.tries - s.frames : 0)", "\(s.failed)"]
                } else {
                    row += Array(repeating: "-", count: 5)
                }
                rows.append(row)
            }
        }
        if !rows.isEmpty {
            out += "\n" + Self.table([["FROM", "TO", "LOSS dB", "SIGNAL dBm", "LAST RATE", "RATE Mbit/s", "FRAMES", "RETRIES", "FAILED"]] + rows)
            out += "The rate is what the radio sends at; an application gets less.\n"
        }
        if unsaved { out += "* not saved: it goes back when the network's helper ends (\"save\" keeps it)\n" }
        return out
    }

    static func decimal(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    static func table(_ rows: [[String]]) -> String {
        let widths = rows[0].indices.map { column in rows.map { $0[column].count }.max()! }
        return rows.map { row in
            var line = zip(row, widths).map { $0 + String(repeating: " ", count: $1 - $0.count) }.joined(separator: "  ")
            while line.last == " " { line.removeLast() }
            return line + "\n"
        }.joined()
    }
}
