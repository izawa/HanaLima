import Foundation
import LimaKit
import NetworkKit

/// What to show of a network: who is connected, and the losses now and as saved.
public struct WirelessBoard: Sendable {
    public struct VM: Sendable, Identifiable {
        public enum State: Sendable, Equatable {
            case connected
            /// Runs, but without its radio: an older driver, or the helper has just started again.
            case noRadio
            /// Runs, but the helper hasn't said.
            case unknown
            case notRunning(InstanceStatus)
        }
        public var id: String { name }
        public var name: String
        public var nic: UUID
        public var state: State
        /// Of the interface that sent last.
        public var address: String?
    }

    /// One band of a VM that is an access point.
    public struct AccessPoint: Sendable, Identifiable {
        public var id: String { address }
        public var address: String
        public var nic: UUID
        /// Nil when no VM, or more than one, has its NIC.
        public var name: String?
        public var channel: Channel
    }

    /// A radio that has tried to connect to an access point.
    public struct Client: Sendable, Identifiable {
        public var id: String { address }
        public var address: String
        public var nic: UUID
        public var name: String?
        public var state: Air.Station.State
        /// The address of the access point.
        public var accessPoint: String
        public var channel: Channel
    }

    public struct Channel: Sendable, Equatable {
        /// In MHz.
        public var frequency: UInt32
        /// Nil when it connected before the helper started.
        public var profile: PHYProfile?
    }

    public struct Link: Sendable, Identifiable {
        public var id: LossTable.Direction { direction }
        public var direction: LossTable.Direction
        public var from: String
        public var to: String
        public var loss: Double
        /// Whether the loss, but for a scenario's, is also the one that the network starts with.
        public var isSaved: Bool
        /// One for each frequency used, the lowest first.
        public var traffic: [Traffic]

        public func signal(at frequency: UInt32) -> Double { RadioModel.signal(loss: loss, frequency: frequency) }
    }

    public struct Traffic: Sendable, Identifiable {
        public var id: UInt32 { frequency }
        /// In MHz.
        public var frequency: UInt32
        public var statistics: Air.LinkStatistics
        public var retries: UInt64 { statistics.tries > statistics.frames ? statistics.tries - statistics.frames : 0 }
    }

    /// A VM and the access point: what a slider changes.
    public struct Station: Sendable, Identifiable {
        public var id: String { name }
        public var name: String { up.from }
        public var up: Link
        public var down: Link
    }

    public var defaultLoss: Double
    public var accessPoints: [AccessPoint]
    public var clients: [Client]
    public var vms: [VM]
    /// The VMs that share their NIC with another: copies made with `limactl clone`.
    public let copies: [String]
    /// Every direction between two of the VMs, but for `copies`.
    public var links: [Link]
    /// While it runs, the losses are those of that moment.
    public var scenario: Air.ScenarioState?

    private let losses: LossTable

