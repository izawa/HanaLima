import AppKit

/// The part of a stretch of time, in nanoseconds, that a view shows.
@MainActor @Observable
final class TimeAxis {
    private(set) var bounds: ClosedRange<Double> = 0...1
    private(set) var from = 0.0
    private(set) var span: Double
    /// The end of the bounds stays in sight as they grow.
    private(set) var follows: Bool
    /// The smallest span: a few events or bits.
    private let least: Double

    var to: Double { from + span }

    init(span: Double, least: Double, follows: Bool) {
        self.span = span
        self.least = least
        self.follows = follows
    }

    func setBounds(_ new: ClosedRange<Double>) {
        guard new != bounds else { return }
        bounds = new
        if follows { from = new.upperBound - span } else { move(to: from) }
    }

    func showAll() {
        span = max(bounds.upperBound - bounds.lowerBound, least)
        from = bounds.lowerBound
    }

    func followEnd() {
        follows = true
        from = bounds.upperBound - span
    }

    /// Keeps a time in sight.
    func show(_ time: Double) {
        follows = false
        if !(from...to).contains(time) { move(to: time - span / 2) }
    }

    func pan(by time: Double) {
        move(to: from + time)
        follows = to >= bounds.upperBound - 1  // rounding
    }

    /// `anchor` stays where it is, unless that is the end being followed.
    func zoom(by factor: Double, around anchor: Double? = nil) {
        let anchor = follows ? bounds.upperBound : anchor ?? from + span / 2
        let new = min(max(span * factor, least), max(bounds.upperBound - bounds.lowerBound, least))
        let start = anchor - (anchor - from) * new / span
        span = new
        move(to: start)
    }

    private func move(to start: Double) {
        from = max(min(start, bounds.upperBound - span), min(bounds.lowerBound, bounds.upperBound - span))
    }
}

/// Draws things over time, below a ruler. Scrolls sideways and zooms with the trackpad, or with
/// Command and the wheel.
class TimeAxisView: NSView {
    static let rulerHeight: CGFloat = 18
    var axis: TimeAxis
    /// Space for names.
    let left: CGFloat

    init(axis: TimeAxis, left: CGFloat) {
        self.axis = axis
        self.left = left
        super.init(frame: .zero)
        clipsToBounds = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var width: CGFloat { max(bounds.width - left, 1) }
    func x(_ time: Double) -> CGFloat { left + (time - axis.from) / axis.span * width }
    func time(_ x: CGFloat) -> Double { axis.from + (x - left) / width * axis.span }
    var timePerPoint: Double { axis.span / width }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaX, step = event.hasPreciseScrollingDeltas ? 1.0 : 10
        if event.modifierFlags.contains(.command) {
            axis.zoom(by: exp(-event.scrollingDeltaY * step / 100), around: time(convert(event.locationInWindow, from: nil).x))
        } else if abs(delta) > abs(event.scrollingDeltaY) {
            axis.pan(by: -delta * step * timePerPoint)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func magnify(with event: NSEvent) {
        axis.zoom(by: 1 / max(1 + event.magnification, 0.1), around: time(convert(event.locationInWindow, from: nil).x))
    }

    func drawRuler() {
        let rough = timePerPoint * 90, power = pow(10, floor(log10(rough)))
        let step = [1, 2, 5, 10].map { $0 * power }.first { $0 >= rough } ?? rough
        NSColor.separatorColor.setFill()
        NSRect(x: left, y: Self.rulerHeight - 1, width: width, height: 1).fill()
        var tick = (axis.from / step).rounded(.up) * step
        while tick <= axis.to {
            NSRect(x: x(tick), y: Self.rulerHeight - 5, width: 1, height: 4).fill()
            if tick >= 0 { draw(TimeText.point(tick, step: step), at: NSPoint(x: x(tick) + 3, y: 2), .secondaryLabelColor) }
            tick += step
        }
    }

    func draw(_ text: String, at point: NSPoint, _ color: NSColor = .labelColor) {
        text.draw(at: point, withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular), .foregroundColor: color])
    }

    /// Only if there is room for it.
    func draw(_ text: String, centeredIn rect: NSRect, _ color: NSColor = .labelColor) {
        let size = text.size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)])
        if size.width + 2 <= rect.width { draw(text, at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), color) }
    }
}

enum TimeText {
    /// How long something is.
    static func length(_ nanoseconds: Double) -> String {
        let (value, unit) = scale(nanoseconds)
        return (nanoseconds / value).formatted(.number.precision(.significantDigits(1...4)).grouping(.never)) + " " + unit
    }

    /// A point in time, exact to a step.
    static func point(_ nanoseconds: Double, step: Double) -> String {
        let (value, unit) = nanoseconds >= 1e9 ? (1e9, "s") : scale(max(nanoseconds, step))
        let digits = max(0, Int((-log10(step / value)).rounded(.up)))
        return String(format: "%.\(digits)f \(unit)", nanoseconds / value)
    }

    private static func scale(_ nanoseconds: Double) -> (Double, String) {
        switch abs(nanoseconds) {
        case 1e9...: (1e9, "s")
        case 1e6...: (1e6, "ms")
        case 1e3...: (1e3, "µs")
        default: (1, "ns")
        }
    }
}
