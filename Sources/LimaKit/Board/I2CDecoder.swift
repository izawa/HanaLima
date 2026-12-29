import Foundation

/// Says what the bytes between a guest and the simulated parts mean. The register number is
/// written first and kept by the part, so the decoder has to follow every transfer.
public struct I2CDecoder: Sendable {
    public enum Meaning: Equatable, Sendable {
        case temperature(Double), offset(Double), highLimit(Double), lowLimit(Double)
        case configuration(UInt16), deviceID(UInt16)
        /// Of a part from a person's definition: the values, and the names of the other registers.
        case registers([String], [Value])
        /// Why such a part refused: a register that the definition doesn't have, or a write of
        /// more than one byte.
        case undefinedRegister(UInt8), severalBytes
        /// The name of a command, and the setting it makes if it is for that.
        case command(String, setting: UInt8?)
        /// Why a part with commands refused: no such command, a setting to measure with that is
        /// out of range, or a read of another length than the response's.
        case undefinedCommand(UInt8), integration(UInt8), readLength(expected: Int)
        /// What was read of such a part; no values before it has measured. `isEarly`: what the last
        /// command asked for wasn't measured yet.
        case reading([Value], isEarly: Bool)
        /// Bytes of a register whose number was written before the decoder was there.
        case unknownRegister
    }

    public struct Value: Equatable, Sendable {
        public let name: String
        public let value: Double
        public let unit: String
        /// Enough to tell a ten-thousandth of the range.
        public let fractionDigits: Int
    }

    /// Nil for a part whose pointer isn't known.
    private var sensors: [UInt8: TMP117.Register?]
    private var parts: [UInt8: (definition: I2CPartDefinition, pointer: UInt8?)]
    /// Of the parts with commands. No state: some of what the part got isn't known.
    private var commandParts: [UInt8: (definition: I2CPartDefinition, set: I2CPartDefinition.CommandSet, state: I2CCommandState?)]

    /// The answers are a recording's: a refusal is about that, not about the part.
    var isReplaying = false

    /// `fromStart`: every event since the VM started will come.
    public init(_ board: BoardDefinition, fromStart: Bool) {
        sensors = Dictionary(uniqueKeysWithValues: board.simulatedSensors.map { ($0.address, fromStart ? .temperature : nil) })
        parts = Dictionary(uniqueKeysWithValues: board.simulatedParts.filter { $0.commandSet == nil }.map { ($0.address, ($0, fromStart ? 0 : nil)) })
        commandParts = Dictionary(uniqueKeysWithValues: board.simulatedParts.compactMap { part in
            part.commandSet.map { (part.address, (part, $0, fromStart ? I2CCommandState($0) : nil)) }
        })
    }

    /// Some events are missing.
    mutating func loseTrack() {
        losePointers()
        for address in commandParts.keys { commandParts[address]?.state = nil }
    }

    /// What a recording answers isn't about the parts, which don't get what the guest asks meanwhile.
    mutating func replay(_ begins: Bool) {
        losePointers()
        isReplaying = begins
    }

    /// A record without some of its messages. While replaying, the parts didn't get them either.
    private mutating func loseMessages() { isReplaying ? losePointers() : loseTrack() }

    private mutating func losePointers() {
        sensors = sensors.mapValues { _ in nil }
        for address in parts.keys { parts[address]?.pointer = nil }
    }

    /// One for each message; nil when there is nothing to say.
    public mutating func decode(_ transfer: I2CRecord) -> [Meaning?] { decodeWithOriginals(transfer).map(\.meaning) }

    /// Also what a read would have meant that a fault altered.
    mutating func decodeWithOriginals(_ transfer: I2CRecord) -> [(meaning: Meaning?, original: Meaning?)] {
        let isCut = transfer.messageCount > transfer.messages.count
        let meanings = transfer.messages.enumerated().map { index, message in
            // The one that failed is kept as the last; what was before it is left out.
            if isCut, index == transfer.messages.count - 1, message.outcome == .failed { loseMessages() }
            var original: Meaning?
            if case .bytes(let bytes) = message.injected {
                var unaltered = self
                original = unaltered.decode(message, Array(bytes), time: transfer.uptime)
            }
            return (meaning: decode(message, Array(message.data), time: transfer.uptime), original: original)
        }
        // What the messages that were left out did to the pointers isn't known.
        if isCut { loseMessages() }
        return meanings
    }

    private mutating func decode(_ message: I2CRecord.Message, _ bytes: [UInt8], time: UInt64?) -> Meaning? {
        if let pointer = sensors[message.address] { return decode(message, bytes, sensor: pointer) }
        if let part = parts[message.address] { return decode(message, bytes, part: part.definition, pointer: part.pointer) }
        if let part = commandParts[message.address] { return decode(message, bytes, part: part.definition, part.set, state: part.state, time: time) }
        return nil
    }

    /// The part got a register number that the record has no room for.
    private func isNumberLost(_ message: I2CRecord.Message, _ bytes: [UInt8]) -> Bool {
        !message.isRead && message.outcome == .ok && message.length > 0 && bytes.isEmpty
    }

    /// How many to show of a value with this range.
    public static func fractionDigits(_ range: ClosedRange<Double>) -> Int {
        Int(min(max(4 - log10(range.upperBound - range.lowerBound).rounded(.down), 0), 15))
    }

    // MARK: - A TMP117

