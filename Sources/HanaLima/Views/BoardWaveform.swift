import AppKit
import LimaKit
import SwiftUI

/// The wires of a real bus as they would be during a transfer (`I2CWaveform`).
struct BoardWaveform: NSViewRepresentable {
    let waveform: I2CWaveform
    let axis: TimeAxis

    static let height: CGFloat = TimeAxisView.rulerHeight + 74

    func makeNSView(context: Context) -> Canvas { Canvas(axis) }

    func updateNSView(_ view: Canvas, context: Context) {
        _ = (axis.from, axis.span)
        view.axis = axis
        view.waveform = waveform
        view.needsDisplay = true
    }

    final class Canvas: TimeAxisView {
        var waveform: I2CWaveform?

        init(_ axis: TimeAxis) { super.init(axis: axis, left: 44) }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.textBackgroundColor.setFill()
            bounds.fill()
            guard let waveform else { return }
            let labels = NSRect(x: 0, y: Self.rulerHeight + 2, width: 0, height: 16)
            let scl = (high: labels.maxY + 5, low: labels.maxY + 21), sda = (high: labels.maxY + 32, low: labels.maxY + 48)
            draw("SCL", at: NSPoint(x: 8, y: scl.high + 2))
            draw("SDA", at: NSPoint(x: 8, y: sda.high + 2))
            NSRect(x: left, y: 0, width: bounds.width - left, height: bounds.height).clip()
            drawRuler()
            for mark in waveform.marks {
                let from = x(Double(mark.start)), area = NSRect(x: from, y: labels.minY, width: x(Double(mark.end)) - from, height: labels.height)
                guard area.maxX >= left, area.minX <= bounds.maxX else { continue }
                let color = Self.color(mark.kind)
                color.withAlphaComponent(0.2).setFill()
                area.insetBy(dx: 0.5, dy: 0).fill(using: .sourceOver)
                draw(Self.text(mark.kind), centeredIn: area)
                color.withAlphaComponent(0.35).setFill()
                NSRect(x: area.minX, y: labels.maxY, width: 0.5, height: bounds.height).fill(using: .sourceOver)
            }
            trace(waveform, scl, .systemOrange, \.scl)
            trace(waveform, sda, .systemBlue, \.sda)
        }

        private func trace(_ waveform: I2CWaveform, _ y: (high: CGFloat, low: CGFloat), _ color: NSColor, _ level: KeyPath<I2CWaveform.Point, Bool>) {
            let path = NSBezierPath()
            for (index, point) in waveform.points.enumerated() {
                let here = NSPoint(x: x(Double(point.time)), y: point[keyPath: level] ? y.high : y.low)
                if index == 0 { path.move(to: here) } else { path.line(to: NSPoint(x: here.x, y: path.currentPoint.y)) }
                path.line(to: here)
            }
            path.line(to: NSPoint(x: x(Double(waveform.end)), y: path.currentPoint.y))
            path.lineWidth = 1.5
            color.setStroke()
            path.stroke()
        }

        private static func text(_ kind: I2CWaveform.Mark.Kind) -> String {
            switch kind {
            case .start: "S"
            case .repeatedStart: "Sr"
            case .stop: "P"
            case .address(let address, let isRead): BoardRowText.hex(address) + (isRead ? " R" : " W")
            case .data(let byte): String(format: "%02X", byte)
            case .ack: "A"
            case .nack: "N"
            }
        }

        private static func color(_ kind: I2CWaveform.Mark.Kind) -> NSColor {
            switch kind {
            case .start, .repeatedStart, .stop: .systemPurple
            case .address: .systemTeal
            case .data: .systemBlue
            case .ack: .systemGreen
            case .nack: .systemRed
            }
        }
    }
}
