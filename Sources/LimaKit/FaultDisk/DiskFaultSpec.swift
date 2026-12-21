import Foundation

/// One fault to arm. The wire format keeps the trigger beside the kind and duration.
public struct DiskFaultSpec: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case ioError, hold, powerCut, delay
    }

    public enum Trigger: Equatable, Sendable {
        case immediate
        case afterWrites(Int)
        case afterFlushes(Int)

        var count: Int {
            switch self {
            case .immediate: 0
            case .afterWrites(let n), .afterFlushes(let n): n
            }
        }
    }

    /// For `powerCut` only (docs/27 chapter 13): from arming until the cut, flushes succeed without
    /// writing back. At the cut, keep the 4 KiB blocks the seed picks and drop the rest.
    public struct LieOnFlush: Codable, Equatable, Sendable {
        public let keepPercent: Int
        public let seed: UInt32?

        public static let keepRange = 0...99

        public init(keepPercent: Int = 0, seed: UInt32? = nil) {
            self.keepPercent = keepPercent
            self.seed = seed
        }

        private enum CodingKeys: CodingKey { case keepPercent, seed }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            try requireKeys(try decoder.container(keyedBy: AnyKey.self), ["keepPercent", "seed"])
            for key in [CodingKeys.keepPercent, .seed] where c.contains(key) {
                guard try !c.decodeNil(forKey: key) else {
                    throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "null is not allowed")
                }
            }
            keepPercent = try c.decodeIfPresent(Int.self, forKey: .keepPercent) ?? 0
            seed = try c.decodeIfPresent(UInt32.self, forKey: .seed)
        }

        func validated() throws {
            guard Self.keepRange.contains(keepPercent) else { throw DriverControl.Failure("keepPercent must be 0–99") }
            guard (keepPercent == 0) == (seed == nil) else {
                throw DriverControl.Failure(keepPercent == 0 ? "seed is for keepPercent 1–99 only" : "keepPercent needs a seed")
            }
            // Picking blocks to keep comes in stage 8B.
            guard keepPercent == 0 else { throw DriverControl.Failure("keepPercent is not supported yet") }
        }
    }

    public let kind: Kind
    public let trigger: Trigger
    public let seconds: Int?
    /// How long each request waits, for `delay` only (docs/27 chapter 10).
    public let delayMilliseconds: Int?
    public let lieOnFlush: LieOnFlush?

    public static let delayRange = 1...10_000
    public static let defaultDelayMilliseconds = 100

    public init(kind: Kind, trigger: Trigger = .immediate, seconds: Int? = nil, delayMilliseconds: Int? = nil,
                lieOnFlush: LieOnFlush? = nil) {
        self.kind = kind
        self.trigger = trigger
        self.seconds = seconds
        self.delayMilliseconds = delayMilliseconds
        self.lieOnFlush = lieOnFlush
    }

    /// Status and event lines carry `lieOnFlush` beside `fault`, so an app that predates it can
    /// still read them (this type refuses unknown keys).
    public var withoutLie: Self {
        Self(kind: kind, trigger: trigger, seconds: seconds, delayMilliseconds: delayMilliseconds)
    }

    public func with(_ lie: LieOnFlush?) -> Self {
        Self(kind: kind, trigger: trigger, seconds: seconds, delayMilliseconds: delayMilliseconds, lieOnFlush: lie)
    }

    /// Apply the default duration only to faults that can expire.
    public func validated() throws -> Self {
        guard trigger == .immediate || trigger.count >= 1 else {
            throw DriverControl.Failure("the trigger count must be positive")
        }
        guard kind == .delay || delayMilliseconds == nil else {
            throw DriverControl.Failure("delayMilliseconds is for delay only")
        }
        guard kind == .powerCut || lieOnFlush == nil else { throw DriverControl.Failure("lieOnFlush is for powerCut only") }
        if kind == .powerCut {
            guard seconds == nil else { throw DriverControl.Failure("powerCut takes no duration") }
            if let lieOnFlush {
                // Firing at once would leave no time to lie.
                guard trigger != .immediate else { throw DriverControl.Failure("lieOnFlush needs afterWrites or afterFlushes") }
                try lieOnFlush.validated()
            }
            return self
        }
        let duration = seconds ?? 30
        guard (1...300).contains(duration) else { throw DriverControl.Failure("seconds must be 1–300") }
        var delay: Int?
        if kind == .delay {
            delay = delayMilliseconds ?? Self.defaultDelayMilliseconds
            guard Self.delayRange.contains(delay!) else { throw DriverControl.Failure("delayMilliseconds must be 1–10000") }
        }
        return Self(kind: kind, trigger: trigger, seconds: duration, delayMilliseconds: delay)
    }

    private enum CodingKeys: CodingKey { case kind, afterWrites, afterFlushes, seconds, delayMilliseconds, lieOnFlush }

    /// Unknown keys and nulls are refused: a misspelt trigger must not arm an immediate power cut.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let names = Set(try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue))
        let unknown = names.subtracting(["kind", "afterWrites", "afterFlushes", "seconds", "delayMilliseconds", "lieOnFlush"])
        guard unknown.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "unknown key \(unknown.sorted().joined(separator: ", "))"))
        }
        for key in [CodingKeys.afterWrites, .afterFlushes, .seconds, .delayMilliseconds, .lieOnFlush] where c.contains(key) {
            guard try !c.decodeNil(forKey: key) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "null is not allowed")
            }
        }
        kind = try c.decode(Kind.self, forKey: .kind)
        seconds = try c.decodeIfPresent(Int.self, forKey: .seconds)
        delayMilliseconds = try c.decodeIfPresent(Int.self, forKey: .delayMilliseconds)
        lieOnFlush = try c.decodeIfPresent(LieOnFlush.self, forKey: .lieOnFlush)
        let writes = try c.decodeIfPresent(Int.self, forKey: .afterWrites)
        let flushes = try c.decodeIfPresent(Int.self, forKey: .afterFlushes)
        switch (writes, flushes) {
        case (nil, nil): trigger = .immediate
        case (let n?, nil): trigger = .afterWrites(n)
        case (nil, let n?): trigger = .afterFlushes(n)
        case (_?, _?):
            throw DecodingError.dataCorruptedError(forKey: .afterFlushes, in: c, debugDescription: "only one trigger is allowed")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(seconds, forKey: .seconds)
        try c.encodeIfPresent(delayMilliseconds, forKey: .delayMilliseconds)
        try c.encodeIfPresent(lieOnFlush, forKey: .lieOnFlush)
        switch trigger {
        case .immediate: break
        case .afterWrites(let n): try c.encode(n, forKey: .afterWrites)
        case .afterFlushes(let n): try c.encode(n, forKey: .afterFlushes)
        }
    }
}

/// Any key, to list or reject keys a container doesn't know.
struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}
