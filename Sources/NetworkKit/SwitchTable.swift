import Foundation

/// The decisions of a guest-only network's switch (docs/17, docs/18), apart from its sockets,
/// DHCP and capture: which port owns which MAC, where a frame goes, and what the faults do to
/// it. netd keeps one under its switch lock; ports are named by their connection number.
public struct SwitchTable: Sendable {
    /// One frame for one port, as a fault decided.
    public struct Delivery: Equatable, Sendable {
        public var port: Int
        public var verdict: FaultTable.Verdict
    }

    /// Learned MACs per port, so a guest spraying source addresses can't grow the table forever.
    /// A full port makes room by dropping the source it heard from least recently, but never the
    /// first MAC it learned (normally the VM's own NIC, by which the app names the port) nor a MAC
    /// a fault names (a VM that bridges may have sent a client's frame before its own).
    public static let learnLimit = 32

    /// What one port learned: its first MAC while that stays on the port, then the others, the
    /// one heard from least recently first.
    private struct Learned {
        var first: UInt64?
        var others: [UInt64] = []
        var count: Int { (first == nil ? 0 : 1) + others.count }
    }

    private var owners: [UInt64: Int] = [:]
    private var learned: [Int: Learned] = [:]
    /// The first source of each port with Lima's prefix, normally the VM's own NIC. Unlike a learned
    /// one it can't be taken by sending from it on another port. Others may be of clients that the
    /// VM bridges, which move between ports: Wi-Fi stations between access points, USB devices.
    private var homes: [Int: UInt64] = [:]
    public var faults: FaultTable
    /// The mirror port (docs/17), or nil: it gets a copy of every frame and nothing else, and
    /// what it sends goes nowhere.
    public var mirror: Int?

    public init(faults: FaultTable = FaultTable()) { self.faults = faults }

    /// Notes that `mac` (a unicast source) is behind `port`: heard again, moved from another
    /// port, or new, dropping the port's least recently heard source when it is full.
    public mutating func learn(_ mac: UInt64, on port: Int) {
        guard mac & 0x0100_0000_0000 == 0 else { return }
        if homes[port] == nil, mac >> 24 == 0x525555, !isForeign(mac, on: port) { homes[port] = mac }
        if owners[mac] == port {
            guard let entry = learned[port], entry.first != mac, entry.others.last != mac else { return }
            learned[port]?.others.removeAll { $0 == mac }
            learned[port]?.others.append(mac)
            return
        }
        if let previous = owners[mac] { remove(mac, from: previous) }
        guard var entry = learned[port] else {
            learned[port] = Learned(first: mac)
            owners[mac] = port
            return
        }
        // More than one goes when faults that kept the port over the limit have ended.
        while entry.count >= Self.learnLimit, let stalest = stalest(in: entry.others) {
            owners[entry.others.remove(at: stalest)] = nil
        }
        entry.others.append(mac)
        learned[port] = entry
        owners[mac] = port
    }

    /// The index of the least recently heard source that no fault names; nil when all are named,
    /// so a port goes over the limit by at most the number of faults, until they end.
    private func stalest(in others: [UInt64]) -> Int? {
        guard !faults.isEmpty else { return others.isEmpty ? nil : 0 }
        let named = faults.targetMACs
        return others.firstIndex { !named.contains(Self.text($0)) }
    }

    /// Takes `mac` off `port` (it moved): a first MAC that leaves isn't replaced.
    private mutating func remove(_ mac: UInt64, from port: Int) {
        if learned[port]?.first == mac { learned[port]?.first = nil } else { learned[port]?.others.removeAll { $0 == mac } }
        owners[mac] = nil
    }

    /// Whether `mac` is the own one of another connected VM.
    public func isForeign(_ mac: UInt64, on port: Int) -> Bool { homes.contains { $0.key != port && $0.value == mac } }

    /// Forgets a port that disconnected; returns the MACs it had.
    @discardableResult
    public mutating func forget(_ port: Int) -> [String] {
        let macs = macs(of: port)
        owners = owners.filter { $0.value != port }
        learned[port] = nil
        homes[port] = nil
        return macs
    }

    /// The MACs learned on `port`, as text.
    public func macs(of port: Int) -> [String] {
        owners.filter { $0.value == port }.keys.sorted().map(Self.text)
    }

    /// Where a frame to `destination` from `source` goes, among the connected `ports`: the
    /// owner of a known unicast address (not back to the sender), else every other port, in
    /// order, each with its own verdict. `flooded` is true when it went to every other port.
    /// The mirror port is never one of them.
    public func deliveries(to destination: UInt64, from source: Int, ports: [Int], now: ContinuousClock.Instant) -> (deliveries: [Delivery], flooded: Bool) {
        let ports = ports.filter { $0 != mirror }
        if destination & 0x0100_0000_0000 == 0, let owner = owners[destination] {
            guard owner != source, ports.contains(owner) else { return ([], false) }
            return ([Delivery(port: owner, verdict: verdict(for: owner, now: now))], false)
        }
        return (ports.filter { $0 != source }.sorted().map { Delivery(port: $0, verdict: verdict(for: $0, now: now)) }, true)
    }

    /// The copy for the mirror port of a frame from `source` (nil: one netd made): none from the
    /// mirror itself. Faults don't delay or lose copies, but a block on the mirror port stops them.
    public func mirrorDelivery(from source: Int?, now: ContinuousClock.Instant) -> Delivery? {
        guard let mirror, mirror != source else { return nil }
        return Delivery(port: mirror, verdict: isBlocked(mirror, now: now) ? .blocked : .pass(delay: .zero))
    }

    /// The fault in force for a port: one for the whole segment, or one for a MAC it learned.
    public func fault(for port: Int, now: ContinuousClock.Instant) -> NetworkFault.Spec? {
        guard !faults.isEmpty else { return nil }
        return faults.fault(at: now) { mac in Self.value(mac).map { owners[$0] == port } ?? false }
    }

    public func verdict(for port: Int, now: ContinuousClock.Instant) -> FaultTable.Verdict {
        faults.verdict(fault(for: port, now: now))
    }

    public func isBlocked(_ port: Int, now: ContinuousClock.Instant) -> Bool {
        fault(for: port, now: now)?.block == true
    }

    /// The ports among `ports` under a block now.
    public func blocked(among ports: [Int], now: ContinuousClock.Instant) -> [Int] {
        ports.filter { isBlocked($0, now: now) }
    }

    /// A MAC address in a frame (six bytes from `offset`).
    public static func mac(_ frame: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
        (0..<6).reduce(UInt64(0)) { $0 << 8 | UInt64(frame[offset + $1]) }
    }

    static func value(_ mac: String) -> UInt64? {
        let parts = mac.split(separator: ":")
        guard parts.count == 6 else { return nil }
        var v: UInt64 = 0
        for p in parts {
            guard let b = UInt8(p, radix: 16) else { return nil }
            v = v << 8 | UInt64(b)
        }
        return v
    }

    static func text(_ v: UInt64) -> String {
        (0..<6).map { String(format: "%02x", UInt8(v >> (8 * (5 - $0)) & 0xff)) }.joined(separator: ":")
    }
}
