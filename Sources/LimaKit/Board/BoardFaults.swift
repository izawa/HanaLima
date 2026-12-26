import Foundation

/// Something that goes wrong between the guest and its board (docs/30, chapter 6). It lasts until
/// it is cleared, has struck as often as it should, or the VM stops; a guest's restart doesn't end it.
public struct BoardFault: Codable, Equatable, Sendable, Identifiable {
    public enum I2CKind: Codable, Equatable, Sendable {
        /// The transfer fails at its first message to the part, which doesn't get it.
        case fail
        /// Every successful read of the same length returns this instead.
        case replace(Data)
        /// Every successful read of the same length has these bits turned over.
        case xor(Data)

        var bytes: Data? {
            switch self {
            case .fail: nil
            case .replace(let bytes), .xor(let bytes): bytes
            }
        }
    }

    /// Only the guest's view of the line while it is an input: neither the other end of its wire
    /// nor what comes from outside.
    public enum GPIOKind: Codable, Equatable, Sendable {
        case stuck(Bool)
        case invert
        /// Each change goes back and forth `times` times, every `milliseconds`, before it settles.
        case chatter(times: Int, milliseconds: Int)
    }

    public enum Target: Codable, Equatable, Sendable {
        /// Strikes from the `from`th transfer it is about on, `count` times or until it is cleared.
        case i2c(address: UInt8, I2CKind, from: Int, count: Int?)
        case gpio(line: Int, GPIOKind)
    }

    /// The driver answers with the name, and the app says it in the person's language.
    public enum Refusal: String, Error, Sendable {
        /// There is one on this bus already.
        case armed
        /// The board has no such part or line, or a number is out of range.
        case invalid
        /// It isn't there any more.
        case gone
        /// A recording doesn't tell of faults, so neither goes with it.
        case tapeInUse
    }

    public static func maxBytes(isSensor: Bool) -> Int { isSensor ? 2 : 8 }  // A TMP117 has no longer reads.
    public static let chatterTimes = 1...20, chatterMilliseconds = 1...200

    /// The person's action: what `boardClear` names.
    public let id: UUID
    public let target: Target

    public init(id: UUID = UUID(), _ target: Target) {
        self.id = id
        self.target = target
    }

    public var isI2C: Bool { if case .i2c = target { true } else { false } }

    /// Bytes as a person writes them: `0C 80`, `0C80` or `0x0c 0x80`. Nil for anything else.
    public static func bytes(hex text: String) -> Data? {
        let words = text.split(separator: " ").map { $0.hasPrefix("0x") ? $0.dropFirst(2) : $0 }
        guard !words.isEmpty, words.allSatisfy({ !$0.isEmpty && $0.utf8.count.isMultiple(of: 2) }) else { return nil }
        let digits = Array(words.joined().utf8)
        var data = Data()
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let high = Character(UnicodeScalar(digits[index])).hexDigitValue, let low = Character(UnicodeScalar(digits[index + 1])).hexDigitValue else { return nil }
            data.append(UInt8(high << 4 | low))
        }
        return data
    }

    /// What two bytes say in a sensor's temperature register.
    public static func celsius(_ bytes: Data) -> Double? {
        guard bytes.count == 2, let high = bytes.first, let low = bytes.last else { return nil }
        return TMP117.celsius(Int16(bitPattern: UInt16(high) << 8 | UInt16(low)))
    }

    /// `parts` are the addresses that an I2C fault can be about: `BoardStatus.faultableParts`.
    /// `sensors` are the simulated TMP117s among them.
    public func fits(parts: [UInt8], sensors: [UInt8], lineCount: Int) -> Bool {
        switch target {
        case .i2c(let address, let kind, let from, let count):
            guard parts.contains(address), from >= 1, count.map({ $0 >= 1 }) ?? true else { return false }
            if case .xor(let mask) = kind, mask.allSatisfy({ $0 == 0 }) { return false }
            return kind.bytes.map { (1...Self.maxBytes(isSensor: sensors.contains(address))).contains($0.count) } ?? true
        case .gpio(let line, let kind):
            guard (0..<lineCount).contains(line) else { return false }
            guard case .chatter(let times, let milliseconds) = kind else { return true }
            return Self.chatterTimes.contains(times) && Self.chatterMilliseconds.contains(milliseconds)
        }
    }
}

public struct BoardFaultStatus: Codable, Equatable, Sendable {
    public let fault: BoardFault
    /// Transfers it is about so far, and those among them that it changed. Only for I2C.
    public internal(set) var seen = 0, struck = 0

    /// It has struck as often as it should. It is shown until another one takes its place.
    public var isFinished: Bool {
        guard case .i2c(_, _, _, let count?) = fault.target else { return false }
        return struck >= count
    }
}

/// The faults of a board, at most one for each of its buses, and what the I2C one does. The GPIO
/// one is carried out by `VirtioGPIO`. Not safe to use from two threads at once.
public final class BoardFaults {
    private var i2c: BoardFaultStatus?
    private var gpio: BoardFaultStatus?
    /// How many I2C faults there have been: one that is armed again, even with the same ID, is
    /// another one for a transfer that began under the first.
    private var i2cArmings = 0

