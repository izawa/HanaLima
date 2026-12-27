import Foundation

/// Who is an access point, and which station is connected to it, read from the frames as they pass.
/// The guests aren't asked, and a radio can't leave without a trace here: what one sends always comes by.
struct AssociationTable: Sendable {
    struct Beacon: Equatable {
        var elements: WiFiElements
        var frequency: UInt32
        /// Whether data is encrypted, so that data that isn't belongs to the exchange of the keys.
        var isProtected: Bool
    }

    enum State: Equatable { case joining, connected, disconnected }

    struct Connection: Equatable {
        var state: State
        var accessPoint: MACBytes
        var frequency: UInt32
    }

    private enum Phase { case authenticating, associated, connected, gone }

    private struct Entry {
        var phase: Phase
        var accessPoint: MACBytes
        var frequency: UInt32
        /// When the phase began, in microseconds.
        var since: Double
    }

    /// A station that gets no answer says nothing more. By then it has given up.
    private static let joiningLimit = 10e6
    /// Beacons come ten times a second.
    private static let beaconLimit = 3e6

    private(set) var beacons: [MACBytes: Beacon] = [:]
    /// What stations said when they asked to be let in.
    private(set) var capabilities: [MACBytes: WiFiElements] = [:]
    private var lastBeacon: [MACBytes: Double] = [:]
    /// Nothing for a station that hasn't shown what it is up to since the helper started.
    private var entries: [MACBytes: Entry] = [:]
    private var changes: [Change] = []

    /// A station has got a connection, or no longer has it.
    struct Change: Equatable {
        var isConnected: Bool
        var station: MACBytes
        var accessPoint: MACBytes
        var frequency: UInt32
    }

    /// Those since the last call.
    mutating func takeChanges() -> [Change] {
        defer { changes = [] }
        return changes
    }

    private mutating func set(_ station: MACBytes, _ new: Entry?) {
        let old = entries[station].flatMap { $0.phase == .connected ? $0 : nil }, now = new.flatMap { $0.phase == .connected ? $0 : nil }
        entries[station] = new
        guard old?.accessPoint != now?.accessPoint else { return }
        for (entry, isConnected) in [(old, false), (now, true)] {
            guard let entry else { continue }
            changes.append(Change(isConnected: isConnected, station: station, accessPoint: entry.accessPoint, frequency: entry.frequency))
        }
    }

    /// Reads what `sender` announces. True when that has changed.
    mutating func learn(_ frame: WiFiFrame, from sender: MACBytes, frequency: UInt32, at now: Double) -> Bool {
        if let elements = frame.beaconElements {
            lastBeacon[sender] = now
            let beacon = Beacon(elements: elements, frequency: frequency, isProtected: frame.announcesEncryption)
            guard beacons[sender] != beacon else { return false }
            beacons[sender] = beacon
            return true
        }
        if let elements = frame.associationElements, capabilities[sender] != elements {
            capabilities[sender] = elements
            return true
        }
        return false
    }

    /// Takes note of a frame that has been sent, all its tries included.
    mutating func sent(_ frame: WiFiFrame, frequency: UInt32, acknowledged: Bool, at now: Double) {
        switch frame.event {
        case .authenticates(let station, let ap):
            // Linux gives up the connection it has without a word when it turns to another access point,
            // or to the same one after losing it.
            set(station, Entry(phase: .authenticating, accessPoint: ap, frequency: frequency, since: now))
        case .isLetIn(let station, let ap) where acknowledged:
            set(station, Entry(phase: .associated, accessPoint: ap, frequency: frequency, since: now))
        case .leaves(let station, let ap):
            for address in station.map({ [$0] }) ?? Array(entries.keys) {
                guard var entry = entries[address], entry.accessPoint == ap else { continue }
                entry.phase = .gone
                set(address, entry)
            }
        // Only now is it sure that the password was right: the keys are exchanged in plain data.
        case .data(let station, let ap, let isUp, let isProtected) where acknowledged && isNetworkData(isProtected: isProtected, of: ap):
            guard var entry = entries[station] else {
                // It connected before the helper started.
                if isUp { set(station, Entry(phase: .connected, accessPoint: ap, frequency: frequency, since: now)) }
                return
            }
            if entry.phase == .associated, entry.accessPoint == ap {
                entry.phase = .connected
                set(station, entry)
            }
        default: break
        }
    }

    /// Unlike the exchange of the keys.
    private func isNetworkData(isProtected: Bool, of ap: MACBytes) -> Bool { isProtected || beacons[ap]?.isProtected == false }

    /// Whether data that arrived belongs to the station's connection. An access point that still has
    /// an old connection may send before the new one is ready, and the station drops that.
    func isOfConnection(station: MACBytes, ap: MACBytes, isProtected: Bool) -> Bool {
        entries[station].map { $0.phase == .connected && $0.accessPoint == ap } == true && isNetworkData(isProtected: isProtected, of: ap)
    }

    mutating func forget(_ address: MACBytes) {
        for (station, entry) in entries where station == address || entry.accessPoint == address { set(station, nil) }
        beacons[address] = nil
        lastBeacon[address] = nil
        capabilities[address] = nil
    }

    /// The access points on the air now.
    func accessPoints(at now: Double) -> [MACBytes: Beacon] { beacons.filter { now - lastBeacon[$0.key]! < Self.beaconLimit } }

    func connections(at now: Double) -> [MACBytes: Connection] {
        entries.mapValues { entry in
            let state: State = switch entry.phase {
            case .authenticating, .associated: now - entry.since < Self.joiningLimit ? .joining : .disconnected
            case .connected: .connected
            case .gone: .disconnected
            }
            // An access point may have moved to another channel with its stations.
            return Connection(state: state, accessPoint: entry.accessPoint, frequency: beacons[entry.accessPoint]?.frequency ?? entry.frequency)
        }
    }
}
