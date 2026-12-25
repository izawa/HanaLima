import AppKit
import LimaKit
import SwiftUI

/// The events of a board over time: a trace for each GPIO line, and the I2C transfers.
struct BoardTimeline: NSViewRepresentable {
    let monitor: BoardMonitor
    let axis: TimeAxis

    static func height(lines: Int) -> CGFloat { TimeAxisView.rulerHeight + CGFloat(lines + 1) * Canvas.laneHeight + 4 }

    func makeNSView(context: Context) -> Canvas { Canvas(monitor, axis) }

    func updateNSView(_ view: Canvas, context: Context) {
        // Read here, so that SwiftUI calls this when one of them changes.
        _ = (monitor.revision, monitor.selection, monitor.status?.lines.count, axis.from, axis.span)
        view.needsDisplay = true
    }

    final class Canvas: TimeAxisView {
        static let laneHeight: CGFloat = 22
        private let monitor: BoardMonitor
        /// The changes of each line; made again when there are new rows.
        private var lanes: [(initial: Bool?, changes: [LevelChange])] = []
        /// What a line with a fault would read without it, only while it has one.
        private var sources: [[LevelChange]] = []
        private var revision = -1

        init(_ monitor: BoardMonitor, _ axis: TimeAxis) {
            self.monitor = monitor
            super.init(axis: axis, left: 80)
            toolTip = String(localized: "クリックすると、いちばん近い出来事を選びます。Shift を押しながらもう 1 つ選ぶと、時間の差が出ます。ピンチか ⌘ とスクロールで拡大します。")
        }

        private var lineCount: Int { monitor.status?.lines.count ?? 0 }
        /// The lane of a line, or of the transfers above them all, which don't scroll out of sight.
        private func lane(_ line: Int?) -> NSRect {
            NSRect(x: 0, y: Self.rulerHeight + CGFloat(line.map { $0 + 1 } ?? 0) * Self.laneHeight, width: bounds.width, height: Self.laneHeight)
        }

        private func update() {
            guard revision != monitor.revision || lanes.count != lineCount else { return }
            revision = monitor.revision
            let levels = monitor.log.levels(lineCount: lineCount)
            lanes = levels.initial.map { ($0, []) }
            for change in levels.changes { lanes[change.line].changes.append(change) }
            sources = lanes.map { _ in [] }
            for change in monitor.log.sources(lineCount: lineCount) { sources[change.line].append(change) }
        }

        override func draw(_ dirtyRect: NSRect) {
            update()
            NSColor.textBackgroundColor.setFill()
            bounds.fill()
            let log = monitor.log
            guard let first = log.rows.first, let last = log.rows.last else { return drawNames() }
            let start = UInt64(max(axis.from, 0)), end = UInt64(max(axis.to, 0))
            // One more at each side, for what reaches in from there.
            let rows = max(log.firstRow(from: start) - 1, 0)..<min(log.firstRow(from: end) + 1, log.rows.count)
            drawSelection()
            NSGraphicsContext.saveGraphicsState()
            NSRect(x: left, y: 0, width: bounds.width - left, height: bounds.height).clip()
            drawRuler()
            for (line, own) in lanes.enumerated() {
                let span = Double(first.time)...Double(last.time)
                if !sources[line].isEmpty { drawLevels(line, nil, sources[line], in: span, isSource: true) }
                drawLevels(line, own.initial, own.changes, in: span)
            }
            drawEvents(log.rows[rows])
            NSGraphicsContext.restoreGraphicsState()
            drawNames()
        }