    public init() {}

    public var status: [BoardFaultStatus] { [i2c, gpio].compactMap(\.self) }
    public var isActive: Bool { status.contains { !$0.isFinished } }

    /// `realParts` are the addresses of the USB board's parts.
    public func arm(_ fault: BoardFault, on board: BoardDefinition, realParts: [UInt8] = []) throws(BoardFault.Refusal) {
        let parts = board.addresses + realParts
        guard fault.fits(parts: parts, sensors: board.simulatedSensors.map(\.address), lineCount: board.gpio?.lines.count ?? 0),
              !status.contains(where: { $0.fault.id == fault.id }) else { throw .invalid }
        let bus: ReferenceWritableKeyPath<BoardFaults, BoardFaultStatus?> = fault.isI2C ? \.i2c : \.gpio
        guard self[keyPath: bus]?.isFinished ?? true else { throw .armed }
        self[keyPath: bus] = BoardFaultStatus(fault: fault)
        if fault.isI2C { i2cArmings += 1 }
    }

    @discardableResult
    public func clear(_ id: UUID) throws(BoardFault.Refusal) -> BoardFault {
        guard let fault = status.first(where: { $0.fault.id == id })?.fault else { throw .gone }
        if fault.isI2C { i2c = nil } else { gpio = nil }
        return fault
    }

    /// Clears the I2C fault if it is about none of `parts` any more: the USB board was away, and
    /// what answers there now may be another part.
    public func clearI2C(unlessAbout parts: [UInt8]) -> BoardFault? {
        guard let fault = i2c?.fault, case .i2c(let address, _, _, _) = fault.target, !parts.contains(address) else { return nil }
        i2c = nil
        return fault
    }

    /// A transfer of the guest's between `begin` and `finish`: while the parts carry it out.
    public struct Transfer: Sendable {
        fileprivate let messages: [I2CMessage]
        /// The fault that it began under, if that one is about it.
        fileprivate let fault: BoardFault?
        fileprivate let arming: Int
        fileprivate let strikes: Bool
        /// What the parts are to carry out: all of it, or what comes before the message that
        /// fails. That may be nothing.
        public let sent: [I2CMessage]
    }

    /// One at a time: the next begins after `finish`.
    public func begin(_ messages: [I2CMessage]) -> Transfer {
        guard let state = i2c, !state.isFinished, case .i2c(let address, let kind, let from, _) = state.fault.target,
              messages.contains(where: { $0.address == address }) else {
            return Transfer(messages: messages, fault: nil, arming: i2cArmings, strikes: false, sent: messages)
        }
        let strikes = state.seen + 1 >= from
        var sent = messages
        if case .fail = kind, strikes, let first = messages.firstIndex(where: { $0.address == address }) { sent = Array(messages[..<first]) }
        return Transfer(messages: messages, fault: state.fault, arming: i2cArmings, strikes: strikes, sent: sent)
    }

    /// What the guest gets, from one answer for each message of `sent`.
    public func finish(_ transfer: Transfer, _ answers: [I2CAnswer]) -> [I2CAnswer] {
        let messages = transfer.messages
        guard let fault = transfer.fault, case .i2c(let address, let kind, _, _) = fault.target,
              let first = messages.firstIndex(where: { $0.address == address }) else { return answers }
        // A fault that was cleared meanwhile isn't counted, and changes no answer of a part.
        let isArmed = i2c != nil && i2cArmings == transfer.arming
        guard let bytes = kind.bytes else {
            // It counts only if the transfer gets that far: the USB board sent it, and no message
            // before the part's failed.
            guard answers.first?.isUnsent != true, answers[..<first].allSatisfy({ $0.bytes != nil }) else {
                return answers + messages.dropFirst(answers.count).map { _ in .skipped }
            }
            if isArmed { i2c?.seen += 1 }
            guard transfer.strikes else { return answers }
            if isArmed { i2c?.struck += 1 }
            // Cleared or not: the part didn't get it.
            return answers + [.struck] + messages[(first + 1)...].map { _ in .skipped }
        }
        let reads = messages.indices.filter { messages[$0].address == address && messages[$0].direction == .read(bytes.count) && answers[$0].bytes != nil }
        guard isArmed, !reads.isEmpty else { return answers }
        i2c?.seen += 1
        guard transfer.strikes else { return answers }
        i2c?.struck += 1
        var answers = answers
        for index in reads {
            guard case .ok(let original) = answers[index] else { continue }
            let altered = if case .xor = kind { zip(original, bytes).map { $0 ^ $1 } } else { Array(bytes) }
            answers[index] = .altered(altered, original: original)
        }
        return answers
    }

    /// With parts that answer at once.
    public func transfer(_ messages: [I2CMessage], simulate: ([I2CMessage]) -> [I2CAnswer]) -> [I2CAnswer] {
        let transfer = begin(messages)
        return finish(transfer, simulate(transfer.sent))
    }
}
