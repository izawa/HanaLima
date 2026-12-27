import Foundation
import NetworkKit

/// A track of a scenario to draw.
public struct ScenarioCurve: Equatable, Sendable, Identifiable {
    static let stretches = 200

    public let id: Int
    /// As in "ap → phone".
    public let name: String
    public let points: [LossScenario.Point]
    public let variation: Double

    /// Where the loss may be at a time in seconds, with straight lines between.
    public struct Band: Equatable, Sendable {
        public let seconds: Double
        public let range: ClosedRange<Double>
    }

    /// Empty for a loss that doesn't vary. It bends at the points, and where an edge meets what a loss can be.
    public var bands: [Band] {
        guard variation > 0 else { return [] }
        let limits = LossTable.range
        func band(_ tenths: Double, _ dB: Double) -> Band {
            Band(seconds: tenths / 10, range: max(dB - variation, limits.lowerBound)...min(dB + variation, limits.upperBound))
        }
        return points.prefix(1).map { band(Double($0.tenths), $0.dB) } + zip(points, points.dropFirst()).flatMap { a, b in
            let bends = [limits.lowerBound + variation, limits.upperBound - variation].filter { min(a.dB, b.dB) < $0 && $0 < max(a.dB, b.dB) }
                .map { (part: ($0 - a.dB) / (b.dB - a.dB), dB: $0) }.sorted { $0.part < $1.part }
            return bends.map { band(Double(a.tenths) + $0.part * Double(b.tenths - a.tenths), $0.dB) } + [band(Double(b.tenths), b.dB)]
        }
    }

    /// The loss as drawn at a time in seconds. At a jump it is the one after.
    public func loss(at seconds: Double) -> Double? {
        let tenths = seconds * 10
        guard let after = points.firstIndex(where: { Double($0.tenths) > tenths }) else { return points.last?.dB }
        guard after > 0 else { return points.first?.dB }
        let a = points[after - 1], b = points[after]
        return a.dB + (b.dB - a.dB) * (tenths - Double(a.tenths)) / Double(b.tenths - a.tenths)
    }

    /// With no more points than anyone can see when all of it is drawn at once.
    public var overview: ScenarioCurve { ScenarioCurve(id: id, name: name, points: Self.thinned(points), variation: variation) }

    /// What there is to draw between two times in seconds, up to the next point on either side.
    public func part(in range: ClosedRange<Double>) -> ScenarioCurve {
        let first = points.lastIndex { Double($0.tenths) <= range.lowerBound * 10 } ?? 0
        let next = points.first { Double($0.tenths) >= range.upperBound * 10 }?.tenths ?? .max
        // With both points of a jump there.
        let last = points.lastIndex { $0.tenths <= next } ?? -1
        return ScenarioCurve(id: id, name: name, points: first <= last ? Array(points[first...last]) : [], variation: variation)
    }

    /// The seconds to draw at a time of a running scenario. Of a long one only a stretch, so that
    /// things move at a pace to follow: the time stays at one place in it while the curves go by,
    /// with a little of what comes next, but at the start and the end it is the time that moves.
    public static func window(at seconds: Double, of duration: Double) -> ClosedRange<Double> {
        let width = 60.0, ahead = 15.0
        guard duration > width else { return 0...duration }
        let start = min(max(seconds - (width - ahead), 0), duration - width)
        return start...(start + width)
    }

    public static func all(of draft: ScenarioDraft) -> [ScenarioCurve] {
        let end = draft.tracks.compactMap(\.points.last?.tenths).max() ?? 0
        return zip(1..., draft.tracks).map { number, track in
            var points = track.points
            // Its last loss holds until the scenario is over.
            if let last = points.last, last.tenths < end { points.append(.init(tenths: end, dB: last.dB)) }
            return ScenarioCurve(id: number, name: "\(track.from) \(track.isOneWay ? "→" : "↔") \(track.to)", points: points, variation: track.variation)
        }
    }

    /// Of each short stretch of time the first and last points, the highest and the lowest: what is
    /// left out is too narrow to see, and jumps and short breaks stay.
    static func thinned(_ points: [LossScenario.Point]) -> [LossScenario.Point] {
        guard points.count > stretches, let end = points.last?.tenths, end > 0 else { return points }
        return Dictionary(grouping: points.indices) { points[$0].tenths * stretches / (end + 1) }.sorted { $0.key < $1.key }.flatMap { _, stretch in
            let low = stretch.min { points[$0].dB < points[$1].dB }!, high = stretch.max { points[$0].dB < points[$1].dB }!
            return Set([stretch.first!, low, high, stretch.last!]).sorted().map { points[$0] }
        }
    }
}
