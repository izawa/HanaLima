import Foundation

/// How long a station's data stops when it turns to another access point: from the last data that
/// arrived by way of the old one to the first by way of the new one, each direction for itself.
/// What happens in between (looking around, passwords, keys) is up to the guests.
struct HandoverMeter: Sendable {
    struct Contact: Equatable {
        var accessPoint: MACBytes
        var nic: UUID
        var frequency: UInt32
        /// In microseconds.
        var time: Double
        var recorded: ScenarioRecord.AccessPoint { .init(nic: nic, address: accessPoint.description, frequency: frequency) }
    }

    private struct Way: Hashable { var station: MACBytes, isUp: Bool }
    private var last: [Way: Contact] = [:]

    /// Takes note of data that has arrived. Returns the last contact when that was with another access point.
    mutating func arrived(from station: MACBytes, isUp: Bool, _ contact: Contact) -> Contact? {
        let old = last.updateValue(contact, forKey: Way(station: station, isUp: isUp))
        return old?.accessPoint == contact.accessPoint ? nil : old
    }

    /// A direction without data since before that access point has nothing to measure the next move from.
    mutating func left(_ accessPoint: MACBytes, _ station: MACBytes) {
        last = last.filter { $0.key.station != station || $0.value.accessPoint == accessPoint }
    }

    mutating func forget(_ station: MACBytes) { last = last.filter { $0.key.station != station } }
}
