import Foundation

/// The air of one wireless network: takes the frames the guests' radios send, decides one at a
/// time on each frequency which arrive where, and answers each sender. It has no clock and no
/// sockets: the caller says what time it is (microseconds) and passes on what comes out.
public struct Air: Sendable {
    public typealias PortID = Int

    /// A message for a guest.
    public struct Output: Equatable, Sendable {
        public enum Kind: Sendable {
            /// The answer to a transmission. It must not be lost: the guest waits for it.
            case result
            /// A frame received. It may be dropped when the guest doesn't keep up.
            case frame
        }
        public var port: PortID
        public var kind: Kind
        public var message: [UInt8]
    }

    /// The traffic from one NIC to another on one frequency (in MHz).
    public struct Link: Hashable, Codable, Sendable {
        public var direction: LossTable.Direction
        public var frequency: UInt32
        public init(_ direction: LossTable.Direction, frequency: UInt32) { self.direction = direction; self.frequency = frequency }
    }

    /// What happened on a link, group frames left out.
    public struct LinkStatistics: Equatable, Codable, Sendable {
        public var frames: UInt64 = 0
        public var bytes: UInt64 = 0
        public var tries: UInt64 = 0
        /// Frames that stayed unacknowledged after the last try.
        public var failed: UInt64 = 0
        /// The rate of the last frame with data that arrived. Frames that manage the connection go at the lowest ones.
        public var rate: String?
        public var mbps: Double?
    }

    public struct AccessPoint: Equatable, Codable, Sendable {
        public var nic: UUID
        public var address: String
        public var frequency: UInt32
        /// The newest standard it offers.
        public var profile: PHYProfile
    }

    public struct Station: Equatable, Codable, Sendable {
        public enum State: String, Codable, Sendable { case joining, connected, disconnected }
        public var nic: UUID
        public var address: String
        public var state: State
        /// The one it is, wants to be, or was connected to.
        public var accessPoint: String
        public var frequency: UInt32
        /// Nil when it connected before the helper started: nobody has said since what it can do.
        public var profile: PHYProfile?
    }

    /// A scenario that is running, with its losses at the time asked for.
    public struct ScenarioState: Equatable, Codable, Sendable {
        public var id: UUID
        /// In seconds, as `duration`.
        public var elapsed: Double
        public var duration: Double
        public var losses: [LossTable.Change]
    }

    public struct ScenarioRunning: Error, Equatable {}

    private struct Radio: Equatable { var port: PortID; var address: MACBytes }

    private struct Port {
        let nic: UUID
        /// The guest's radios seen so far. Until one has sent something, it is the first that hwsim makes.
        var radios: [MACBytes] = [Air.firstRadio]
        /// The addresses its interfaces have used, the one used last at the end.
        var addresses: [MACBytes] = []
    }

    private struct Channel {
        var waiting: [PortID: Queue] = [:]
        /// Whose turn it is: the first with something to send goes, and moves to the end.
        var turns: [PortID] = []
        var sending: Exchange?
    }

    /// A frame on the air with all its tries, decided when it starts.
    private struct Exchange {
        /// Nil once it has disconnected.
        var sender: PortID?
        var transmission: HwsimMessage.Transmission
        var end: Double
        var acknowledged = false
        var attempts: [HwsimMessage.Attempt]
        var acknowledgementSignal: Double
        var rateIndex = 0
        var receivers: [(radio: Radio, signal: Double)] = []
    }

    private struct Path: Hashable { var from, to: MACBytes }

    static let firstRadio = MACBytes([0x42, 0, 0, 0, 0, 0])!
    /// For one guest, whose driver has at most 200 frames for each radio without an answer.
    static let queueLimit = 1024
    private static let addressLimit = 64, radioLimit = 4, linkLimit = 4096
    /// The frequencies one guest may have frames on at a time. A radio needs one, and others while it scans.
    static let frequencyLimit = 16
    /// How long a frame is tried: the lifetime 802.11 gives it (512 TU). Otherwise one guest could hold a frequency for long.
    static let frameLifetime = 512 * 1024.0
    /// An address belongs to the NIC that uses it until it has been silent for this long.
    static let addressHold = 10e6

