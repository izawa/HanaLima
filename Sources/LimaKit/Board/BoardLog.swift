/// The events of a board that the app has read, as rows of a list and as what the timeline and the
/// saved files are made of (docs/30, chapter 6). Holds the latest hundred thousand.
public struct BoardLog: Sendable {
    public struct Entry: Sendable {
        public let event: BoardEvent
        /// What the bytes of an I2C transfer mean, for each message.
        public let meanings: [I2CDecoder.Meaning?]
        /// And what those would have meant that a fault altered.
        public let originals: [I2CDecoder.Meaning?]
        /// How long the transfer would take on a real bus, at least; nil if that can't be said.
        public let clocks: Int?
    }

    public enum Row: Sendable {
        case event(Entry)
        /// The driver had already let `count` events go, of which `last` is the newest. They
        /// happened between the two times.
        case missed(count: UInt64, last: UInt64, from: UInt64, to: UInt64)

        public var sequence: UInt64 {
            switch self {
            case .event(let entry): entry.event.sequence
            case .missed(_, let last, _, _): last
            }
        }

        /// Never less than that of the row before.
        public var time: UInt64 {
            switch self {
            case .event(let entry): entry.event.time
            case .missed(_, _, _, let to): to
            }
        }
    }

    public enum Filter: Hashable, Sendable {
        case all, failures, faults, sensor(UInt8), line(Int)

        func shows(_ row: Row) -> Bool {
            // A gap could have held anything.
            guard self != .all, case .event(let entry) = row else { return true }
            return switch (self, entry.event.kind) {
            case (.all, _), (_, .reset), (_, .paused), (_, .resumed), (_, .replay): true
            case (.failures, .i2c(let transfer)): !transfer.succeeded
            case (.faults, .i2c(let transfer)): transfer.isInjected
            case (.faults, .level(_, _, .fault)), (.faults, .source), (.faults, .armed), (.faults, .cleared): true
            case (.sensor(let address), .armed(let fault)), (.sensor(let address), .cleared(let fault)):
                if case .i2c(address, _, _, _) = fault.target { true } else { false }
            case (.line(let line), .armed(let fault)), (.line(let line), .cleared(let fault)):
                if case .gpio(line, _) = fault.target { true } else { false }
            case (.sensor(let address), .i2c(let transfer)): transfer.messages.contains { $0.address == address && $0.outcome != .malformed }
            case (.line(let line), .level(let other, _, _)), (.line(let line), .source(let other, _, _)), (.line(let line), .direction(let other, _, _)),
                 (.line(let line), .trigger(let other, _, _)), (.line(let line), .interrupt(let other)): line == other
            default: false
            }
        }
    }

    /// The oldest rows are dropped in lots, once there are more than the limit.
    static let limit = 100_000, lot = 10_000

    public private(set) var rows: [Row] = []
    /// Those the filter lets through.
    public private(set) var shown: [Row] = []
    /// Changes with `rows` or `shown`.
    public private(set) var revision = 0
    /// The newest event that has been read.
    public private(set) var last: UInt64 = 0

    public var filter = Filter.all { didSet { showRows() } }
    /// The rows stay as they are; what comes meanwhile is added later.
    public var isFrozen = false {
        didSet {
            guard !isFrozen, oldValue else { return }
            if hasLostHeld {
                rows = held  // Those from before are older than what was lost.
                showRows()
            } else {
                append(held)
            }
            held = []
            hasLostHeld = false
        }
    }

    private var held: [Row] = []
    private var hasLostHeld = false
    /// What came before the first answer isn't missed.
    private var hasRead = false
    private var lastTime: UInt64 = 0
    private var decoder: I2CDecoder
    /// The levels of all lines right after an event, the latest for each stretch without a gap.
    private var known: [(sequence: UInt64, levels: [Bool])] = []
    /// The line with a fault and what it would read without it, right after an event. The earliest
    /// for each stretch: the rows tell of all that comes later.
    private var knownSources: [(sequence: UInt64, line: Int, high: Bool)] = []
    /// The first event since the last gap.
    private var stretch: UInt64 = 0

    /// `after`: the revision of the log this one takes the place of.
    /// `board`: whose parts the transfers are to.
    public init(after revision: Int = 0, board: BoardDefinition = .init()) {
        self.revision = revision + 1
        decoder = I2CDecoder(board, fromStart: true)
    }

