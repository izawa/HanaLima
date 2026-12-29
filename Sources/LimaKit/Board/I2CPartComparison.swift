import Foundation

/// A recording of a real part against a person's definition of it (docs/33, chapter 8), so that
/// it can be shown: the same difference counts as one, however often it came.
public struct I2CPartComparison: Equatable, Sendable, Identifiable {
    public struct Row: Equatable, Sendable, Identifiable {
        public let id: Int
        /// The first time.
        public let first: I2CPartDifference
        public let request: I2CMessage
        /// Of the register or command in question, if the definition has it.
        public let register: String?
        public internal(set) var count = 1
    }

    public let name: String
    public let address: UInt8
    /// What it is asked is a command, not a register.
    public let hasCommands: Bool
    /// How many messages of the recording are for it, and how many of those could be compared:
    /// of the others it isn't known what the part would have answered.
    public let messages: Int, compared: Int
    static let maxRows = 1000

    /// How often there was a difference that `rows` has no room for.
    public let omitted: Int
    /// What is wrong with the definition, unless the simulation is meant to refuse it.
    public let rows: [Row]
    /// The names of registers, or for a part with commands of values, where two parts of the kind needn't be the same, and weren't.
    public let expected: [String]

    public var id: UInt8 { address }

    fileprivate init(_ part: I2CPartDefinition, _ recording: BoardRecording) throws {
        enum Key: Hashable {
            case byte(register: UInt8, real: UInt8, simulated: UInt8)
            /// `start` is nil for a write without data, which is about no register.
            case outcome(start: UInt8?, isRead: Bool, length: Int, realSucceeded: Bool)
        }
        var known: [Key: Int] = [:], rows: [Row] = [], varied: Set<UInt8> = [], omitted = 0, expected: [String] = []
        (messages, compared) = try recording.compare(with: part) { difference in
            guard case .i2c(let messages, _) = recording.entries[difference.entry - 1].item else { return }
            let request = messages[difference.message], name: String?, key: Key
            switch difference.kind {
            case .byte(let register, _, _, isExpected: true):
                if varied.insert(register).inserted, let name = part.byteName(register), !expected.contains(name) { expected.append(name) }
                return
            case .byte(let register, let real, let simulated, isExpected: false):
                (name, key) = (part.byteName(register), .byte(register: register, real: real, simulated: simulated))
            case .outcome(let realSucceeded):
                let (isRead, length) = switch request.direction {
                case .read(let count): (true, count)
                case .write(let bytes): (false, bytes.count)
                }
                let number = isRead || length > 0 ? difference.start : nil
                name = number.flatMap { number in part.commandSet.map { isRead ? nil : $0.command(number)?.name } ?? part.register(at: number)?.name }
                key = .outcome(start: number, isRead: isRead, length: length, realSucceeded: realSucceeded)
            }
            if let index = known[key] {
                rows[index].count += 1
            } else if rows.count == Self.maxRows {
                omitted += 1
            } else {
                known[key] = rows.count
                rows.append(Row(id: rows.count, first: difference, request: request, register: name))
            }
        }
        hasCommands = part.commandSet != nil
        (name, address, self.rows, self.omitted, self.expected) = (part.name, part.address, rows, omitted, expected)
    }
}

extension I2CPartDefinition {
    /// Of the register that a byte came from, or of the value in the response of a part with commands.
    fileprivate func byteName(_ number: UInt8) -> String? {
        commandSet == nil ? register(at: number)?.name : value(at: number)?.name
    }
}

extension BoardRecording {
    /// For each defined part of the board that the guest talked to meanwhile, simulated or real now.
    public func comparisons(with board: BoardDefinition) throws -> [I2CPartComparison] {
        try (board.parts ?? []).map { try I2CPartComparison($0, self) }.filter { $0.messages > 0 }
    }
}
