import Foundation

public enum GPIODirection: UInt8, Codable, Sendable { case none, output, input }

/// virtio-gpio's interrupt types.
public enum GPIOTrigger: UInt8, Codable, Sendable { case off = 0, rising = 1, falling = 2, both = 3, high = 4, low = 8 }

/// Something that happened between a guest and its board (docs/30, chapter 6).
public struct BoardEvent: Codable, Equatable, Sendable {
    public enum Device: String, Codable, Sendable { case i2c, gpio }

    /// Why a line reads another value: the guest did something to the line itself, the line at the
    /// other end of its wire changed, or the value from outside did; for what the guest reads also
    /// that a fault turned it into something else, or began, went on or ended.
    public enum Cause: String, Codable, Sendable { case guest, wire, outside, fault }

    public enum Kind: Codable, Equatable, Sendable {
        case i2c(I2CRecord)
        /// The guest reads another value: always the opposite of the one before.
        case level(line: Int, high: Bool, cause: Cause)
        /// What a line with a fault would read without it: when the fault begins, and at each change.
        case source(line: Int, high: Bool, cause: Cause)
        case direction(line: Int, from: GPIODirection, to: GPIODirection)
        case trigger(line: Int, from: GPIOTrigger, to: GPIOTrigger)
        /// The guest was told of an interrupt.
        case interrupt(line: Int)
        /// The guest reset a device. Every line is free then; sensors and outside values stay.
        case reset(Device)
        case paused, resumed
        /// From here on the answers come from a recording, or no longer do.
        case replay(Bool)
        case armed(BoardFault), cleared(BoardFault)
    }

    /// Counts from 1 in each run of the VM.
    public let sequence: UInt64
    /// Nanoseconds since the run began, when the driver handled it: not when the guest asked, and
    /// not a time on a wire. Goes on while the VM is paused, not while the Mac sleeps.
    public let time: UInt64
    public let kind: Kind

    public init(sequence: UInt64, time: UInt64, kind: Kind) {
        self.sequence = sequence
        self.time = time
        self.kind = kind
    }

    /// At least the event's size as JSON, and about its size in memory.
    var weight: Int {
        guard case .i2c(let record) = kind else { return 200 }
        // Base64, in which JSON may escape every character.
        return record.messages.reduce(300) { $0 + ($1.injected == nil ? 170 : 230) + $1.data.count * 3 }
    }
}

/// One I2C transfer, as much of it as is worth keeping.
public struct I2CRecord: Codable, Equatable, Sendable {
    static let maxMessages = 64, maxMessageBytes = 64, maxBytes = 256

    public enum Outcome: String, Codable, Sendable {
        case ok, failed
        /// Not carried out: another message of the transfer failed before it, or was malformed.
        case skipped
        /// A request the device doesn't understand; the record says nothing else about it.
        case malformed
        /// The end of the transfer didn't come.
        case unfinished
    }

    /// What a fault did to a message.
    public enum Injected: Codable, Equatable, Sendable {
        case failure
        /// The part had returned something else, as much of it as there is in `data`.
        case bytes(original: Data)
    }

    public struct Message: Codable, Equatable, Sendable {
        public let address: UInt8
        public let isRead: Bool
        /// What the guest asked to write or read.
        public let length: Int
        /// The start of what was written, or of what a read that succeeded returned.
        public let data: Data
        public let outcome: Outcome
        /// Of a message that failed: see `I2CAnswer.refused`.
        public let refusedByte: Int?
        public let injected: Injected?
        /// Of a message that failed on the way to a real part.
        public let failure: I2CAnswer.Failure?

        public init(address: UInt8, isRead: Bool, length: Int, data: Data, outcome: Outcome, refusedByte: Int? = nil, injected: Injected? = nil,
                    failure: I2CAnswer.Failure? = nil) {
            self.injected = injected
            self.failure = failure
            self.address = address
            self.isRead = isRead
            self.length = length
            self.data = data
            self.outcome = outcome
            self.refusedByte = refusedByte
        }

        /// Part of the bytes was left out.
        public var isCut: Bool { data.count < length && (!isRead || outcome == .ok) }
    }

    public let messages: [Message]
    /// Of the transfer; more than there are in `messages` when it was too long.
    public let messageCount: Int
    /// From the first request to the answer.
    public let duration: UInt64
    /// A fault struck, perhaps in a message that isn't in `messages`.
    public let isInjected: Bool
    /// When the parts were asked, by the Mac's uptime: the simulated ones go by it. Nil when none were.
    public let uptime: UInt64?

