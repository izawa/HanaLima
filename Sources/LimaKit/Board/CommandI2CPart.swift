/// A simulated part without registers, after a person's definition. Like `DefinedI2CPart` it
/// refuses what the definition doesn't tell of. It measures as long as the real part, but never
/// makes the guest wait: who reads too early gets the values from before, as from the real one.
struct CommandI2CPart: Sendable {
    let definition: I2CPartDefinition
    private let set: I2CPartDefinition.CommandSet
    private(set) var state: I2CCommandState
    /// What the part would measure now, in the order of the definition.
    private(set) var measured: [Double]
    /// What a read returns.
    private var result: [UInt8]

    /// From a validated definition.
    init(_ definition: I2CPartDefinition, _ set: I2CPartDefinition.CommandSet) {
        self.definition = definition
        self.set = set
        state = I2CCommandState(set)
        measured = (definition.values ?? []).map(\.initial)
        result = set.response
    }

    /// What it measured up to now stays.
    mutating func set(_ value: Double, of name: String, time: UInt64) throws {
        advance(to: time)
        try definition.set(value, of: name, in: &measured)
    }

    mutating func write(_ bytes: [UInt8], time: UInt64) -> I2CAnswer {
        advance(to: time)
        guard let byte = bytes.first else { return .ok([]) }
        guard bytes.count == 1, let command = set.command(byte), state.perform(command, byte: byte, at: time) == nil else { return .refused(byte: nil) }
        if state.factor == nil { result = set.response }
        return .ok([])
    }

    mutating func read(_ count: Int, time: UInt64) -> I2CAnswer {
        advance(to: time)
        return count == result.count ? .ok(result) : .refused(byte: nil)
    }

    private mutating func advance(to time: UInt64) {
        guard state.advance(to: time), let factor = state.factor else { return }
        for (value, number) in zip(definition.values ?? [], measured) {
            guard let bytes = value.bytes(number, factor: factor) else { continue }
            result.replaceSubrange(Int(value.at)..<Int(value.at) + bytes.count, with: bytes)
        }
    }
}