    /// `status` was taken together with the events, which may not reach up to it.
    public mutating func add(_ events: [BoardEvent], status: BoardStatus) {
        var new: [Row] = []
        // Those asked for before the log was cleared are not wanted any more.
        for event in events where event.sequence > last {
            if event.sequence != last + 1 {
                if hasRead { new.append(.missed(count: event.sequence - last - 1, last: event.sequence - 1, from: lastTime, to: event.time)) }
                decoder.loseTrack()
                // Whether one began or ended meanwhile isn't known: as it is now.
                decoder.isReplaying = status.tape.state == .replaying
                stretch = event.sequence
            }
            // What a replay does to the register pointers isn't done to the sensors.
            if case .replay(let begins) = event.kind {
                decoder.loseTrack()
                decoder.isReplaying = begins
            }
            (last, lastTime) = (event.sequence, event.time)
            if case .i2c(let transfer) = event.kind {
                let decoded = decoder.decodeWithOriginals(transfer)
                new.append(.event(.init(event: event, meanings: decoded.map(\.meaning), originals: decoded.map(\.original), clocks: try? I2CWaveform.clocks(transfer))))
            } else {
                new.append(.event(.init(event: event, meanings: [], originals: [], clocks: nil)))
            }
        }
        hasRead = true
        if isFrozen {
            held += new
            if Self.trim(&held) { hasLostHeld = true }
        } else {
            if last == status.lastEvent, known.last?.sequence != last {
                if let latest = known.last, latest.sequence >= stretch { known.removeLast() }
                known.append((last, status.lines.map(\.high)))
                if knownSources.last.map({ $0.sequence < stretch }) ?? true {
                    for case .gpio(let line, _) in status.faults.map(\.fault.target) where status.lines.indices.contains(line) {
                        knownSources.append((last, line, status.lines[line].source))
                    }
                }
                revision += 1
            }
            append(new)
        }
    }

    /// Drops everything up to an event, which may not have been read yet.
    public mutating func clear(through sequence: UInt64) {
        rows = []
        held = []
        hasLostHeld = false
        if sequence > last {
            last = sequence
            hasRead = false
            decoder.loseTrack()
        }
        showRows()
    }

    private mutating func append(_ new: [Row]) {
        rows += new
        if Self.trim(&rows) { return showRows() }
        guard !new.isEmpty else { return }
        shown += new.filter(filter.shows)
        revision += 1
    }

    private static func trim(_ rows: inout [Row]) -> Bool {
        guard rows.count > limit else { return false }
        rows.removeFirst(rows.count - limit + lot)
        return true
    }

    /// After rows were removed, or with another filter.
    private mutating func showRows() {
        known.removeAll { $0.sequence + 1 < rows.first?.sequence ?? last }
        knownSources.removeAll { $0.sequence < rows.first.map { $0.sequence - 1 } ?? last }
        shown = rows.filter(filter.shows)
        revision += 1
    }

    // MARK: - Finding rows

    /// The first row at or after a time, or the end.
    public func firstRow(from time: UInt64) -> Int { rows.partitioningIndex { $0.time >= time } }

    /// The row in `shown` that is an event, or the first one after it.
    public func shownRow(_ sequence: UInt64) -> Int { shown.partitioningIndex { $0.sequence >= sequence } }

    public func entry(_ sequence: UInt64) -> Entry? {
        let index = rows.partitioningIndex { $0.sequence >= sequence }
        guard index < rows.count, case .event(let entry) = rows[index], entry.event.sequence == sequence else { return nil }
        return entry
    }

    // MARK: - What the rows say

    /// How much of its time a real bus would be busy at least with the transfers of an interval:
    /// 1 for all of it, and more when it couldn't keep up. Nil if some of them aren't known, or if
    /// the VM was paused for a part of it.
    public func busUse(from: UInt64, to: UInt64, speed: I2CWaveform.Speed) -> Double? {
        guard let first = rows.first?.time, let last = rows.last?.time else { return nil }
        let from = max(from, first), to = min(to, last)
        guard from < to else { return nil }
        let end = firstRow(from: to + 1)
        if end < rows.count, case .missed(_, _, let begin, _) = rows[end], begin < to { return nil }
        var clocks = 0
        for row in rows[firstRow(from: from + 1)..<end] {
            guard case .event(let entry) = row else { return nil }
            switch entry.event.kind {
            case .i2c:
                guard let some = entry.clocks else { return nil }
                clocks += some
            case .paused, .resumed: return nil
            default: break
            }
        }
        return clocks == 0 ? nil : Double(speed.time(clocks: clocks)) / Double(to - from)
    }