    /// Those set by hand. A scenario covers them while it runs, and leaves them as they are.
    public private(set) var losses: LossTable
    private var scenario: ScenarioRun?
    private var record: [ScenarioRecord.Line] = []
    public private(set) var statistics: [Link: LinkStatistics] = [:]
    private var ports: [PortID: Port] = [:]
    private var owners: [MACBytes: Radio] = [:]
    /// When the owner last sent from the address.
    private var lastSent: [MACBytes: Double] = [:]
    private var channels: [UInt32: Channel] = [:]
    private var associations = AssociationTable()
    private var handovers = HandoverMeter()
    /// The rates two radios share, with the choice for the last signal. Kept until what a radio can do changes.
    private struct Choice { var all: [PHYRate], signal: Double, rates: [PHYRate] }
    private var choices: [Path: Choice] = [:]
    private var random: SplitMix64

    public init(losses: LossTable = LossTable(), seed: UInt64) {
        self.losses = losses
        random = SplitMix64(seed: seed)
    }

    // MARK: - NICs

    /// False when the NIC is already connected, as with a copy of a VM made outside HanaLima.
    public mutating func connect(_ port: PortID, nic: UUID) -> Bool {
        guard ports[port] == nil, !ports.values.contains(where: { $0.nic == nic }) else { return false }
        ports[port] = Port(nic: nic)
        return true
    }

    /// `advance` first, as for `change`.
    public mutating func disconnect(_ port: PortID, at now: Double) {
        guard let gone = ports[port] else { return }
        for address in gone.addresses where owners[address]?.port == port { forget(address, at: now) }
        ports[port] = nil
        for frequency in channels.keys {
            channels[frequency]!.waiting[port] = nil
            channels[frequency]!.turns.removeAll { $0 == port }
            // Its number may be given to another NIC before the frame on the air is over.
            if channels[frequency]!.sending?.sender == port { channels[frequency]!.sending!.sender = nil }
            channels[frequency]!.sending?.receivers.removeAll { $0.radio.port == port }
        }
    }

    /// Counts for every frame that hasn't started. `advance` first, so that those that should have
    /// started by now go with the losses there were. Not while a scenario runs.
    public mutating func change(_ changes: [LossTable.Change], at now: Double) throws {
        guard scenario(at: now) == nil else { throw ScenarioRunning() }
        try losses.apply(changes)
    }

    /// Runs the scenario from `now` on, unless one is running. `advance` first, as for `change`.
    public mutating func run(_ scenario: LossScenario, at now: Double) throws(ScenarioRunning) {
        guard self.scenario(at: now) == nil else { throw ScenarioRunning() }
        self.scenario = ScenarioRun(scenario, at: now)
        handovers = HandoverMeter()
        for (station, connection) in associations.connections(at: now).sorted(by: { $0.key.description < $1.key.description }) where connection.state == .connected {
            note(.init(isConnected: true, station: station, accessPoint: connection.accessPoint, frequency: connection.frequency), at: now, wasBefore: true)
        }
    }

    /// `advance` first, as for `change`.
    public mutating func stopScenario(at now: Double) {
        scenario?.stop(at: now)
        noteEnd(at: now)
    }

    public func scenario(at now: Double) -> ScenarioState? { scenario?.state(at: now) }

    /// When the scenario started last is over, or was.
    public var scenarioEnd: Double? { scenario?.end }

    // MARK: - The record of a run

    /// What there is to write since the last call.
    public mutating func takeRecord() -> [ScenarioRecord.Line] {
        defer { if !record.isEmpty { record = [] } }
        return record
    }

    private mutating func note(_ change: AssociationTable.Change, at time: Double, wasBefore: Bool = false) {
        guard let scenario, scenario.isRunning(at: time), let station = nic(of: change.station), let ap = nic(of: change.accessPoint) else { return }
        record.append(.init(connection: .init(
            time: wasBefore ? 0 : max(scenario.elapsed(at: time), 0.001), isConnected: change.isConnected, station: station, stationAddress: change.station.description,
            accessPoint: ap, accessPointAddress: change.accessPoint.description, frequency: change.frequency,
            signal: (signal(from: ap, to: station, frequency: change.frequency, at: time) * 10).rounded() / 10)))
    }