        private func drawNames() {
            NSColor.separatorColor.setFill()
            NSRect(x: left - 1, y: 0, width: 1, height: bounds.height).fill()
            let names = ["I2C"] + (monitor.status?.lines.map(\.name) ?? [])
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            for (index, name) in names.enumerated() {
                name.draw(in: lane(index == 0 ? nil : index - 1).insetBy(dx: 6, dy: 4).intersection(NSRect(x: 0, y: 0, width: left - 4, height: bounds.height)),
                          withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
            }
        }

        /// Changes that fall on one point of the screen become a single stroke from 0 to 1.
        private func drawLevels(_ line: Int, _ initial: Bool?, _ changes: [LevelChange], in span: ClosedRange<Double>, isSource: Bool = false) {
            // A source lies a little lower, dashed, so that both can be seen.
            let area = lane(line).offsetBy(dx: 0, dy: isSource ? 2.5 : 0), high = area.minY + 5, low = area.maxY - 4
            var index = changes.partitioningIndex { Double($0.time) > axis.from }
            var level = index == 0 ? initial : changes[index - 1].high
            var position = x(max(span.lowerBound, axis.from))
            let path = NSBezierPath(), unknown = NSBezierPath()
            func run(to end: CGFloat) {
                guard let level else {
                    unknown.appendRect(NSRect(x: position, y: high, width: max(end - position, 0), height: low - high))
                    return
                }
                path.move(to: NSPoint(x: position, y: level ? high : low))
                path.line(to: NSPoint(x: end, y: level ? high : low))
            }
            while index < changes.count, Double(changes[index].time) <= axis.to {
                let here = x(Double(changes[index].time)).rounded()
                if here > position { run(to: here) }
                var isEdge = false
                while index < changes.count, x(Double(changes[index].time)).rounded() == here {
                    isEdge = isEdge || level != nil && changes[index].high != nil && changes[index].high != level
                    level = changes[index].high
                    index += 1
                }
                if isEdge {
                    path.move(to: NSPoint(x: here, y: low))
                    path.line(to: NSPoint(x: here, y: high))
                }
                position = here
            }
            run(to: x(min(span.upperBound, axis.to)))
            if isSource {
                path.setLineDash([3, 2], count: 2, phase: 0)
            } else {
                NSColor.quaternaryLabelColor.setFill()
                unknown.fill()
            }
            (isSource ? NSColor.systemOrange : .systemGreen).setStroke()
            path.lineWidth = isSource ? 1 : 1.5
            path.stroke()
        }

        private func drawEvents(_ rows: ArraySlice<BoardLog.Row>) {
            let area = lane(nil).insetBy(dx: 0, dy: 4)
            var ends: [NSColor: CGFloat] = [:], ticks: [Int: CGFloat] = [:]
            for row in rows {
                let here = x(Double(row.time))
                guard case .event(let entry) = row else {
                    if case .missed(let count, _, let from, _) = row {
                        let gap = NSRect(x: x(Double(from)), y: Self.rulerHeight, width: max(here - x(Double(from)), 2), height: bounds.height)
                        NSColor.systemRed.withAlphaComponent(0.15).setFill()
                        gap.fill(using: .sourceOver)
                        draw(String(localized: "\(Int(count)) 件なし"), centeredIn: NSRect(x: gap.minX, y: area.minY, width: gap.width, height: area.height), .systemRed)
                    }
                    continue
                }
                switch entry.event.kind {
                case .i2c(let transfer):
                    let color: NSColor = transfer.isInjected ? .systemOrange : transfer.succeeded ? .systemBlue : .systemRed
                    // Never thinner than a point, and only one on each.
                    let begin = x(Double(row.time) - Double(transfer.duration))
                    guard here > (ends[color] ?? -.infinity) + 0.5 else { continue }
                    ends[color] = here
                    let box = NSRect(x: begin, y: area.minY, width: max(here - begin, 1.5), height: area.height)
                    color.withAlphaComponent(0.8).setFill()
                    box.fill(using: .sourceOver)
                    if box.width > 30, let address = transfer.messages.first?.address { draw(BoardRowText.hex(address), centeredIn: box, .white) }
                case .interrupt(let line) where line < lineCount:
                    guard here > (ticks[line] ?? -.infinity) + 0.5 else { continue }
                    ticks[line] = here
                    let lane = lane(line), mark = NSBezierPath()
                    mark.move(to: NSPoint(x: here, y: lane.minY + 6))
                    mark.line(to: NSPoint(x: here - 3.5, y: lane.minY))
                    mark.line(to: NSPoint(x: here + 3.5, y: lane.minY))
                    NSColor.systemOrange.setFill()
                    mark.fill()
                case .armed, .cleared:
                    NSColor.systemOrange.withAlphaComponent(0.6).setFill()
                    NSRect(x: here, y: Self.rulerHeight, width: 1, height: bounds.height).fill(using: .sourceOver)
                case .reset, .paused, .resumed, .replay:
                    NSColor.systemPurple.withAlphaComponent(0.6).setFill()
                    NSRect(x: here, y: Self.rulerHeight, width: 1, height: bounds.height).fill(using: .sourceOver)
                default: break
                }
            }
        }

        private func drawSelection() {
            guard let selection = monitor.selection else { return }
            let marks = [selection.from, selection.to].compactMap { monitor.log.entry($0).map { x(Double($0.event.time)) } }
            NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
            if marks.count == 2 { NSRect(x: min(marks[0], marks[1]), y: 0, width: abs(marks[0] - marks[1]), height: bounds.height).fill(using: .sourceOver) }
            NSColor.controlAccentColor.setFill()
            for mark in marks { NSRect(x: mark - 0.5, y: 0, width: 1.5, height: bounds.height).fill() }
        }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard point.x >= left, point.y >= Self.rulerHeight else { return }
            guard let sequence = nearest(point) else {
                if !event.modifierFlags.contains(.shift) { monitor.selection = nil }
                return
            }
            if event.modifierFlags.contains(.shift), let from = monitor.selection?.from {
                monitor.selection = .init(from: from, to: sequence)
            } else {
                monitor.selection = .init(from: sequence, to: sequence)
            }
        }

        /// The event in a lane that is closest to a point, if one is close.
        private func nearest(_ point: NSPoint) -> UInt64? {
            let log = monitor.log, reach = timePerPoint * 8, time = time(point.x)
            let index = Int((point.y - Self.rulerHeight) / Self.laneHeight) - 1  // -1: the transfers
            let rows = log.firstRow(from: UInt64(max(time - reach, 0)))..<log.firstRow(from: UInt64(max(axis.to, time + reach, 0)) + 1)
            func isInLane(_ kind: BoardEvent.Kind) -> Bool {
                switch kind {
                case .i2c: index == -1
                case .level(let line, _, _), .direction(let line, _, _), .trigger(let line, _, _), .interrupt(let line), .source(let line, _, _): line == index
                case .reset, .paused, .resumed, .replay, .armed, .cleared: false
                }
            }
            return log.rows[rows].lazy.compactMap { row -> (UInt64, Double)? in
                guard case .event(let entry) = row, isInLane(entry.event.kind) else { return nil }
                let end = Double(entry.event.time)
                var begin = end
                if case .i2c(let transfer) = entry.event.kind { begin -= Double(transfer.duration) }
                return (entry.event.sequence, max(begin - time, time - end, 0))
            }.min { $0.1 < $1.1 }.flatMap { $0.1 <= reach ? $0.0 : nil }
        }
    }
}
