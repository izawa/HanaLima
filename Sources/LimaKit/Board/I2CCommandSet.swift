import Foundation

extension I2CPartDefinition {
    /// What a part without registers does (docs/33, chapter 18): writing a command changes what the
    /// next read returns.
    public struct CommandSet: Codable, Equatable, Sendable {
        /// What the guest reads until the part has measured. Reads are exactly this long.
        public var response: [UInt8]
        public var integration: Integration?
        public var commands: [Command]
    }

    /// How long the part collects for one measurement, in its own steps. The time a measurement
    /// takes and the number that comes out are both in proportion to it.
    public struct Integration: Codable, Equatable, Sendable {
        /// After power-up: what `timeMs` and the scale of the values are for.
        public var initial: UInt8
        public var min: UInt8
        public var max: UInt8
    }

    public struct Command: Codable, Equatable, Sendable {
        public enum Action: String, Codable, Sendable { case powerDown, powerOn, reset, once, always, setIntegration }

        /// One byte.
        public var write: [UInt8]
        /// The bits that make it this command; the others are its argument. Nil: all.
        public var mask: [UInt8]?
        public var name: String
        public var action: Action
        /// How long `once` and `always` measure.
        public var timeMs: Double?
        /// How much larger the number is that they give.
        public var gain: Double?
        /// To the left, of an argument.
        public var shift: Int?

        private var bits: UInt8 { mask?.first ?? 0xFF }
        /// The bits of the setting that the command changes.
        var argument: UInt8 { ~bits << UInt8(shift ?? 0) }

        func matches(_ byte: UInt8) -> Bool { write == [byte & bits] }
        func overlaps(_ other: Command) -> Bool { (write[0] ^ other.write[0]) & bits & other.bits == 0 }
        func setting(_ integration: UInt8, to byte: UInt8) -> UInt8 { integration & ~argument | (byte & ~bits) << UInt8(shift ?? 0) }

        /// What is wrong with it, by key.
        fileprivate func problem(_ integration: Integration?) -> (key: String, reason: Problem.Reason)? {
            if write.count != 1 { return ("write", .badCount) }
            if let mask, mask.count != 1 { return ("mask", .badCount) }
            if write[0] & ~bits != 0 { return ("mask", .badCommand) }
            let measures = action == .once || action == .always, sets = action == .setIntegration
            if measures != (timeMs != nil) { return ("timeMs", .badCommand) }
            if let timeMs, !(timeMs > 0 && timeMs <= 60_000) { return ("timeMs", .outOfRange) }
            // With an endless one, 0 times it isn't a number.
            if let gain, !measures || !(gain > 0 && gain <= 1e6) { return ("gain", .badCommand) }
            if shift != nil, !sets { return ("shift", .badCommand) }
            guard sets else { return mask == nil ? nil : ("mask", .badCommand) }
            if integration == nil { return ("action", .badCommand) }
            // The argument is the lowest bits, and all of it has a place in the setting.
            if ~bits == 0 || ~bits & (~bits &+ 1) != 0 { return ("mask", .badCommand) }
            return (0..<8).contains(shift ?? 0) && Int(~bits) << (shift ?? 0) <= 0xFF ? nil : ("shift", .outOfRange)
        }
    }
}

extension I2CPartDefinition {
    /// A fraction, to divide last: what comes out even must not end up beside that.
    struct Factor: Equatable, Sendable {
        var times = 1.0
        var over = 1.0

        func applied(to number: Double) -> Double { number * times / over }
    }
}

extension I2CPartDefinition.CommandSet {
    func command(_ byte: UInt8) -> I2CPartDefinition.Command? { commands.first { $0.matches(byte) } }

    /// By how much a value is larger than with a gain of 1 and the initial setting.
    func factor(_ command: I2CPartDefinition.Command, _ integration: UInt8) -> I2CPartDefinition.Factor {
        self.integration.map { .init(times: (command.gain ?? 1) * Double(integration), over: Double($0.initial)) } ?? .init(times: command.gain ?? 1)
    }

    /// Nanoseconds, never 0: a guest can set the setting to that.
    func time(_ command: I2CPartDefinition.Command, _ integration: UInt8) -> UInt64 {
        let factor = self.integration.map { I2CPartDefinition.Factor(times: Double(integration), over: Double($0.initial)) } ?? .init()
        return max(1, UInt64(factor.applied(to: (command.timeMs ?? 0) * 1e6).rounded(.up)))
    }