    private mutating func noteChanges(at time: Double) {
        for change in associations.takeChanges() {
            if !change.isConnected { handovers.left(change.accessPoint, change.station) }
            note(change, at: time)
        }
    }

    private mutating func noteHandover(_ frame: WiFiFrame, frequency: UInt32, at time: Double) {
        guard let scenario, scenario.isRunning(at: time), case .data(let address, let ap, let isUp, let isProtected) = frame.event,
              associations.isOfConnection(station: address, ap: ap, isProtected: isProtected), let station = nic(of: address), let nic = nic(of: ap) else { return }
        let new = HandoverMeter.Contact(accessPoint: ap, nic: nic, frequency: frequency, time: time)
        guard let old = handovers.arrived(from: address, isUp: isUp, new) else { return }
        record.append(.init(handover: .init(time: scenario.elapsed(at: time), isUp: isUp, station: station, stationAddress: address.description,
                                            from: old.recorded, to: new.recorded, gap: ((time - old.time) / 1e3).rounded() / 1e3)))
    }

    private mutating func noteEnd(at now: Double) {
        guard let run = scenario, !run.isRecorded, now >= run.end else { return }
        scenario!.isRecorded = true
        record.append(.init(end: .init(time: run.elapsed(at: run.end), wasStopped: run.wasStopped)))
    }

    private func nic(of address: MACBytes) -> UUID? { owners[address].flatMap { ports[$0.port]?.nic } }

    // MARK: -

    /// The signal on a way for a frame that starts at `time`. Whatever makes it change belongs here.
    private func signal(from: UUID, to: UUID, frequency: UInt32, at time: Double) -> Double {
        RadioModel.signal(loss: scenario?.loss(.init(from: from, to: to), at: time) ?? losses[from, to], frequency: frequency)
    }

    /// The addresses each connected NIC has used.
    public var addresses: [UUID: [MACBytes]] {
        Dictionary(uniqueKeysWithValues: ports.values.map { ($0.nic, $0.addresses) })
    }

    /// The access points on the air, by frequency.
    public func accessPoints(at now: Double) -> [AccessPoint] {
        associations.accessPoints(at: now).compactMap { address, beacon in
            guard let nic = nic(of: address), let band = WiFiBand(frequency: beacon.frequency) else { return nil }
            return AccessPoint(nic: nic, address: address.description, frequency: beacon.frequency,
                               profile: PHYProfile(station: beacon.elements, ap: beacon.elements, band: band))
        }.sorted { ($0.frequency, $0.address) < ($1.frequency, $1.address) }
    }

    /// The radios that have tried to connect to an access point.
    public func stations(at now: Double) -> [Station] {
        associations.connections(at: now).compactMap { address, connection in
            guard let nic = nic(of: address) else { return nil }
            let state: Station.State = switch connection.state { case .joining: .joining; case .connected: .connected; case .disconnected: .disconnected }
            var profile: PHYProfile?
            if let own = associations.capabilities[address], let beacon = associations.beacons[connection.accessPoint], let band = WiFiBand(frequency: beacon.frequency) {
                profile = PHYProfile(station: own, ap: beacon.elements, band: band)
            }
            return Station(nic: nic, address: address.description, state: state, accessPoint: connection.accessPoint.description,
                           frequency: connection.frequency, profile: profile)
        }.sorted { $0.address < $1.address }
    }

    // MARK: - Frames

    /// When `advance` has something to do next.
    public var nextDue: Double? { channels.values.compactMap(\.sending?.end).min() }

    /// Takes a frame from a guest. It is answered now or by a later `advance`. Also finishes what
    /// is over by `now`, so that nothing starts before it was sent.
    public mutating func submit(_ transmission: HwsimMessage.Transmission, from port: PortID, now: Double) -> [Output] {
        let out = advance(to: now)
        guard ports[port] != nil else { return out }
        let frequency = transmission.frequency
        guard WiFiBand(frequency: frequency) != nil, hasRoom(for: port, on: frequency) else {
            return out + [answer(transmission, to: port, acknowledged: false, attempts: transmission.attempts, signal: RadioModel.noise)]
        }
        learn(transmission, from: port, at: now)
        var channel = channels.removeValue(forKey: frequency) ?? Channel()
        if channel.waiting[port] == nil { channel.turns.append(port) }
        channel.waiting[port, default: Queue()].append(transmission)
        let isIdle = channel.sending == nil
        channels[frequency] = channel
        if isIdle { startNext(on: frequency, at: now) }
        return out
    }

