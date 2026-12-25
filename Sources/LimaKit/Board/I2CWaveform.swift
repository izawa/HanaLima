/// What an I2C transfer would look like on the wires of a real bus: computed from its bytes, not
/// measured (docs/30, chapter 6). There are no wires in a virtual bus.
public struct I2CWaveform: Equatable, Sendable {
    /// Clock rate in Hz. The guest doesn't say which one its bus is meant to have.
    public enum Speed: Int, CaseIterable, Sendable {
        case standard = 100_000, fast = 400_000

        /// Nanoseconds of one clock.
        var period: UInt64 { 1_000_000_000 / UInt64(rawValue) }

        /// The least time, in nanoseconds, a bus needs for that many clocks.
        public func time(clocks: Int) -> UInt64 { UInt64(clocks) * period }
    }

    /// Why a transfer has no waveform.
    public enum Impossible: Error, CaseIterable, Sendable {
        /// The record leaves out some of its bytes or messages.
        case cut
        case malformed, unfinished
        /// A read of no bytes: a part that acknowledges its address starts to send at once.
        case emptyRead
        /// Refused where a real part has no way to say no.
        case refusedOtherwise
        /// It didn't get through to a real part, or nobody knows how far.
        case notDone
    }

    /// The levels from `time` (nanoseconds) on.
    public struct Point: Equatable, Sendable {
        public let time: UInt64
        public let sda, scl: Bool
    }

    public struct Mark: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case start, repeatedStart, stop
            case address(UInt8, isRead: Bool), data(UInt8)
            case ack, nack
        }

        public let kind: Kind
        public let start, end: UInt64
    }

    public let speed: Speed
    public private(set) var points = [Point(time: 0, sda: true, scl: true)]
    public private(set) var marks: [Mark] = []
    /// Nine for each byte; what START and STOP take is not in it.
    public let clocks: Int
    /// The bus is free again a little before this.
    public private(set) var end: UInt64 = 0

    /// How many clocks a transfer needs at least.
    public static func clocks(_ transfer: I2CRecord) throws(Impossible) -> Int {
        var bytes = 0
        if transfer.messages.contains(where: { $0.outcome == .malformed }) { throw .malformed }
        if transfer.messages.contains(where: { $0.outcome == .unfinished }) { throw .unfinished }
        if transfer.messageCount != transfer.messages.count || transfer.messages.contains(where: \.isCut) { throw .cut }
        for message in transfer.messages where message.outcome != .skipped { bytes += 1 + (try dataBytes(message)) }
        return bytes * 9
    }

    /// How many bytes follow the address, up to one that is refused.
    private static func dataBytes(_ message: I2CRecord.Message) throws(Impossible) -> Int {
        if message.failure != nil { throw .notDone }
        if message.outcome == .failed {
            guard let refused = message.refusedByte, refused == 0 || !message.isRead && refused > 0 && refused <= message.data.count else { throw .refusedOtherwise }
            return refused
        }
        if message.isRead, message.length == 0 { throw .emptyRead }
        return message.data.count
    }

    public init(_ transfer: I2CRecord, speed: Speed) throws(Impossible) {
        self.speed = speed
        clocks = try Self.clocks(transfer)
        end = speed.period / 2
        for message in transfer.messages where message.outcome != .skipped {
            start()
            let count = try Self.dataBytes(message), failed = message.outcome == .failed
            byte(message.address << 1 | (message.isRead ? 1 : 0), .address(message.address, isRead: message.isRead), acknowledged: !failed || count > 0)
            for (index, value) in message.data.prefix(count).enumerated() {
                let isLast = index == count - 1
                // The controller ends a read by not acknowledging the last byte.
                byte(value, .data(value), acknowledged: !(isLast && (failed || message.isRead)))
            }
        }
        stop()
    }

    // MARK: - Drawing. SDA changes while SCL is low, except for START and STOP.

    private mutating func set(sda: Bool? = nil, scl: Bool? = nil, after time: UInt64) {
        end += time
        let last = points[points.count - 1]
        let next = Point(time: end, sda: sda ?? last.sda, scl: scl ?? last.scl)
        if next.sda != last.sda || next.scl != last.scl { points.append(next) }
    }

    private mutating func start() {
        let from = end, isFirst = marks.isEmpty
        if !isFirst {
            set(sda: true, after: speed.period / 5)
            set(scl: true, after: speed.period * 2 / 5)
            set(after: speed.period / 2)
        }
        set(sda: false, after: 0)
        set(scl: false, after: speed.period / 2)
        marks.append(Mark(kind: isFirst ? .start : .repeatedStart, start: from, end: end))
    }

    private mutating func byte(_ value: UInt8, _ kind: Mark.Kind, acknowledged: Bool) {
        let from = end
        for bit in (0..<8).reversed() { clock(value >> UInt8(bit) & 1 == 1) }
        marks.append(Mark(kind: kind, start: from, end: end))
        let ninth = end
        clock(!acknowledged)
        marks.append(Mark(kind: acknowledged ? .ack : .nack, start: ninth, end: end))
    }

    private mutating func clock(_ sda: Bool) {
        set(sda: sda, after: speed.period / 5)
        set(scl: true, after: speed.period * 2 / 5)
        set(scl: false, after: speed.period * 2 / 5)
    }

    private mutating func stop() {
        let from = end
        set(sda: false, after: speed.period / 5)
        set(scl: true, after: speed.period * 2 / 5)
        set(sda: true, after: speed.period / 2)
        marks.append(Mark(kind: .stop, start: from, end: end))
        set(after: speed.period / 2)
    }
}