    /// The level of each line over the time of the rows. The events tell only of changes: what a
    /// line was before its first one follows from that change, or else from `known`.
    public func levels(lineCount: Int) -> GPIOLevels {
        var changes: [LevelChange] = []
        var initial = [Bool?](repeating: nil, count: lineCount)
        var current = initial
        var start = rows.startIndex
        while start < rows.endIndex {
            if case .missed(_, _, let from, _) = rows[start] {
                for line in 0..<lineCount where current[line] != nil { changes.append(.init(time: from, line: line, high: nil)) }
                current = Array(repeating: nil, count: lineCount)
                start += 1
                continue
            }
            let end = rows[start...].firstIndex { if case .missed = $0 { true } else { false } } ?? rows.endIndex
            let before = levels(before: start..<end, lineCount: lineCount)
            if start == rows.startIndex {
                initial = before
            } else {
                for line in 0..<lineCount where before[line] != nil { changes.append(.init(time: rows[start].time, line: line, high: before[line])) }
            }
            current = before
            for case .event(let entry) in rows[start..<end] {
                switch entry.event.kind {
                case .level(let line, let high, _) where current.indices.contains(line):
                    current[line] = high
                    changes.append(.init(time: entry.event.time, line: line, high: high))
                case .reset(.gpio):
                    for line in 0..<lineCount where current[line] != false {
                        current[line] = false
                        changes.append(.init(time: entry.event.time, line: line, high: false))
                    }
                default: break
                }
            }
            start = end
        }
        return GPIOLevels(start: rows.first?.time ?? 0, end: rows.last?.time ?? 0, initial: initial, changes: changes)
    }

    /// What the lines with a fault would read without it, while it lasts; nil from its end on, and
    /// from a gap to the next change.
    public func sources(lineCount: Int) -> [LevelChange] {
        var changes: [LevelChange] = []
        var faulted: Int?
        /// The first row since the last gap, as long as no row tells of a fault.
        var untold: Row?
        /// What was so already at that row, if it was still so right before `sequence`.
        func begin(before sequence: UInt64) {
            if let first = untold, let source = knownSources.first(where: { $0.sequence + 1 >= first.sequence && $0.sequence < sequence }), source.line < lineCount {
                faulted = source.line
                changes.append(.init(time: first.time, line: source.line, high: source.high))
            }
            untold = nil
        }
        func end(at time: UInt64) {
            if let line = faulted { changes.append(.init(time: time, line: line, high: nil)) }
            faulted = nil
        }
        var isFirst = true
        for row in rows {
            switch row {
            case .missed(_, _, let from, _):
                isFirst = true
                begin(before: row.sequence)
                end(at: from)
            case .event(let entry):
                let time = entry.event.time
                if isFirst { untold = row }
                isFirst = false
                switch entry.event.kind {
                case .source, .reset(.gpio): begin(before: row.sequence)
                case .cleared(let fault) where !fault.isI2C: begin(before: row.sequence)
                default: break
                }
                switch entry.event.kind {
                case .source(let line, let high, _) where line < lineCount:
                    faulted = line
                    changes.append(.init(time: time, line: line, high: high))
                case .cleared(let fault) where !fault.isI2C: end(at: time)
                case .reset(.gpio):
                    if let faulted {
                        changes.append(.init(time: time, line: faulted, high: false))
                    } else {
                        untold = row  // What is known from later on may be so since here.
                    }
                default: break
                }
            }
        }
        begin(before: .max)
        return changes
    }

    /// Before the first of some rows without a gap among them.
    private func levels(before range: Range<Int>, lineCount: Int) -> [Bool?] {
        guard rows[range.lowerBound].sequence > 1 else { return Array(repeating: false, count: lineCount) }
        let known = self.known.first {
            $0.sequence + 1 >= rows[range.lowerBound].sequence && $0.sequence <= rows[range.upperBound - 1].sequence && $0.levels.count == lineCount
        }
        var levels = [Bool?](repeating: nil, count: lineCount)
        var open = Set(0..<lineCount)
        for case .event(let entry) in rows[range] {
            if open.isEmpty { return levels }
            if let known, entry.event.sequence > known.sequence { break }
            switch entry.event.kind {
            case .level(let line, let high, _):
                if open.remove(line) != nil { levels[line] = !high }
            case .reset(.gpio):
                // It set them all to 0; what they were before isn't in the record.
                return levels
            default: break
            }
        }
        // Nothing happened to these up to then.
        if let known { for line in open { levels[line] = known.levels[line] } }
        return levels
    }
}

public struct GPIOLevels: Equatable, Sendable {
    public let start, end: UInt64
    /// At `start`; nil when it isn't known.
    public let initial: [Bool?]
    /// In order of time.
    public let changes: [LevelChange]
}

extension Array {
    /// The first index for which a condition holds that stays true from there on, or the end.
    public func partitioningIndex(where belongsAfter: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if belongsAfter(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
