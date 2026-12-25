public struct I2CMessage: Equatable, Sendable {
    public enum Direction: Equatable, Sendable {
        case write([UInt8])
        case read(Int)
    }

    /// 7 bits.
    public let address: UInt8
    public let direction: Direction

    public init(address: UInt8, _ direction: Direction) {
        self.address = address
        self.direction = direction
    }
}

/// What becomes of one message of a transfer.
public enum I2CAnswer: Equatable, Sendable {
    /// With the bytes read; none for a write.
    case ok([UInt8])
    /// `byte` is the one a real part would not acknowledge: 0 for its address, then the bytes
    /// written. Nil when the simulation refuses what a real part has no way to refuse.
    case refused(byte: Int?)
    /// A message before it was refused.
    case skipped
    /// A fault put other bytes in place of those the part returned.
    case altered([UInt8], original: [UInt8])
    /// A fault made it fail: the part didn't get it.
    case struck
    /// The USB board couldn't do it, for another reason than a part's.
    case failed(Failure)

    public enum Failure: String, Codable, Sendable {
        /// Nothing was sent: the board isn't there, or doesn't do such transfers.
        case noBoard, unsupported
        /// A part held the clock for too long, or a line stayed low.
        case clockHeld, lineStuck
        /// No answer came, or none that tells: the part may have got it.
        case unknown
    }

    /// What the guest gets, if the message succeeded.
    var bytes: [UInt8]? {
        switch self {
        case .ok(let bytes), .altered(let bytes, _): bytes
        case .refused, .skipped, .struck, .failed: nil
        }
    }

    /// The first answer of a transfer that the USB board sent nothing of.
    var isUnsent: Bool {
        switch self {
        case .failed(.noBoard), .failed(.unsupported): true
        case .ok, .altered, .refused, .skipped, .struck, .failed: false
        }
    }
}

/// The sensors of a board definition. They keep their registers when the guest restarts, as parts
/// with their own power would.
public struct SimulatedI2CBus: Sendable {
    private var sensors: [UInt8: TMP117]

    /// From a validated definition (`BoardDefinition.load`).
    public init(_ definition: [BoardDefinition.Sensor]) {
        sensors = Dictionary(uniqueKeysWithValues: definition.map { ($0.address, TMP117(celsius: $0.celsius)) })
    }

    public func hasSensor(at address: UInt8) -> Bool { sensors[address] != nil }

    public var status: [BoardStatus.Sensor] {
        sensors.sorted { $0.key < $1.key }.map { $0.value.status(address: $0.key) }
    }

    public mutating func setTemperature(_ celsius: Double, at address: UInt8) throws {
        guard sensors[address] != nil else { throw BoardDefinition.Failure("there is no sensor at address \(address)") }
        guard TMP117.celsius.contains(celsius) else { throw BoardDefinition.Failure("\(celsius) °C is outside a tmp117's range") }
        sensors[address]?.measure(celsius)
    }

    /// One answer per message. What the messages before a refused one changed stays.
    public mutating func transfer(_ messages: [I2CMessage]) -> [I2CAnswer] {
        var failed = false
        return messages.map { message in
            let answer = failed ? .skipped : perform(message)
            failed = answer.bytes == nil
            return answer
        }
    }

    private mutating func perform(_ message: I2CMessage) -> I2CAnswer {
        switch message.direction {
        case .write(let bytes): sensors[message.address]?.write(bytes) ?? .refused(byte: 0)
        case .read(let count): sensors[message.address]?.read(count) ?? .refused(byte: 0)
        }
    }
}
