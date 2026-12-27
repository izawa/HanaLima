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
        public var roles: [Role] = []
    }

    /// What one of a VM's radios does on the network.
    public enum Role: Sendable, Equatable {
        case accessPoint(Channel)
        case joining(accessPoint: String?)
        case connected(accessPoint: String?, Channel)
        case disconnected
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
        /// Whether the loss is also the one that the network starts with.
        public var isSaved: Bool
        /// One for each frequency used, the lowest first.
        public var traffic: [Traffic]

        public var signal: Double { RadioModel.signal(loss: loss) }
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
    public var vms: [VM]
    /// The VMs that share their NIC with another: copies made with `limactl clone`.
    public let copies: [String]
    /// Every direction between two of the VMs, but for `copies`.
    public var links: [Link]

    /// Without `now`, the helper's answer, as saved. `asked` are changes that it hasn't answered yet.
    public init(_ network: WirelessNetwork, _ radios: Radios, now: WirelessControl.Response?, asked: [LossTable.Change] = []) throws {
        let saved = try network.lossTable()
        var losses = saved
        if let now {
            losses = try LossTable(defaultLoss: now.defaultLoss)
            try losses.apply(now.losses)
        }
        try losses.apply(asked)
        defaultLoss = losses.defaultLoss
        let connected = Dictionary((now?.connected ?? []).map { ($0.id, $0.addresses) }) { a, _ in a }
        let traffic = Dictionary(grouping: now?.links ?? [], by: \.link.direction)
            .mapValues { $0.map { Traffic(frequency: $0.link.frequency, statistics: $0.statistics) }.sorted { $0.frequency < $1.frequency } }
        // A stopped copy with the same NIC isn't the one on the air.
        let running = Dictionary(grouping: radios.radios.filter(\.vm.isRunning), by: \.nic).mapValues { $0.map(\.vm.name) }
        var roles: [UUID: [Role]] = [:]
        for ap in now?.accessPoints ?? [] { roles[ap.nic, default: []].append(.accessPoint(Channel(frequency: ap.frequency, profile: ap.profile))) }
        for station in now?.stations ?? [] {
            let name = station.accessPoint.flatMap { running[$0] }.flatMap { $0.count == 1 ? $0[0] : nil }
            let role: Role = switch station.state {
            case .joining: .joining(accessPoint: name)
            case .connected: .connected(accessPoint: name, Channel(frequency: station.frequency, profile: station.profile))
            case .disconnected: .disconnected
            }
            roles[station.nic, default: []].append(role)
        }
        vms = radios.radios.map { radio in
            guard radio.vm.isRunning else { return VM(name: radio.vm.name, nic: radio.nic, state: .notRunning(radio.vm.status)) }
            guard now != nil else { return VM(name: radio.vm.name, nic: radio.nic, state: .unknown) }
            let addresses = connected[radio.nic]
            return VM(name: radio.vm.name, nic: radio.nic, state: addresses == nil ? .noRadio : .connected, address: addresses?.last, roles: roles[radio.nic] ?? [])
        }
        let count = Dictionary(grouping: vms, by: \.nic).mapValues(\.count)
        copies = vms.filter { count[$0.nic]! > 1 }.map(\.name)
        links = []
        let distinct = vms.filter { count[$0.nic] == 1 }
        for from in distinct {
            for to in distinct where to.name != from.name {
                let direction = LossTable.Direction(from: from.nic, to: to.nic), loss = losses[from.nic, to.nic]
                links.append(Link(direction: direction, from: from.name, to: to.name, loss: loss,
                                  isSaved: loss == saved[from.nic, to.nic], traffic: traffic[direction] ?? []))
            }
        }
    }

    public var isSaved: Bool { links.allSatisfy(\.isSaved) }

    public func stations(of accessPoint: UUID?) -> [Station] {
        vms.compactMap { vm in
            guard let up = links.first(where: { $0.direction.from == vm.nic && $0.direction.to == accessPoint }),
                  let down = links.first(where: { $0.direction == up.direction.reversed }) else { return nil }
            return Station(up: up, down: down)
        }
    }
}
