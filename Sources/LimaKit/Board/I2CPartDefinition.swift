import Foundation

/// An I2C part that a person describes (docs/33): a table of one-byte registers, or of commands,
/// and the values it measures. People write it as YAML; a board definition keeps it as JSON.
public struct I2CPartDefinition: Codable, Equatable, Sendable {
    public struct Register: Codable, Equatable, Sendable {
        /// The number of the first byte. The others follow it.
        public var at: UInt8
        public var name: String
        /// After power-up and after a reset.
        public var bytes: [UInt8]
        /// The bits the guest can change, for each byte. Nil: none.
        public var writable: [UInt8]?
        /// Writing this resets the part.
        public var resetOn: UInt8?
        public var measure: Measure?
        /// Two parts of the same kind needn't have the same bytes here: only for `differences`.
        public var varies: Bool?
    }

    /// The bits of a register that make the part measure. Until it has, the guest reads the bytes
    /// of the registers instead of the values.
    public struct Measure: Codable, Equatable, Sendable {
        public var mask: UInt8
        /// Measures once, then the bits are 0 again.
        public var once: [UInt8]?
        /// Measures all the time, from the start if the register's own byte says so.
        public var always: [UInt8]?
    }

    public struct Value: Codable, Equatable, Sendable {
        public enum Format: String, Codable, Sendable { case u8, u16be, u16le, s16be, s16le, u24be }

        /// Bits of a register the guest can write. While they are all 0 as the part is told to
        /// measure, it leaves this value out, and the guest reads the register's own bytes.
        public struct Enable: Codable, Equatable, Sendable {
            public var at: UInt8
            public var mask: UInt8
        }

        public var name: String
        public var unit: String
        /// The register of its first byte, or its place in the response to a read.
        public var at: UInt8
        public var format: Format
        /// To the left, after scale and offset.
        public var shift: Int?
        public var min: Double
        public var max: Double
        public var initial: Double
        public var scale: Double
        public var offset: Double
        public var enabledBy: Enable?

        /// What there is room for, before the shift.
        private var room: ClosedRange<Double> {
            let bits = format.size * 8 - (shift ?? 0)
            return format.isSigned ? -Double(1 << (bits - 1))...Double(1 << (bits - 1)) - 1 : 0...Double(1 << bits) - 1
        }

        private func unlimited(_ value: Double, _ factor: Factor) -> Double { (factor.applied(to: value * scale) + offset).rounded() }

        func fits(_ value: Double, factor: Factor) -> Bool { room.contains(unlimited(value, factor)) }

        /// What the part counts for a value, before the shift. It stops at the end of the room, as a BH1750 does.
        private func count(_ value: Double, _ factor: Factor) -> Double {
            Swift.min(Swift.max(unlimited(value, factor), room.lowerBound), room.upperBound)
        }

        func bytes(_ value: Double, factor: Factor = Factor()) -> [UInt8] {
            let raw = Int(count(value, factor)) << (shift ?? 0)
            let bigEndian = (0..<format.size).reversed().map { UInt8(truncatingIfNeeded: raw >> ($0 * 8)) }
            return format.isLittleEndian ? bigEndian.reversed() : bigEndian
        }

        /// What the bytes say. Nil when the part can't have measured it: a fault changed them, or there is no value there yet.
        func value(_ bytes: [UInt8], factor: Factor = Factor()) -> Double? {
            guard bytes.count == format.size else { return nil }
            let raw = (format.isLittleEndian ? bytes.reversed() : bytes).reduce(0) { $0 << 8 | Int($1) }
            let signed = format.isSigned && raw >> (bytes.count * 8 - 1) == 1 ? raw - (1 << (bytes.count * 8)) : raw
            guard signed & ((1 << (shift ?? 0)) - 1) == 0 else { return nil }
            let counted = Double(signed >> (shift ?? 0)), ends = [count(min, factor), count(max, factor)].sorted()
            guard (ends[0]...ends[1]).contains(counted) else { return nil }
            return Swift.min(Swift.max((counted - offset) / factor.applied(to: scale), min), max)
        }
    }

    public var name: String
    /// 7 bits.
    public var address: UInt8
    /// What the simulation doesn't do, for people.
    public var notes: String?
    /// Empty for a part with commands.
    public var registers: [Register]
    public var values: [Value]?
    public var commandSet: CommandSet?

    func register(at number: UInt8) -> Register? {
        registers.first { $0.at <= number && Int(number) < Int($0.at) + $0.bytes.count }
    }

    func value(at number: UInt8) -> Value? {
        values?.first { $0.at <= number && Int(number) < Int($0.at) + $0.format.size }
    }

    /// What is wrong, and where: `registers[2].bytes`.
    public struct Problem: Error, Equatable, Sendable, CustomStringConvertible {
        public enum Reason: Equatable, Sendable {
            case syntax(String), missing, unknownKey
            /// Bytes and register numbers are written 0x20: a bare 20 could be meant either way.
            case notHexadecimal, notANumber
            case version, badText, badAddress, badCount, outOfRange, duplicate
            case noSuchRegister, writableRegister, badMeasure, badCommand
        }
        public let place: String
        public let reason: Reason
        public var description: String { "\(place): \(reason)" }
    }

    /// The addresses that I2C doesn't reserve.
    static let addresses: ClosedRange<UInt8> = 0x08...0x77
    static let maxValues = 16