    private func hasRoom(for port: PortID, on frequency: UInt32) -> Bool {
        var frames = 0, others = 0
        for (f, channel) in channels {
            let waiting = channel.waiting[port]?.count ?? 0
            frames += waiting
            if f != frequency, waiting > 0 || channel.sending?.sender == port { others += 1 }
        }
        return frames < Self.queueLimit && others < Self.frequencyLimit
    }

    /// Finishes what is over by `now`, in the order in which it ends, and starts what waited for it.
    public mutating func advance(to now: Double) -> [Output] {
        var out: [Output] = []
        while let (frequency, done) = channels.compactMap({ f, c in c.sending.map { (f, $0) } }).min(by: { ($0.1.end, $0.0) < ($1.1.end, $1.0) }),
              done.end <= now {
            channels[frequency]!.sending = nil
            out += outputs(of: done)
            startNext(on: frequency, at: done.end)
        }
        noteEnd(at: now)
        return out
    }

    private mutating func startNext(on frequency: UInt32, at time: Double) {
        guard var channel = channels.removeValue(forKey: frequency) else { return }
        if let turn = channel.turns.firstIndex(where: { channel.waiting[$0]?.isEmpty == false }) {
            let port = channel.turns.remove(at: turn)
            channel.turns.append(port)
            channel.sending = exchange(channel.waiting[port]!.removeFirst(), from: port, at: time)
            channels[frequency] = channel
        }
        // Otherwise nothing is on the air or waits there, and the frequency is forgotten.
    }

    private mutating func outputs(of done: Exchange) -> [Output] {
        var out: [Output] = []
        if let sender = done.sender {
            let frame = WiFiFrame(bytes: done.transmission.frame)
            // Not of an address that has been forgotten since: nothing would clear it away again.
            // Nor of a receiver that got it and has been forgotten.
            if let address = frame.transmitter, owners[address]?.port == sender, !done.acknowledged || owners[frame.receiver] != nil {
                associations.sent(frame, frequency: done.transmission.frequency, acknowledged: done.acknowledged, at: done.end)
                noteChanges(at: done.end)
                if done.acknowledged { noteHandover(frame, frequency: done.transmission.frequency, at: done.end) }
            }
            out.append(answer(done.transmission, to: sender, acknowledged: done.acknowledged, attempts: done.attempts, signal: done.acknowledgementSignal))
        }
        for (radio, signal) in done.receivers {
            out.append(Output(port: radio.port, kind: .frame,
                              message: HwsimMessage.delivery(done.transmission.frame, to: radio.address, rateIndex: done.rateIndex,
                                                             signal: Int(signal.rounded()), frequency: done.transmission.frequency)))
        }
        return out
    }

    private func answer(_ t: HwsimMessage.Transmission, to port: PortID, acknowledged: Bool, attempts: [HwsimMessage.Attempt], signal: Double) -> Output {
        Output(port: port, kind: .result, message: HwsimMessage.result(of: t, acknowledged: acknowledged, attempts: attempts, signal: Int(signal.rounded())))
    }

    // MARK: - One frame