    private mutating func decode(_ message: I2CRecord.Message, _ bytes: [UInt8], sensor pointer: TMP117.Register?) -> Meaning? {
        if isNumberLost(message, bytes) { sensors[message.address] = .some(nil) }
        guard message.outcome == .ok, !message.isCut else { return nil }
        if message.isRead {
            guard bytes.count == 2 else { return nil }
            return pointer.map { Self.meaning($0, bytes[0], bytes[1]) } ?? .unknownRegister
        }
        guard let first = bytes.first, let register = TMP117.Register(rawValue: first) else { return nil }
        sensors[message.address] = .some(register)
        guard bytes.count == 3 else { return nil }
        if register == .configuration, TMP117.isSoftReset(UInt16(bytes[1]) << 8 | UInt16(bytes[2])) {
            sensors[message.address] = .some(.temperature)
        }
        return Self.meaning(register, bytes[1], bytes[2])
    }

    private static func meaning(_ register: TMP117.Register, _ high: UInt8, _ low: UInt8) -> Meaning {
        let value = UInt16(high) << 8 | UInt16(low)
        let celsius = TMP117.celsius(Int16(bitPattern: value))
        return switch register {
        case .temperature: .temperature(celsius)
        case .offset: .offset(celsius)
        case .highLimit: .highLimit(celsius)
        case .lowLimit: .lowLimit(celsius)
        case .configuration: .configuration(value)
        case .deviceID: .deviceID(value)
        }
    }

    // MARK: - A part from a definition

    /// As `DefinedI2CPart` does it.
    private mutating func decode(_ message: I2CRecord.Message, _ bytes: [UInt8], part: I2CPartDefinition, pointer: UInt8?) -> Meaning? {
        guard message.outcome == .ok || message.outcome == .failed, message.injected != .failure, message.failure == nil, message.length > 0 else { return nil }
        let isRefused = message.outcome == .failed
        if isRefused, isReplaying { return nil }
        guard message.isRead else {
            if isNumberLost(message, bytes) { parts[message.address]?.pointer = nil }
            guard let number = bytes.first else { return nil }
            // A transfer can also be refused as a whole: then neither is so.
            if isRefused { return part.register(at: number) == nil ? .undefinedRegister(number) : message.length > 2 ? .severalBytes : nil }
            parts[message.address]?.pointer = number
            return bytes.count == 2 ? part.register(at: number).map { .registers([$0.name], []) } : nil
        }
        guard let pointer else { return .unknownRegister }
        let numbers = (0..<min(message.length, 0x100)).map { pointer &+ UInt8($0) }
        if isRefused { return numbers.first { part.register(at: $0) == nil }.map(Meaning.undefinedRegister) }
        parts[message.address]?.pointer = pointer &+ UInt8(truncatingIfNeeded: message.length)
        let read = Dictionary(zip(numbers, bytes)) { first, _ in first }
        let waits = part.registers.contains { $0.measure != nil }
        var values: [Value] = [], inValues: Set<UInt8> = []
        for value in part.values ?? [] {
            let places = (0..<value.format.size).map { value.at + UInt8($0) }, bytes = places.compactMap { read[$0] }
            // What the part gives before it has measured. The rare value with the same bytes isn't told either.
            if waits, bytes == places.compactMap({ number in part.register(at: number).map { $0.bytes[Int(number - $0.at)] } }) { continue }
            guard let number = value.value(bytes) else { continue }
            values.append(Value(name: value.name, value: number, unit: value.unit, fractionDigits: Self.fractionDigits(value.min...value.max)))
            inValues.formUnion(places)
        }
        let names = numbers.prefix(bytes.count).filter { !inValues.contains($0) }.compactMap { part.register(at: $0)?.name }
        return .registers(names.reduce(into: []) { if $0.last != $1 { $0.append($1) } }, values)
    }

    // MARK: - A part with commands

    /// Whatever it is that isn't known, the bytes are shown as they are, and the commands by name.
    private mutating func decode(_ message: I2CRecord.Message, _ bytes: [UInt8], part: I2CPartDefinition, _ set: I2CPartDefinition.CommandSet,
                                 state known: I2CCommandState?, time: UInt64?) -> Meaning? {
        guard message.outcome == .ok || message.outcome == .failed, message.injected != .failure, message.failure == nil, message.length > 0 || message.isRead else { return nil }
        let isRefused = message.outcome == .failed
        if isRefused, isReplaying { return nil }
        var state = isReplaying ? nil : known
        if let time { _ = state?.advance(to: time) } else { state = nil }
        defer { if !isReplaying { commandParts[message.address]?.state = state } }

        guard message.isRead else {
            guard message.length == 1 else { return isRefused ? .severalBytes : nil }
            guard let byte = bytes.first, let command = set.command(byte) else {
                if !isRefused { state = nil }  // It isn't in the record.
                return isRefused ? bytes.first.map(Meaning.undefinedCommand) : nil
            }
            var after = state
            let refusal = after?.perform(command, byte: byte, at: time ?? 0)
            // A transfer can also be refused as a whole: then the part didn't get the command.
            if isRefused { return if case .integration(let setting) = refusal { .integration(setting) } else { nil } }
            state = after
            return .command(command.name, setting: command.action == .setIntegration ? state?.integration : nil)
        }
        if isRefused { return message.length == set.response.count ? nil : .readLength(expected: set.response.count) }
        guard let state else { return nil }
        guard let factor = state.factor else { return .reading([], isEarly: state.isEarly) }
        let values: [Value] = (part.values ?? []).compactMap { value in
            let place = Int(value.at)..<Int(value.at) + value.format.size
            guard place.upperBound <= bytes.count, let number = value.value(Array(bytes[place]), factor: factor) else { return nil }
            return Value(name: value.name, value: number, unit: value.unit, fractionDigits: Self.fractionDigits(value.min...value.max))
        }
        // Without values, a fault put other bytes there, or the definition has none.
        return values.isEmpty && !state.isEarly ? nil : .reading(values, isEarly: state.isEarly)
    }
}