    /// Without `now`, the helper's answer, as saved. `asked` are changes that it hasn't answered yet.
    public init(_ network: WirelessNetwork, _ radios: Radios, now: WirelessControl.Response?, asked: [LossTable.Change] = []) throws {
        let saved = try network.lossTable()
        var losses = saved
        if let now {
            losses = try LossTable(defaultLoss: now.defaultLoss)
            try losses.apply(now.losses)
        }
        try losses.apply(asked)
        let base = losses
        scenario = now?.scenario
        try losses.apply(scenario?.losses ?? [])
        defaultLoss = losses.defaultLoss
        self.losses = losses
        let connected = Dictionary((now?.connected ?? []).map { ($0.id, $0.addresses) }) { a, _ in a }
        let traffic = Dictionary(grouping: now?.links ?? [], by: \.link.direction)
            .mapValues { $0.map { Traffic(frequency: $0.link.frequency, statistics: $0.statistics) }.sorted { $0.frequency < $1.frequency } }
        // A stopped copy with the same NIC isn't the one on the air.
        let running = Dictionary(grouping: radios.radios.filter(\.vm.isRunning), by: \.nic).mapValues { $0.map(\.vm.name) }
        func name(_ nic: UUID) -> String? { running[nic].flatMap { $0.count == 1 ? $0[0] : nil } }
        accessPoints = (now?.accessPoints ?? []).map {
            AccessPoint(address: $0.address, nic: $0.nic, name: name($0.nic), channel: Channel(frequency: $0.frequency, profile: $0.profile))
        }.sorted { ($0.name ?? "", $0.channel.frequency) < ($1.name ?? "", $1.channel.frequency) }
        clients = (now?.stations ?? []).map {
            Client(address: $0.address, nic: $0.nic, name: name($0.nic), state: $0.state, accessPoint: $0.accessPoint, channel: Channel(frequency: $0.frequency, profile: $0.profile))
        }.sorted { ($0.name ?? "", $0.address) < ($1.name ?? "", $1.address) }
        vms = radios.radios.map { radio in
            guard radio.vm.isRunning else { return VM(name: radio.vm.name, nic: radio.nic, state: .notRunning(radio.vm.status)) }
            guard now != nil else { return VM(name: radio.vm.name, nic: radio.nic, state: .unknown) }
            let addresses = connected[radio.nic]
            return VM(name: radio.vm.name, nic: radio.nic, state: addresses == nil ? .noRadio : .connected, address: addresses?.last)
        }
        let count = Dictionary(grouping: vms, by: \.nic).mapValues(\.count)
        copies = vms.filter { count[$0.nic]! > 1 }.map(\.name)
        links = []
        let distinct = vms.filter { count[$0.nic] == 1 }
        for from in distinct {
            for to in distinct where to.name != from.name {
                let direction = LossTable.Direction(from: from.nic, to: to.nic), loss = losses[from.nic, to.nic]
                links.append(Link(direction: direction, from: from.name, to: to.name, loss: loss,
                                  isSaved: base[from.nic, to.nic] == saved[from.nic, to.nic], traffic: traffic[direction] ?? []))
            }
        }
    }

    // MARK: - As the access points see it

    public func clients(of accessPoint: AccessPoint) -> [Client] { clients.filter { $0.state == .connected && $0.accessPoint == accessPoint.address } }

    /// The VMs that are neither an access point nor connected to one that is on the air.
    public var idle: [VM] {
        let busy = Set(accessPoints.map(\.nic) + accessPoints.flatMap(clients(of:)).map(\.nic))
        return vms.filter { !busy.contains($0.nic) || $0.state != .connected }
    }

    // MARK: - As one VM sees it

    /// An access point whose signal reaches the VM.
    public struct Reception: Sendable, Identifiable {
        public var id: String { accessPoint.address }
        public var accessPoint: AccessPoint
        /// In dBm.
        public var signal: Double
    }

    /// The strongest first.
    public func receptions(of nic: UUID) -> [Reception] {
        // Not from `links`, which leave out a VM as soon as it has a copy.
        accessPoints.compactMap { ap in
            let signal = RadioModel.signal(loss: losses[ap.nic, nic], frequency: ap.channel.frequency)
            guard ap.nic != nic, RadioModel.isAudible(signal: signal, frequency: ap.channel.frequency) else { return nil }
            return Reception(accessPoint: ap, signal: signal)
        }.sorted { $0.signal > $1.signal }
    }

    public var isSaved: Bool { links.allSatisfy(\.isSaved) }

    /// Without the other access points on the air.
    public func stations(of accessPoint: UUID?) -> [Station] {
        let others = Set(accessPoints.map(\.nic))
        return vms.compactMap { vm in
            guard !others.contains(vm.nic), let up = links.first(where: { $0.direction.from == vm.nic && $0.direction.to == accessPoint }),
                  let down = links.first(where: { $0.direction == up.direction.reversed }) else { return nil }
            return Station(up: up, down: down)
        }
    }
}