    /// Of all that a measurement can have. Nil without a command that measures.
    var smallestFactor: I2CPartDefinition.Factor? {
        commands.filter { $0.timeMs != nil }.map { factor($0, integration?.min ?? 0) }.min { $0.applied(to: 1) < $1.applied(to: 1) }
    }

    func validate() throws(I2CPartDefinition.Problem) {
        func check(_ isRight: Bool, _ place: String, _ reason: I2CPartDefinition.Problem.Reason) throws(I2CPartDefinition.Problem) {
            guard isRight else { throw I2CPartDefinition.Problem(place: place, reason: reason) }
        }
        try check((1...0x100).contains(response.count), "response", .badCount)
        if let integration {
            try check(integration.min > 0 && integration.min <= integration.initial && integration.initial <= integration.max, "integration", .outOfRange)
        }
        try check(!commands.isEmpty && commands.count <= 0x100, "commands", .badCount)
        for (index, command) in commands.enumerated() {
            let place = "commands[\(index)]"
            try check(I2CPartDefinition.isName(command.name), "\(place).name", .badText)
            if let problem = command.problem(integration) { throw I2CPartDefinition.Problem(place: "\(place).\(problem.key)", reason: problem.reason) }
            try check(!commands[..<index].contains(where: command.overlaps), "\(place).write", .duplicate)
        }
    }
}

/// What such a part is doing, without the values: the part itself and the log both follow it.
/// Nothing waits. Each call first catches up with the time, in nanoseconds of any clock.
struct I2CCommandState: Sendable {
    enum Refusal: Equatable, Sendable {
        /// A measurement with a setting outside the range.
        case integration(UInt8)
    }

    private struct Measurement {
        let command: I2CPartDefinition.Command
        /// Nil: the setting is outside the range, and nothing comes of it.
        let factor: I2CPartDefinition.Factor?
        let end: UInt64
        /// The first one since the command.
        let isFirst: Bool
    }

    private let set: I2CPartDefinition.CommandSet
    private let isReal: Bool
    private var isOn = false
    private(set) var integration: UInt8
    private var measurement: Measurement?
    /// Of the values that the guest reads now. Nil: it reads `response`.
    private(set) var factor: I2CPartDefinition.Factor?

    /// `isReal`: it also measures with a setting outside the range. Nothing is known of such values.
    init(_ set: I2CPartDefinition.CommandSet, isReal: Bool = false) {
        self.set = set
        self.isReal = isReal
        integration = set.integration?.initial ?? 0
    }

    /// What the last command asked for hasn't been measured yet.
    var isEarly: Bool { measurement?.isFirst == true }
    /// Nothing is measured and nothing is being measured: every such part returns `response`.
    var isBlank: Bool { factor == nil && measurement == nil }

    /// Whether a measurement has given new values since.
    mutating func advance(to time: UInt64) -> Bool {
        guard let done = measurement, done.end <= time else { return false }
        factor = done.factor ?? (isReal ? nil : factor)
        guard done.command.action == .always else {
            (measurement, isOn) = (nil, false)
            return done.factor != nil
        }
        // All of the ones that follow are alike: only the last one matters.
        let period = set.time(done.command, integration), missed = (time - done.end) / period
        let next = start(done.command, at: done.end + missed * period, isFirst: false)
        measurement = next
        guard missed > 0, isReal || next.factor != nil else { return done.factor != nil }
        factor = next.factor
        return true
    }

    /// After `advance`.
    mutating func perform(_ command: I2CPartDefinition.Command, byte: UInt8, at time: UInt64) -> Refusal? {
        switch command.action {
        case .once, .always:
            guard isInRange else {
                if isReal { (measurement, factor) = (nil, nil) }
                return .integration(integration)
            }
            (measurement, isOn) = (start(command, at: time, isFirst: true), true)
        case .powerDown: (measurement, isOn) = (nil, false)
        case .powerOn: (measurement, isOn) = (nil, true)
        case .reset: if isOn { (measurement, factor) = (nil, nil) }
        case .setIntegration: integration = command.setting(integration, to: byte)
        }
        return nil
    }

    private var isInRange: Bool { self.set.integration.map { ($0.min...$0.max).contains(integration) } ?? true }

    private func start(_ command: I2CPartDefinition.Command, at time: UInt64, isFirst: Bool) -> Measurement {
        Measurement(command: command, factor: isInRange ? set.factor(command, integration) : nil, end: time + set.time(command, integration), isFirst: isFirst)
    }
}
