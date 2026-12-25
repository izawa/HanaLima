/// Says what the bytes between a guest and a TMP117 mean. The register number is written first and
/// kept by the sensor, so the decoder has to follow every transfer.
public struct TMP117Decoder: Sendable {
    public enum Meaning: Equatable, Sendable {
        case temperature(Double), offset(Double), highLimit(Double), lowLimit(Double)
        case configuration(UInt16), deviceID(UInt16)
        /// Two bytes of a register whose number was written before the decoder was there.
        case unknownRegister
    }

    /// Nil for a sensor whose pointer isn't known.
    private var pointers: [UInt8: TMP117.Register]
    private let addresses: ClosedRange<UInt8> = TMP117.addresses

    /// `fromStart`: every event since the VM started will come.
    public init(fromStart: Bool) {
        pointers = fromStart ? Dictionary(uniqueKeysWithValues: TMP117.addresses.map { ($0, .temperature) }) : [:]
    }

    /// One for each message; nil when there is nothing to say.
    public mutating func decode(_ transfer: I2CRecord) -> [Meaning?] { decodeWithOriginals(transfer).map(\.meaning) }

    /// Also what a read would have meant that a fault altered.
    mutating func decodeWithOriginals(_ transfer: I2CRecord) -> [(meaning: Meaning?, original: Meaning?)] {
        let meanings = transfer.messages.map { message in
            let meaning = decode(message)
            // A read leaves the pointer as it is.
            guard case .bytes(let original) = message.injected, original.count == 2 else { return (meaning, Meaning?.none) }
            return (meaning, self.meaning(ofRead: Array(original), at: message.address))
        }
        // What the messages that were left out did to the pointers isn't known.
        if transfer.messageCount > transfer.messages.count { pointers = [:] }
        return meanings
    }

    private mutating func decode(_ message: I2CRecord.Message) -> Meaning? {
        guard addresses.contains(message.address), message.outcome == .ok, !message.isCut else { return nil }
        let bytes = Array(message.data)
        if message.isRead {
            return bytes.count == 2 ? meaning(ofRead: bytes, at: message.address) : nil
        }
        guard let first = bytes.first, let register = TMP117.Register(rawValue: first) else { return nil }
        pointers[message.address] = register
        guard bytes.count == 3 else { return nil }
        if register == .configuration, TMP117.isSoftReset(UInt16(bytes[1]) << 8 | UInt16(bytes[2])) {
            pointers[message.address] = .temperature
        }
        return Self.meaning(register, bytes[1], bytes[2])
    }

    private func meaning(ofRead bytes: [UInt8], at address: UInt8) -> Meaning {
        pointers[address].map { Self.meaning($0, bytes[0], bytes[1]) } ?? .unknownRegister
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
}
