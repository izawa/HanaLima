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
            entries[station] = Entry(phase: .authenticating, accessPoint: ap, frequency: frequency, since: now)
        case .isLetIn(let station, let ap) where acknowledged:
            entries[station] = Entry(phase: .associated, accessPoint: ap, frequency: frequency, since: now)
        case .leaves(let station, let ap):
            for address in station.map({ [$0] }) ?? Array(entries.keys) where entries[address]?.accessPoint == ap { entries[address]!.phase = .gone }
        // Only now is it sure that the password was right: the keys are exchanged in plain data.
        case .data(let station, let ap, let isUp, let isProtected) where acknowledged && (isProtected || beacons[ap]?.isProtected == false):
            guard let entry = entries[station] else {
                // It connected before the helper started.
                if isUp { entries[station] = Entry(phase: .connected, accessPoint: ap, frequency: frequency, since: now) }
                return
            }
            if entry.phase == .associated, entry.accessPoint == ap { entries[station]!.phase = .connected }
        default: break
        }
    }

    mutating func forget(_ address: MACBytes) {
        beacons[address] = nil
        lastBeacon[address] = nil
        capabilities[address] = nil
        entries[address] = nil
        entries = entries.filter { $0.value.accessPoint != address }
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
