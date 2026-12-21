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

    public let kind: Kind
    public let trigger: Trigger
    public let seconds: Int?
    /// How long each request waits, for `delay` only (docs/27 chapter 10).
    public let delayMilliseconds: Int?

    public static let delayRange = 1...10_000
    public static let defaultDelayMilliseconds = 100

    public init(kind: Kind, trigger: Trigger = .immediate, seconds: Int? = nil, delayMilliseconds: Int? = nil) {
        self.kind = kind
        self.trigger = trigger
        self.seconds = seconds
        self.delayMilliseconds = delayMilliseconds
    }

    /// Apply the default duration only to faults that can expire.
    public func validated() throws -> Self {
        guard trigger == .immediate || trigger.count >= 1 else {
            throw DriverControl.Failure("the trigger count must be positive")
        }
        guard kind == .delay || delayMilliseconds == nil else {
            throw DriverControl.Failure("delayMilliseconds is for delay only")
        }
        if kind == .powerCut {
            guard seconds == nil else { throw DriverControl.Failure("powerCut takes no duration") }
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

    private enum CodingKeys: CodingKey { case kind, afterWrites, afterFlushes, seconds, delayMilliseconds }

    /// Unknown keys and nulls are refused: a misspelt trigger must not arm an immediate power cut.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let names = Set(try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue))
        let unknown = names.subtracting(["kind", "afterWrites", "afterFlushes", "seconds", "delayMilliseconds"])
        guard unknown.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "unknown key \(unknown.sorted().joined(separator: ", "))"))
        }
        for key in [CodingKeys.afterWrites, .afterFlushes, .seconds, .delayMilliseconds] where c.contains(key) {
            guard try !c.decodeNil(forKey: key) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "null is not allowed")
            }
        }
        kind = try c.decode(Kind.self, forKey: .kind)
        seconds = try c.decodeIfPresent(Int.self, forKey: .seconds)
        delayMilliseconds = try c.decodeIfPresent(Int.self, forKey: .delayMilliseconds)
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