    private mutating func exchange(_ t: HwsimMessage.Transmission, from port: PortID, at start: Double) -> Exchange {
        let frame = WiFiFrame(bytes: t.frame), band = WiFiBand(frequency: t.frequency)!, nic = ports[port]!.nic
        if frame.receiver.isGroup { return broadcast(t, from: port, nic: nic, band: band, at: start) }

        var out = Exchange(sender: port, transmission: t, end: start, attempts: [], acknowledgementSignal: RadioModel.noise)
        let target = owners[frame.receiver].flatMap { $0.port == port ? nil : $0 }.flatMap {
            // An AP stays on its channel. A station may be on any while it looks for one, and its guest sorts that out.
            associations.beacons[frame.receiver].map { $0.frequency == t.frequency } ?? true ? $0 : nil
        }
        let direction = target.map { LossTable.Direction(from: nic, to: ports[$0.port]!.nic) }
        let there = direction.map { signal(from: $0.from, to: $0.to, frequency: t.frequency, at: start) } ?? -.infinity
        let back = direction.map { signal(from: $0.to, to: $0.from, frequency: t.frequency, at: start) } ?? -.infinity
        let guestRates = band.guestRates

        // `heard` is the place in the band's list that the receiver is told: the last for newer rates.
        var plan: [(rate: PHYRate, tries: Int, heard: Int, isGuests: Bool)] = []
        switch target == nil ? .guest : airChoice(for: frame, band: band, signal: there) {
        case .rates(let rates): plan = rates.map { ($0, RadioModel.triesForEachChoice, guestRates.count - 1, false) }
        case .slowest: plan = [(guestRates[0], RadioModel.triesForEachChoice, 0, false)]
        case .guest:
            for attempt in t.attempts {
                guard attempt.index >= 0 else { break }
                let index = min(attempt.index, guestRates.count - 1)
                plan.append((guestRates[index], max(attempt.count, 1), index, true))
            }
        }
        var tries = 0, delivered = false, used: PHYRate?
        // Without an acknowledgement to wait for, a frame is sent once.
        let limit = t.wantsAck ? Int.max : 1
        for step in plan where !out.acknowledged && tries < limit && out.end - start < Self.frameLifetime {
            var here = 0
            while here < min(step.tries, limit), !out.acknowledged, out.end - start < Self.frameLifetime {
                here += 1
                out.end += step.rate.airtime(bytes: t.frame.count)
                guard draw(RadioModel.chance(signal: there, step.rate, bytes: t.frame.count)) else { continue }
                if !delivered, let target {
                    // Once: a repeat of a frame that did arrive is the same frame.
                    out.receivers = [(target, there)]
                    out.rateIndex = step.heard
                    delivered = true
                }
                out.acknowledged = t.wantsAck && draw(RadioModel.chance(signal: back, guestRates[0], bytes: 14))
            }
            tries += here
            used = step.rate
            if step.isGuests { out.attempts.append(.init(index: t.attempts[out.attempts.count].index, count: here)) }
        }
        if out.attempts.isEmpty {
            // hwsim can't pass the air's rate on. The guest hears its own first one, with the real number of tries.
            out.attempts = [.init(index: t.attempts.first?.index ?? 0, count: tries)]
        }
        if let direction {
            out.acknowledgementSignal = back
            let link = Link(direction, frequency: t.frequency)
            var s = statistics[link] ?? LinkStatistics()
            s.frames += 1
            s.tries += UInt64(tries)
            if t.wantsAck ? out.acknowledged : delivered {
                s.bytes += UInt64(t.frame.count)
                if frame.hasData { s.rate = used?.name; s.mbps = used?.mbps }
            } else {
                s.failed += 1
            }
            // A guest may name any frequency.
            if s.frames > 1 || statistics.count < Self.linkLimit { statistics[link] = s }
        }
        return out
    }

    /// A frame for all, which nobody acknowledges: sent once, and each NIC gets it or not.
    private mutating func broadcast(_ t: HwsimMessage.Transmission, from port: PortID, nic: UUID, band: WiFiBand, at start: Double) -> Exchange {
        let rates = band.guestRates, index = min(max(t.attempts.first?.index ?? 0, 0), rates.count - 1)
        var out = Exchange(sender: port, transmission: t, end: start + rates[index].airtime(bytes: t.frame.count),
                           attempts: [.init(index: index, count: 1)], acknowledgementSignal: RadioModel.noise, rateIndex: index)
        // Sorted, so that the same seed gives the same draws.
        for (id, other) in ports.sorted(by: { $0.key < $1.key }) where id != port {
            let signal = signal(from: nic, to: other.nic, frequency: t.frequency, at: start)
            guard draw(RadioModel.chance(signal: signal, rates[index], bytes: t.frame.count)) else { continue }
            out.receivers += other.radios.map { (Radio(port: id, address: $0), signal) }
        }
        return out
    }

