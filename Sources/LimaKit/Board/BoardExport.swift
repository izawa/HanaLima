import Foundation

/// The files a person can save from the Board tab (docs/30, chapter 6).
public enum BoardExport {
    /// Readable only by the person: it can hold what the guest reads and writes.
    public static func save(_ data: Data, to url: URL) throws { try CheckedFile.write(data, to: url, replacing: true) }

    /// The computed waveform of one transfer, for a waveform viewer.
    public static func vcd(_ waveform: I2CWaveform) -> Data {
        var changes: [LevelChange] = []
        for (before, point) in zip(waveform.points, waveform.points.dropFirst()) {
            if point.sda != before.sda { changes.append(.init(time: point.time, line: 0, high: point.sda)) }
            if point.scl != before.scl { changes.append(.init(time: point.time, line: 1, high: point.scl)) }
        }
        return vcd(comment: "Computed from the bytes of a transfer for \(waveform.speed.rawValue) Hz, not measured.",
                   names: ["SDA_calculated", "SCL_calculated"], start: 0, initial: [true, true], changes: changes, end: waveform.end)
    }

    /// The levels of the GPIO lines, for a waveform viewer. Names there have no spaces.
    public static func vcd(_ levels: GPIOLevels, names: [String]) -> Data {
        let safe = names.enumerated().map { index, name in
            "GPIO\(index)_" + String(name.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
        }
        return vcd(comment: "Levels a virtual board gave, at the time the driver handled them.", names: safe,
                   start: levels.start, initial: levels.initial, changes: levels.changes, end: levels.end)
    }

    /// One JSON object a line: what the file is, then every event, and `missed` for those lost.
    public static func jsonLines(_ rows: [BoardLog.Row], status: BoardStatus) throws -> Data {
        struct Header: Encodable {
            var format = "hanalima-board-events", version = 1, time = "nanoseconds since the start"
            let run: UUID, lines: [String]
        }
        struct Gap: Encodable { let missed, last: UInt64 }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(Header(run: status.runID, lines: status.lines.map(\.name)))
        for row in rows {
            data.append(0x0A)
            switch row {
            case .event(let entry): data.append(try encoder.encode(entry.event))
            case .missed(let count, let last, _, _): data.append(try encoder.encode(Gap(missed: count, last: last)))
            }
        }
        data.append(0x0A)
        return data
    }

    /// Value change dump, in nanoseconds. A level that isn't known is `x`.
    static func vcd(comment: String, names: [String], start: UInt64, initial: [Bool?], changes: [LevelChange], end: UInt64) -> Data {
        // One printable character each, which is enough for 64 lines.
        func symbol(_ line: Int) -> String { String(UnicodeScalar(UInt8(33 + line))) }
        func value(_ high: Bool?, _ line: Int) -> String { (high.map { $0 ? "1" : "0" } ?? "x") + symbol(line) }
        var text = ["$comment \(comment) $end", "$timescale 1 ns $end", "$scope module board $end"]
        text += names.enumerated().map { "$var wire 1 \(symbol($0)) \($1) $end" }
        text += ["$upscope $end", "$enddefinitions $end", "#\(start)", "$dumpvars"]
        text += initial.enumerated().map { value($1, $0) } + ["$end"]
        var time = start
        for change in changes {
            if change.time != time { text.append("#\(change.time)") }
            time = change.time
            text.append(value(change.high, change.line))
        }
        if end > time { text.append("#\(end)") }
        return Data((text.joined(separator: "\n") + "\n").utf8)
    }
}

/// A line reads another value from `time` on; nil when it isn't known.
public struct LevelChange: Equatable, Sendable {
    public let time: UInt64
    public let line: Int
    public let high: Bool?
}
