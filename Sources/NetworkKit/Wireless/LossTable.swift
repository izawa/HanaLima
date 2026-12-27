import Foundation

/// How much weaker a signal arrives than it left, in dB at `RadioModel.referenceFrequency`, for each pair of NICs and each direction.
public struct LossTable: Equatable, Sendable {
    public struct Direction: Hashable, Codable, Sendable {
        public var from: UUID
        public var to: UUID
        public init(from: UUID, to: UUID) { self.from = from; self.to = to }
        public var reversed: Direction { Direction(from: to, to: from) }
    }

    public struct Change: Equatable, Codable, Sendable {
        public var direction: Direction
        /// Nil goes back to the default.
        public var dB: Double?
        public init(_ direction: Direction, dB: Double?) { self.direction = direction; self.dB = dB }
    }

    public struct OutOfRange: Error, Equatable {}

    public static let range = 0.0...200.0

    public private(set) var defaultLoss: Double
    public private(set) var losses: [Direction: Double] = [:]

    public init() { defaultLoss = 50 }

    public init(defaultLoss: Double) throws(OutOfRange) {
        guard Self.range.contains(defaultLoss) else { throw OutOfRange() }
        self.defaultLoss = defaultLoss
    }

    public subscript(from: UUID, to: UUID) -> Double { losses[Direction(from: from, to: to)] ?? defaultLoss }

    /// Makes all the changes, or none when one of them is out of range.
    public mutating func apply(_ changes: [Change]) throws(OutOfRange) {
        guard changes.allSatisfy({ $0.dB.map(Self.range.contains) ?? true }) else { throw OutOfRange() }
        for change in changes { losses[change.direction] = change.dB }
    }
}