    private static func isText(_ text: String, _ length: ClosedRange<Int>) -> Bool {
        length.contains(text.count) && !text.unicodeScalars.contains { $0.properties.generalCategory == .control && $0 != "\n" }
    }
    static func isName(_ text: String) -> Bool { isText(text, 1...64) && !text.contains("\n") }

    func validate() throws(Problem) {
        func check(_ isRight: Bool, _ place: String, _ reason: Problem.Reason) throws(Problem) {
            guard isRight else { throw Problem(place: place, reason: reason) }
        }
        try check(Self.isName(name), "name", .badText)
        try check(Self.addresses.contains(address), "address", .badAddress)
        try check(Self.isText(notes ?? "", 0...2000), "notes", .badText)
        try check(registers.isEmpty == (commandSet != nil), "registers", .badCount)
        try commandSet?.validate()

        /// The bits the guest can change.
        var defined: [UInt8: UInt8] = [:]
        for (index, register) in registers.enumerated() {
            let place = "registers[\(index)]"
            try check(Self.isName(register.name), "\(place).name", .badText)
            try check(!register.bytes.isEmpty && Int(register.at) + register.bytes.count <= 0x100, "\(place).bytes", .badCount)
            try check(register.writable.map { $0.count == register.bytes.count } ?? true, "\(place).writable", .badCount)
            for offset in register.bytes.indices {
                try check(defined.updateValue(register.writable?[offset] ?? 0, forKey: register.at + UInt8(offset)) == nil, "\(place).at", .duplicate)
            }
            try check(register.resetOn == nil || register.bytes.count == 1, "\(place).resetOn", .badCount)
            guard let measure = register.measure else { continue }
            let once = measure.once ?? [], always = measure.always ?? [], commands = once + always
            try check(register.bytes.count == 1 && registers.count { $0.measure != nil } == 1, "\(place).measure", .badCount)
            try check(!commands.isEmpty && Set(commands).count == commands.count && !once.contains(0) && commands.allSatisfy { $0 & ~measure.mask == 0 }
                      && measure.mask & ~(register.writable?[0] ?? 0) == 0
                      // It begins with no single measurement, and with 0 after one it isn't measuring.
                      && !once.contains(register.bytes[0] & measure.mask) && (once.isEmpty || !always.contains(0)), "\(place).measure", .badMeasure)
        }

        try check((values ?? []).count <= Self.maxValues, "values", .badCount)
        if let commandSet { defined = Dictionary(uniqueKeysWithValues: commandSet.response.indices.map { (UInt8($0), 0) }) }
        let factor = commandSet.map(\.smallestFactor) ?? Factor()
        try check(values?.isEmpty != false || factor != nil, "commands", .badMeasure)
        var used: Set<UInt8> = [], names: Set<String> = []
        for (index, value) in (values ?? []).enumerated() {
            let place = "values[\(index)]"
            try check(Self.isName(value.name), "\(place).name", .badText)
            try check(names.insert(value.name).inserted, "\(place).name", .duplicate)
            try check(Self.isText(value.unit, 0...16) && !value.unit.contains("\n"), "\(place).unit", .badText)
            try check((0..<value.format.size * 8).contains(value.shift ?? 0), "\(place).shift", .outOfRange)
            try check([value.min, value.max, value.initial, value.scale, value.offset].allSatisfy(\.isFinite) && value.scale != 0, place, .notANumber)
            try check(value.min < value.max && (value.min...value.max).contains(value.initial), "\(place).initial", .outOfRange)
            if let enable = value.enabledBy {
                try check(registers.contains { $0.measure != nil } && enable.mask != 0 && enable.mask & ~(defined[enable.at] ?? 0) == 0, "\(place).enabledBy", .badMeasure)
            }
            // It is a straight line, so what lies between the two fits too. With a larger factor it may not.
            try check([value.min, value.max].allSatisfy { value.fits($0, factor: factor ?? Factor()) }, "\(place).format", .outOfRange)
            for offset in 0..<value.format.size {
                let number = UInt8(exactly: Int(value.at) + offset)
                try check(number.map { defined[$0] != nil } ?? false, "\(place).at", .noSuchRegister)
                try check(defined[number!] == 0, "\(place).at", .writableRegister)
                try check(used.insert(number!).inserted, "\(place).at", .duplicate)
            }
        }
    }
}

// What the simulated parts of both kinds do with `measured`, in the order of `values`.
extension I2CPartDefinition {
    func status(_ measured: [Double]) -> BoardStatus.Part {
        .init(address: address, name: name, values: zip(values ?? [], measured).map {
            .init(name: $0.name, unit: $0.unit, min: $0.min, max: $0.max, value: $1)
        })
    }

    func set(_ value: Double, of name: String, in measured: inout [Double]) throws {
        guard let index = values?.firstIndex(where: { $0.name == name }) else {
            throw BoardDefinition.Failure("\(self.name) has no value \(name.debugDescription)")
        }
        let range = values![index].min...values![index].max
        guard range.contains(value) else { throw BoardDefinition.Failure("\(value) is outside the range of \(name.debugDescription), \(range)") }
        measured[index] = value
    }
}

extension I2CPartDefinition.Value.Format {
    var size: Int {
        switch self {
        case .u8: 1
        case .u16be, .u16le, .s16be, .s16le: 2
        case .u24be: 3
        }
    }
    var isSigned: Bool { self == .s16be || self == .s16le }
    var isLittleEndian: Bool { self == .u16le || self == .s16le }
}
