import Foundation

/// A simulated part that follows a person's definition. It refuses what the definition doesn't
/// tell of, also where a real part would answer something: a simulation that is more lenient than
/// the part would hide mistakes until the part arrives.
///
/// Measuring takes no time.
struct DefinedI2CPart: Sendable {
    let definition: I2CPartDefinition
    /// What the part would measure now, in the order of the definition.
    private(set) var measured: [Double]
    /// Without the values the guest can read. Nil: no such register.
    private var registers: [UInt8?] = []
    /// The bytes of the values as the guest reads them.
    private var results: [UInt8: UInt8] = [:]
    private var isMeasuring = false
    /// Which of the values the last command was about.
    private var isEnabled: [Bool] = []
    /// Goes on by one with each byte read, and from 0xFF to 0.
    private(set) var pointer: UInt8 = 0

    /// From a validated definition.
    init(_ definition: I2CPartDefinition) {
        self.definition = definition
        measured = (definition.values ?? []).map(\.initial)
        reset()
    }

    func status() -> BoardStatus.Part {
        .init(address: definition.address, name: definition.name, values: zip(definition.values ?? [], measured).map {
            .init(name: $0.name, unit: $0.unit, min: $0.min, max: $0.max, value: $1)
        })
    }

    /// What the guest wrote stays.
    mutating func set(_ value: Double, of name: String) throws {
        guard let index = definition.values?.firstIndex(where: { $0.name == name }) else {
            throw BoardDefinition.Failure("\(definition.name) has no value \(name.debugDescription)")
        }
        let range = definition.values![index].min...definition.values![index].max
        guard range.contains(value) else { throw BoardDefinition.Failure("\(value) is outside the range of \(name.debugDescription), \(range)") }
        measured[index] = value
        if isMeasuring { measure() }
    }

    /// A register number, then nothing (it is kept for later reads) or the byte to store there.
    mutating func write(_ bytes: [UInt8]) -> I2CAnswer {
        guard let number = bytes.first else { return .ok([]) }
        guard bytes.count <= 2, registers[Int(number)] != nil else { return .refused(byte: nil) }
        pointer = number
        if bytes.count == 2 { store(bytes[1], in: number) }
        return .ok([])
    }

    mutating func read(_ count: Int) -> I2CAnswer {
        guard (0...0x100).contains(count) else { return .refused(byte: nil) }
        let bytes = (0..<count).compactMap { byte(at: pointer &+ UInt8(truncatingIfNeeded: $0)) }
        guard bytes.count == count else { return .refused(byte: nil) }
        pointer &+= UInt8(truncatingIfNeeded: count)
        return .ok(bytes)
    }

    /// Whether the guest reads a part of a value there now.
    func isResult(_ number: UInt8) -> Bool { results[number] != nil }

    private func byte(at number: UInt8) -> UInt8? { results[number] ?? registers[Int(number)] }

    private mutating func store(_ byte: UInt8, in number: UInt8) {
        guard let register = definition.register(at: number) else { return }
        if byte == register.resetOn { return reset() }
        let mask = register.writable?[Int(number - register.at)] ?? 0
        registers[Int(number)] = registers[Int(number)]! & ~mask | byte & mask
        if let command = register.measure { obey(command, in: number) }
    }

    private mutating func reset() {
        registers = Array(repeating: nil, count: 0x100)
        results = [:]
        isMeasuring = false
        for register in definition.registers {
            for (offset, byte) in register.bytes.enumerated() { registers[Int(register.at) + offset] = byte }
        }
        if let register = definition.registers.first(where: { $0.measure != nil }) {
            obey(register.measure!, in: register.at)
        } else {
            isMeasuring = true
            isEnabled = measured.map { _ in true }
            measure()
        }
    }

    private mutating func obey(_ command: I2CPartDefinition.Measure, in number: UInt8) {
        let byte = registers[Int(number)]!
        isEnabled = (definition.values ?? []).map { value in value.enabledBy.map { registers[Int($0.at)]! & $0.mask != 0 } ?? true }
        if command.once?.contains(byte & command.mask) == true {
            measure()
            registers[Int(number)] = byte & ~command.mask
        }
        isMeasuring = command.always?.contains(registers[Int(number)]! & command.mask) == true
        if isMeasuring { measure() }
    }

    private mutating func measure() {
        for (index, value) in (definition.values ?? []).enumerated() {
            let bytes = isEnabled[index] ? value.bytes(measured[index]) : nil
            for offset in 0..<value.format.size { results[value.at + UInt8(offset)] = bytes?[offset] }
        }
    }
}

/// Where a simulated part answers otherwise than the real one did.
public struct I2CPartDifference: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// One of the two refused the message.
        case outcome(realSucceeded: Bool)
        /// `isExpected`: a value, or a register that isn't the same in all parts of the kind.
        case byte(register: UInt8, real: UInt8, simulated: UInt8, isExpected: Bool)
    }

    /// Of the recording, counted from 1, and the message in it, from 0.
    public let entry: Int
    public let message: Int
    /// The register that the message is about, or the first one that it reads.
    public let start: UInt8
    public let kind: Kind
}

extension BoardRecording {
    /// Asks the simulated part, right after power-up, what the guest asked the part at its address.
    public func differences(from definition: I2CPartDefinition) throws -> [I2CPartDifference] {
        var found: [I2CPartDifference] = []
        _ = try compare(with: definition) { found.append($0) }
        return found
    }

    /// `messages` are those for the part, and `compared` those that it is known to have answered
    /// and that the simulation was asked too. One at a time: there can be millions of differences.
    func compare(with definition: I2CPartDefinition, report: (I2CPartDifference) -> Void) throws -> (messages: Int, compared: Int) {
        try definition.validate()
        var part = DefinedI2CPart(definition), compared = 0
        let varies = (0...UInt8.max).map { definition.register(at: $0)?.varies == true }
        let count = entries.reduce(0) { sum, entry in
            if case .i2c(let messages, _) = entry.item { sum + messages.count { $0.address == definition.address } } else { sum }
        }
        for (index, entry) in entries.enumerated() {
            guard case .i2c(let messages, let answers) = entry.item else { continue }
            for (message, (request, real)) in zip(messages, answers).enumerated() where request.address == definition.address {
                switch real {
                case .skipped, .failed: continue  // The part got nothing, or nobody knows.
                case .ok, .altered, .refused, .struck: break
                }
                compared += 1
                var start = part.pointer
                if case .write(let bytes) = request.direction, let number = bytes.first { start = number }
                let simulated = switch request.direction {
                case .write(let bytes): part.write(bytes)
                case .read(let count): part.read(count)
                }
                guard let expected = real.bytes, let got = simulated.bytes else {
                    if (real.bytes == nil) != (simulated.bytes == nil) {
                        report(.init(entry: index + 1, message: message, start: start, kind: .outcome(realSucceeded: real.bytes != nil)))
                    }
                    break  // On the bus, the rest of the transfer isn't carried out.
                }
                for (offset, pair) in zip(expected, got).enumerated() where pair.0 != pair.1 {
                    let number = start &+ UInt8(truncatingIfNeeded: offset)
                    let isExpected = part.isResult(number) || varies[Int(number)]
                    report(.init(entry: index + 1, message: message, start: start, kind: .byte(register: number, real: pair.0, simulated: pair.1, isExpected: isExpected)))
                }
            }
        }
        return (count, compared)
    }
}
