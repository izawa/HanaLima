import Foundation
import NetworkKit

/// A track of a scenario to draw, with no more points than anyone can see.
public struct ScenarioCurve: Equatable, Sendable, Identifiable {
    static let stretches = 200

    public let id: Int
    /// As in "ap → phone".
    public let name: String
    public let points: [LossScenario.Point]
    public let variation: Double

    /// Where the loss may be at a point.
    public func band(_ point: LossScenario.Point) -> ClosedRange<Double> {
        max(point.dB - variation, LossTable.range.lowerBound)...min(point.dB + variation, LossTable.range.upperBound)
    }

    public static func all(of draft: ScenarioDraft) -> [ScenarioCurve] {
        let end = draft.tracks.compactMap(\.points.last?.tenths).max() ?? 0
        return zip(1..., draft.tracks).map { number, track in
            var points = track.points
            // Its last loss holds until the scenario is over.
            if let last = points.last, last.tenths < end { points.append(.init(tenths: end, dB: last.dB)) }
            return ScenarioCurve(id: number, name: "\(track.from) \(track.isOneWay ? "→" : "↔") \(track.to)", points: thinned(points), variation: track.variation)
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
