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

/// A part that answers without there being one.
enum SimulatedI2CPart: Sendable {
    case tmp117(TMP117)
    case defined(DefinedI2CPart)
    case command(CommandI2CPart)

    init(_ definition: I2CPartDefinition) {
        self = definition.commandSet.map { .command(CommandI2CPart(definition, $0)) } ?? .defined(DefinedI2CPart(definition))
    }

    /// The register that the next read begins with, if the part has registers a person defined.
    var pointer: UInt8? { if case .defined(let part) = self { part.pointer } else { nil } }

    /// Whether two parts of the kind can return different bytes there now. What a measurement
    /// under way will give, and when exactly, is each part's own.
    func canDiffer(_ number: UInt8) -> Bool {
        switch self {
        case .tmp117: true
        case .defined(let part): part.isResult(number)
        case .command(let part): !part.state.isBlank && part.definition.value(at: number) != nil
        }
    }

    mutating func perform(_ direction: I2CMessage.Direction, time: UInt64) -> I2CAnswer {
        switch self {
        case .tmp117(var sensor):
            defer { self = .tmp117(sensor) }
            return switch direction {
            case .write(let bytes): sensor.write(bytes)
            case .read(let count): sensor.read(count)
            }
        case .defined(var part):
            defer { self = .defined(part) }
            return switch direction {
            case .write(let bytes): part.write(bytes)
            case .read(let count): part.read(count)
            }
        case .command(var part):
            defer { self = .command(part) }
            return switch direction {
            case .write(let bytes): part.write(bytes, time: time)
            case .read(let count): part.read(count, time: time)
            }
        }
    }
}

/// The simulated parts of a board definition. They keep their registers when the guest restarts, as parts
/// with their own power would. The times are in nanoseconds of one clock, which never goes back.
public struct SimulatedI2CBus: Sendable {
    private var all: [UInt8: SimulatedI2CPart]
    /// Parts that aren't simulated: they are on the USB board, and nothing gets here with one.
    private var real: Set<UInt8> = []

    /// From a validated definition (`BoardDefinition.load`).
    public init(_ sensors: [BoardDefinition.Sensor], parts: [I2CPartDefinition] = []) {
        all = Dictionary(uniqueKeysWithValues: sensors.map { ($0.address, .tmp117(TMP117(celsius: $0.celsius))) }
                         + parts.map { ($0.address, SimulatedI2CPart($0)) })
    }

    public init(_ board: BoardDefinition) {
        self.init(board.simulatedSensors, parts: board.simulatedParts)
        real = Set(board.real ?? [])
    }

    public func hasPart(at address: UInt8) -> Bool { all[address] != nil }
    public var addresses: [UInt8] { all.keys.sorted() }

    public var sensors: [BoardStatus.Sensor] {
        addresses.compactMap { if case .tmp117(let sensor) = all[$0] { sensor.status(address: $0) } else { nil } }
    }

    public var parts: [BoardStatus.Part] {
        addresses.compactMap {
            switch all[$0] {
            case .defined(let part): part.definition.status(part.measured)
            case .command(let part): part.definition.status(part.measured)
            case .tmp117, nil: nil
            }
        }
    }

    public mutating func setTemperature(_ celsius: Double, at address: UInt8) throws {
        guard case .tmp117(var sensor) = all[address] else { throw BoardDefinition.Failure("there is no sensor at address \(address)") }
        guard TMP117.celsius.contains(celsius) else { throw BoardDefinition.Failure("\(celsius) °C is outside a tmp117's range") }
        sensor.measure(celsius)
        all[address] = .tmp117(sensor)
    }

    public mutating func setValue(_ value: Double, of name: String, at address: UInt8, time: UInt64) throws {
        switch all[address] {
        case .defined(var part):
            try part.set(value, of: name)
            all[address] = .defined(part)
        case .command(var part):
            try part.set(value, of: name, time: time)
            all[address] = .command(part)
        case .tmp117, nil: throw BoardDefinition.Failure("there is no defined part at address \(address)")
        }
    }

    /// Why nothing of a transfer to a real part can be carried out here. As with a USB board, a
    /// transfer to both kinds of parts isn't.
    public func refusal(of messages: [I2CMessage]) -> I2CAnswer.Failure? {
        guard messages.contains(where: { real.contains($0.address) }) else { return nil }
        return messages.contains { hasPart(at: $0.address) } ? .unsupported : .noBoard
    }

    /// One answer per message. What the messages before a refused one changed stays.
    public mutating func transfer(_ messages: [I2CMessage], time: UInt64) -> [I2CAnswer] {
        if let reason = refusal(of: messages) { return messages.indices.map { $0 == 0 ? .failed(reason) : .skipped } }
        var failed = false
        return messages.map { message in
            let answer = failed ? .skipped : perform(message, time: time)
            failed = answer.bytes == nil
            return answer
        }
    }

    private mutating func perform(_ message: I2CMessage, time: UInt64) -> I2CAnswer {
        all[message.address]?.perform(message.direction, time: time) ?? .refused(byte: 0)
    }
}