    public init(messages: [Message], messageCount: Int, duration: UInt64, uptime: UInt64? = nil) {
        self.uptime = uptime
        self.messages = messages
        self.messageCount = messageCount
        self.duration = duration
        isInjected = messages.contains { $0.injected != nil }
    }

    /// The message a transfer failed at is in the record, as the last one if it was too far back to keep.
    public var succeeded: Bool { messages.allSatisfy { $0.outcome == .ok } }

    /// `instead`: why a message has no answer, if it was understood.
    init(_ all: [(message: I2CMessage?, answer: I2CAnswer?)], instead: Outcome = .skipped, duration: UInt64, uptime: UInt64? = nil) {
        func outcome(_ entry: (message: I2CMessage?, answer: I2CAnswer?)) -> Outcome {
            guard entry.message != nil else { return .malformed }
            return switch entry.answer {
            case nil: instead
            case .ok, .altered: .ok
            case .refused, .struck, .failed: .failed
            case .skipped: .skipped
            }
        }
        var room = Self.maxBytes
        var kept = all.prefix(Self.maxMessages)
        if let cause = all.firstIndex(where: { ![.ok, .skipped].contains(outcome($0)) }), cause >= Self.maxMessages {
            kept = kept.dropLast() + [all[cause]]
        }
        isInjected = all.contains {
            switch $0.answer {
            case .altered, .struck: true
            case .ok, .refused, .skipped, .failed, nil: false
            }
        }
        messages = kept.map { entry in
            guard let message = entry.message else { return Message(address: 0, isRead: false, length: 0, data: Data(), outcome: .malformed) }
            let isRead: Bool, length: Int, bytes: [UInt8]
            switch message.direction {
            case .write(let written): (isRead, length, bytes) = (false, written.count, written)
            case .read(let count): (isRead, length, bytes) = (true, count, entry.answer?.bytes ?? [])
            }
            let data = Data(bytes.prefix(min(room, Self.maxMessageBytes)))
            room -= data.count
            var refusedByte: Int?, injected: Injected?, failure: I2CAnswer.Failure?
            switch entry.answer {
            case .refused(let byte): refusedByte = byte
            case .struck: (refusedByte, injected) = (0, .failure)
            case .altered(_, let original): injected = .bytes(original: Data(original.prefix(data.count)))
            case .failed(let reason): failure = reason
            case .ok, .skipped, nil: break
            }
            return Message(address: message.address, isRead: isRead, length: length, data: data, outcome: outcome(entry),
                           refusedByte: refusedByte, injected: injected, failure: failure)
        }
        messageCount = all.count
        self.uptime = uptime
        self.duration = duration
    }
}

/// The latest events of a board. Not safe to use from two threads at once.
public final class BoardTrace {
    static let capacity = 16384
    static let maxWeight = 16 << 20
    public static let maxBatch = 1000
    static let maxBatchWeight = 512 << 10

    private let start = DispatchTime.now().uptimeNanoseconds
    /// An event is at its sequence number modulo the capacity.
    private var events = [BoardEvent?](repeating: nil, count: capacity)
    private var oldest: UInt64 = 1
    private var weight = 0
    private var paused = false
    public private(set) var last: UInt64 = 0

    public init() {}

    public func record(_ kind: BoardEvent.Kind) {
        let event = BoardEvent(sequence: last + 1, time: DispatchTime.now().uptimeNanoseconds - start, kind: kind)
        weight += event.weight
        while oldest <= last, weight > Self.maxWeight || last - oldest + 1 >= Self.capacity {
            weight -= events[slot(oldest)]?.weight ?? 0
            events[slot(oldest)] = nil
            oldest += 1
        }
        last += 1
        events[slot(last)] = event
    }

    /// The devices are told of a pause one by one; it is one event.
    public func setPaused(_ paused: Bool) {
        guard paused != self.paused else { return }
        self.paused = paused
        record(paused ? .paused : .resumed)
    }

    /// What came after an event, oldest first. The first one's number tells whether some are lost;
    /// a batch that doesn't reach `last` isn't all of it.
    public func events(after sequence: UInt64) -> [BoardEvent] {
        var batch: [BoardEvent] = []
        var weight = 0
        var next = max(oldest, sequence == .max ? .max : sequence + 1)
        while next <= last, batch.count < Self.maxBatch, let event = events[slot(next)] {
            weight += event.weight
            guard weight <= Self.maxBatchWeight else { break }
            batch.append(event)
            next += 1
        }
        return batch
    }

    private func slot(_ sequence: UInt64) -> Int { Int(sequence % UInt64(Self.capacity)) }
}