    private enum RateChoice { case guest, slowest, rates([PHYRate]) }

    /// The air chooses for data between an AP and a station that share 802.11n or newer. Linux
    /// doesn't learn from the answers there: hwsim can't mark them as aggregated (docs/35).
    private mutating func airChoice(for frame: WiFiFrame, band: WiFiBand, signal: Double) -> RateChoice {
        guard frame.isQoSData, let sender = frame.transmitter else { return .guest }
        let ap: MACBytes, station: MACBytes
        switch frame.bytes[1] & 3 {
        case 1: (ap, station) = (frame.receiver, sender)
        case 2: (ap, station) = (sender, frame.receiver)
        default: return .guest
        }
        // Without a beacon there is no telling what the guest's number means.
        guard let beacon = associations.beacons[ap] else { return .slowest }
        let path = Path(from: sender, to: frame.receiver)
        if choices[path] == nil {
            // A station whose association wasn't heard (the helper has restarted since) counts as able to do what the AP can.
            let other = associations.capabilities[station] ?? beacon.elements, isUp = sender == station
            choices[path] = Choice(all: PHYGeneration.rates(from: isUp ? other : beacon.elements, to: isUp ? beacon.elements : other, ap: beacon.elements, band: band),
                                   signal: .nan, rates: [])
        }
        // In steps of 0.1 dB: in a scenario the signal is another for every frame.
        let signal = (signal * 10).rounded() / 10
        if choices[path]!.signal != signal {
            choices[path]!.signal = signal
            choices[path]!.rates = RadioModel.choice(from: choices[path]!.all, signal: signal)
        }
        let rates = choices[path]!.rates
        return rates.isEmpty ? .guest : .rates(rates)
    }

    private mutating func draw(_ chance: Double) -> Bool { Double.random(in: 0..<1, using: &random) < chance }

    // MARK: - What the frames say

    private mutating func learn(_ t: HwsimMessage.Transmission, from port: PortID, at now: Double) {
        if !ports[port]!.radios.contains(t.radio), ports[port]!.radios.count < Self.radioLimit { ports[port]!.radios.append(t.radio) }
        let frame = WiFiFrame(bytes: t.frame)
        guard let sender = frame.transmitter, !sender.isGroup else { return }
        let radio = Radio(port: port, address: t.radio)
        // As on real air, a frame that only claims the address doesn't take the owner's traffic away.
        if let owner = owners[sender], owner.port != port, now - lastSent[sender, default: 0] < Self.addressHold { return }
        lastSent[sender] = now
        if owners[sender] != radio {
            owners[sender] = radio
            choices = [:]
        }
        if ports[port]!.addresses.last != sender {
            ports[port]!.addresses.removeAll { $0 == sender }
            ports[port]!.addresses.append(sender)
            // A guest may change its address for every scan: forget the one unused for longest.
            if ports[port]!.addresses.count > Self.addressLimit {
                let oldest = ports[port]!.addresses.removeFirst()
                if owners[oldest]?.port == port { forget(oldest, at: now) }
            }
        }
        if associations.learn(frame, from: sender, frequency: t.frequency, at: now) { choices = [:] }
    }

    private mutating func forget(_ address: MACBytes, at now: Double) {
        associations.forget(address)
        handovers.forget(address)
        noteChanges(at: now)
        owners[address] = nil
        lastSent[address] = nil
        choices = choices.filter { $0.key.from != address && $0.key.to != address }
    }
}

/// First in, first out, without moving the rest at each step.
private struct Queue: Sendable {
    private var items: [HwsimMessage.Transmission?] = []
    private var head = 0
    var count: Int { items.count - head }
    var isEmpty: Bool { count == 0 }
    mutating func append(_ item: HwsimMessage.Transmission) { items.append(item) }
    mutating func removeFirst() -> HwsimMessage.Transmission {
        defer {
            head += 1
            if head == items.count || head >= 256 { items.removeFirst(head); head = 0 }
        }
        // Not kept until the array moves on: many frames of a guest would add up.
        return items[head].take()!
    }
}
