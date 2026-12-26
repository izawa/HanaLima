import Foundation
import Testing
@testable import LimaKit

struct BoardLogTests {
    private static let run = UUID()

    private static func status(_ last: UInt64, _ levels: [Bool] = [false]) -> BoardStatus {
        BoardStatus(runID: run, sensors: [], lines: levels.map {
            .init(name: "L", direction: .input, high: $0, source: $0, outside: $0, peer: nil, pin: nil, trigger: .off)
        }, lastEvent: last)
    }

    private static func events(_ numbers: ClosedRange<UInt64>, _ kind: BoardEvent.Kind = .interrupt(line: 0)) -> [BoardEvent] {
        numbers.map { BoardEvent(sequence: $0, time: $0 * 100, kind: kind) }
    }

    private static func reading(_ sequence: UInt64, time: UInt64, _ outcome: I2CRecord.Outcome = .ok) -> BoardEvent {
        let message = I2CRecord.Message(address: 0x48, isRead: true, length: 2, data: Data([0x0C, 0x80]), outcome: outcome)
        return BoardEvent(sequence: sequence, time: time, kind: .i2c(I2CRecord(messages: [message], messageCount: 1, duration: 0)))
    }

    private func gaps(_ log: BoardLog) -> [UInt64] { log.shown.compactMap { if case .missed(let count, _, _, _) = $0 { count } else { nil } } }

    @Test func saysWhatIsMissing() {
        var log = BoardLog()
        log.add(Self.events(5...6), status: Self.status(9))
        #expect(gaps(log).isEmpty, "that was before the tab was opened")
        log.add(Self.events(9...9), status: Self.status(9))
        #expect(gaps(log) == [2])
        #expect(log.rows.map(\.sequence) == [5, 6, 8, 9])
        #expect(log.rows.map(\.time) == [500, 600, 900, 900])
        // An empty first answer is an answer, too.
        var other = BoardLog()
        other.add([], status: Self.status(0))
        other.add(Self.events(3...3), status: Self.status(3))
        #expect(gaps(other) == [2])
    }

    /// What a replay does to the register pointers isn't done to the sensors, nor the other way round.
    @Test(arguments: [true, false]) func aReplayMakesForgetTheRegisters(replay: Bool) {
        var log = BoardLog(board: BoardDefinition(i2c: [.init(address: 0x48, celsius: 25)]))
        let pointer = I2CRecord.Message(address: 0x48, isRead: false, length: 1, data: Data([0]), outcome: .ok)
        let known = BoardEvent(sequence: 1, time: 100, kind: .i2c(I2CRecord(messages: [pointer], messageCount: 1, duration: 0)))
        log.add([known, Self.reading(2, time: 200), BoardEvent(sequence: 3, time: 300, kind: .replay(replay)), Self.reading(4, time: 400)], status: Self.status(4))
        #expect(log.entry(2)?.meanings == [.temperature(25)])
        #expect(log.entry(4)?.meanings == [.unknownRegister])
    }

    @Test func keepsTheLatest() {
        var log = BoardLog()
        for start in stride(from: UInt64(1), to: 100_001, by: 1000) { log.add(Self.events(start...start + 999), status: Self.status(0)) }
        #expect(log.rows.count == BoardLog.limit)
        log.add(Self.events(100_001...100_001), status: Self.status(0))
        #expect(log.rows.count == BoardLog.limit - BoardLog.lot && log.shown.count == log.rows.count)
        #expect(log.rows.last?.sequence == 100_001)
    }

    @Test func standsStillWhileFrozen() {
        var log = BoardLog()
        log.add(Self.events(1...3), status: Self.status(3))
        log.isFrozen = true
        log.add(Self.events(4...5), status: Self.status(5))
        log.filter = .failures
        log.filter = .all
        #expect(log.shown.count == 3)
        log.isFrozen = false
        #expect(log.shown.map(\.sequence) == [1, 2, 3, 4, 5])
        // More than there is room for: what is older than the loss goes, too.
        log.isFrozen = true
        log.add(Self.events(6...UInt64(BoardLog.limit) + 10), status: Self.status(0))
        log.isFrozen = false
        #expect(zip(log.rows, log.rows.dropFirst()).allSatisfy { $0.sequence + 1 == $1.sequence })
    }

    @Test func clearsWhatHasNotBeenReadYet() {
        var log = BoardLog()
        log.add(Self.events(1...3), status: Self.status(9))
        log.clear(through: 9)
        log.add(Self.events(4...9), status: Self.status(9))
        #expect(log.rows.isEmpty)
        log.add(Self.events(10...10), status: Self.status(10))
        #expect(log.rows.count == 1 && gaps(log).isEmpty)
    }

    @Test func filters() {
        var log = BoardLog()
        log.add([Self.reading(1, time: 1), Self.reading(2, time: 2, .failed)] + Self.events(3...3, .level(line: 1, high: true, cause: .guest))
                + Self.events(4...4, .paused), status: Self.status(4))
        log.filter = .failures
        #expect(log.shown.map(\.sequence) == [2, 4])
        log.filter = .line(1)
        #expect(log.shown.map(\.sequence) == [3, 4])
        log.filter = .sensor(0x48)
        #expect(log.shown.map(\.sequence) == [1, 2, 4])
        #expect(log.shownRow(3) == 2)
        #expect(log.entry(3)?.event.sequence == 3 && log.entry(5) == nil)
    }

    /// 1,200 readings a second of three bytes each: 27 clocks.
    @Test func saysHowBusyARealBusWouldBe() throws {
        var log = BoardLog()
        log.add((1...1201).map { Self.reading($0, time: $0 * 1_000_000_000 / 1200) }, status: Self.status(1201))
        let use = try #require(log.busUse(from: 0, to: .max - 1, speed: .standard))
        #expect(abs(use - 0.324) < 0.0001)
        #expect(abs(try #require(log.busUse(from: 0, to: .max - 1, speed: .fast)) - 0.081) < 0.0001)
        #expect(log.busUse(from: 5, to: 5, speed: .fast) == nil)
        log.add([BoardEvent(sequence: 1202, time: 1_002_000_000, kind: .paused)], status: Self.status(1202))
        #expect(log.busUse(from: 0, to: .max - 1, speed: .standard) == nil, "the guest did nothing during a pause")
        #expect(log.busUse(from: 0, to: 1_000_000_000, speed: .standard) != nil)
        log.clear(through: 0)
        log.add([Self.reading(1300, time: 2_000_000_000), Self.reading(1301, time: 2_001_000_000, .unfinished)], status: Self.status(1301))
        #expect(log.busUse(from: 0, to: .max - 1, speed: .fast) == nil)
    }

    @Test func doesNotSayHowBusyWhenAGapReachesIn() {
        var log = BoardLog()
        log.add([Self.reading(1, time: 100_000), Self.reading(2, time: 200_000)], status: Self.status(2))
        log.add([Self.reading(5, time: 900_000)], status: Self.status(5))
        #expect(log.busUse(from: 100_000, to: 200_000, speed: .fast) != nil)
        #expect(log.busUse(from: 100_000, to: 500_000, speed: .fast) == nil)
    }

    // MARK: - Levels

    private func levels(_ log: BoardLog, _ time: UInt64, _ count: Int) -> [Bool?] {
        let levels = log.levels(lineCount: count)
        return levels.changes.prefix { $0.time <= time }.reduce(into: levels.initial) { $0[$1.line] = $1.high }
    }

    /// Everything a guest and a person can do to the lines, followed from the record alone. The
    /// answer is what the device itself says.
    @Test(arguments: 0..<20) func followTheDevice(seed: Int) throws {
        let names = ["A", "B", "C", "D"]
        var events: [BoardEvent] = [], truth: [[Bool]] = []
        func record(_ kind: BoardEvent.Kind) {
            events.append(BoardEvent(sequence: UInt64(events.count + 1), time: UInt64(events.count + 1), kind: kind))
        }
        var gpio = VirtioGPIO<Int>(.init(lines: names, wires: [["A", "B"]]), record: record)
        func high() -> [Bool] { gpio.status(names: names).map(\.high) }
        // The line with the fault, and what it would read without it.
        var fault: BoardFault?, sources: [(line: Int, high: Bool)?] = []
        func source() -> (line: Int, high: Bool)? {
            guard case .gpio(let line, _) = fault?.target else { return nil }
            return (line, gpio.status(names: names)[line].source)
        }
        var ends: Set<Int> = []
        for _ in 0..<300 {
            defer { ends.insert(events.count - 1) }
            let line = UInt8.random(in: 0..<4)
            switch Int.random(in: 0..<26) {
            case 20 where fault == nil:
                let kind = [BoardFault.GPIOKind.stuck(.random()), .invert, .chatter(times: 2, milliseconds: 1)].randomElement()!
                fault = BoardFault(.gpio(line: Int(line), kind))
                record(.armed(fault!))
                _ = gpio.setFault((Int(line), kind))
            case 20 where Int.random(in: 0..<3) == 0:
                record(.cleared(fault!))
                fault = nil
                _ = gpio.setFault(nil)
            case 20..<26: _ = gpio.flip()
            case 0:
                gpio.reset()
                record(.reset(.gpio))
            case 1..<8: _ = gpio.request(Data([3, 0, line, 0, .random(in: 0...2), 0, 0, 0]), writableBytes: 2, element: 0)
            case 8..<14: _ = gpio.request(Data([5, 0, line, 0, .random(in: 0...1), 0, 0, 0]), writableBytes: 2, element: 0)
            default: _ = try? gpio.setOutside(.random(), of: Int(line))
            }
            // One step can be several events; the levels are right after the last of them.
            while truth.count < events.count {
                truth.append(high())
                sources.append(source())
            }
            if !truth.isEmpty { (truth[truth.count - 1], sources[truth.count - 1]) = (high(), source()) }
        }
        let steps = truth.indices.filter { $0 + 1 == truth.count || truth[$0] != truth[$0 + 1] }
        let whole = events.count
        // Events come between the steps, too: only the last one of each is compared.
        var all = BoardLog()
        all.add(events, status: Self.status(UInt64(whole), high()))
        var changes = all.sources(lineCount: names.count)[...], known = [Bool?](repeating: nil, count: names.count)
        for step in events.indices {
            while let next = changes.first, next.time <= UInt64(step + 1) { known[next.line] = changes.removeFirst().high }
            guard ends.contains(step) else { continue }
            #expect(known == names.indices.map { sources[step]?.line == $0 ? sources[step]?.high : nil }, "after \(step + 1)")
        }
        // From the start, from the middle, and with a gap.
        for (from, gap) in [(0, whole..<whole), (whole / 2, whole..<whole), (whole / 4, whole / 2..<whole / 2 + 20)] {
            var log = BoardLog()
            log.add(Array(events[from..<gap.lowerBound]), status: Self.status(UInt64(whole), high()))
            log.add(Array(events[min(gap.upperBound, whole)...]), status: Self.status(UInt64(whole), high()))
            var unknown = 0
            for step in steps where step >= from && !gap.contains(step) {
                for (line, level) in levels(log, UInt64(step + 1), names.count).enumerated() {
                    if let level { #expect(level == truth[step][line], "line \(line) at \(step + 1)") } else { unknown += 1 }
                }
            }
            if from == 0 { #expect(unknown == 0) }
            #expect(levels(log, UInt64(whole), names.count) == high())
        }
    }

    @Test func aLineThatNeverChangedIsKnownFromTheStatus() {
        var log = BoardLog()
        log.add(Self.events(50...60), status: Self.status(60, [true, false]))
        #expect(log.levels(lineCount: 2).initial == [true, false])
        // Read only in part: the status is about later.
        var behind = BoardLog()
        behind.add(Self.events(50...60), status: Self.status(70, [true, false]))
        #expect(behind.levels(lineCount: 2).initial == [nil, nil])
        // Still known from before while the rest is on its way.
        log.add(Self.events(61...70), status: Self.status(90, [false, false]))
        #expect(log.levels(lineCount: 2).initial == [true, false])
    }

    /// The fault began before the log did, and its line hasn't changed since.
    @Test func aSourceIsKnownFromTheStatus() {
        let fault = BoardFault(.gpio(line: 0, .stuck(false)))
        func status(_ last: UInt64) -> BoardStatus {
            BoardStatus(runID: Self.run, sensors: [], lines: [.init(name: "L", direction: .input, high: false, source: true, outside: true, peer: nil, pin: nil, trigger: .off)],
                        lastEvent: last, faults: [.init(fault: fault)])
        }
        var log = BoardLog()
        log.add(Self.events(50...60), status: status(60))
        #expect(log.sources(lineCount: 1) == [.init(time: 5000, line: 0, high: true)])
        log.add(Self.events(61...61, .cleared(BoardFault(.i2c(address: 1, .fail, from: 1, count: nil)))), status: Self.status(61))
        #expect(log.sources(lineCount: 1).count == 1, "the other bus")
        log.add(Self.events(62...62, .source(line: 0, high: false, cause: .wire)) + Self.events(63...63, .cleared(fault)), status: Self.status(63))
        let whole: [LevelChange] = [.init(time: 5000, line: 0, high: true), .init(time: 6200, line: 0, high: false), .init(time: 6300, line: 0, high: nil)]
        #expect(log.sources(lineCount: 1) == whole, "what was before stays")
        // The same after a gap.
        log.add(Self.events(80...80), status: status(80))
        #expect(log.sources(lineCount: 1) == whole + [.init(time: 8000, line: 0, high: true)])
        // And once the log was cleared a little later than what is known.
        log.add(Self.events(81...81), status: status(81))
        log.clear(through: 81)
        log.add(Self.events(82...83), status: status(83))
        #expect(log.sources(lineCount: 1) == [.init(time: 8200, line: 0, high: true)])
        // Known only after a reset: since then.
        var reset = BoardLog()
        reset.add(Self.events(50...51) + Self.events(52...52, .reset(.gpio)) + Self.events(53...54), status: status(54))
        #expect(reset.sources(lineCount: 1) == [.init(time: 5200, line: 0, high: true)])
    }

    @Test func aGapDoesNotMakeForgetWhatWasKnown() {
        var log = BoardLog()
        log.add(Self.events(50...60), status: Self.status(60, [true]))
        log.add(Self.events(70...70), status: Self.status(70, [false]))
        let levels = log.levels(lineCount: 1)
        #expect(levels.initial == [true])
        #expect(levels.changes.map(\.high) == [nil, false])
        // Learned without a new event: the views have to hear of it.
        log.add(Self.events(80...80), status: Self.status(90, [true]))
        #expect(log.levels(lineCount: 1).changes.last?.high == nil)
        log.add(Self.events(81...90), status: Self.status(90, [true]))
        #expect(log.levels(lineCount: 1).changes.last?.high == true)
        log.isFrozen = true
        log.add(Self.events(92...92), status: Self.status(92, [true]))
        log.isFrozen = false
        let revision = log.revision
        log.add([], status: Self.status(92, [true]))
        #expect(log.revision != revision && log.levels(lineCount: 1).changes.last?.high == true)
    }

    // MARK: - Files

    @Test func writesGapsAsUnknown() {
        var log = BoardLog()
        log.add(Self.events(1...1, .level(line: 0, high: true, cause: .outside)), status: Self.status(1, [true]))
        log.add(Self.events(5...5, .level(line: 0, high: false, cause: .outside)), status: Self.status(5, [false]))
        let text = String(decoding: BoardExport.vcd(log.levels(lineCount: 1), names: ["my LED"]), as: UTF8.self)
        #expect(text.contains("$var wire 1 ! GPIO0_my_LED $end"))
        #expect(text.hasSuffix("#100\n$dumpvars\n0!\n$end\n1!\nx!\n#500\n1!\n0!\n"))
    }

    @Test func writesEveryEventAsJSON() throws {
        var log = BoardLog()
        log.add([Self.reading(1, time: 7)], status: Self.status(1))
        log.add(Self.events(4...4), status: Self.status(4))
        log.filter = .failures
        let lines = try BoardExport.jsonLines(log.rows, status: Self.status(4)).split(separator: 0x0A)
        #expect(lines.count == 4)
        #expect(String(decoding: lines[0], as: UTF8.self).contains(#""format":"hanalima-board-events""#))
        #expect(try JSONDecoder().decode(BoardEvent.self, from: lines[1]) == Self.reading(1, time: 7))
        #expect(String(decoding: lines[2], as: UTF8.self) == #"{"last":3,"missed":2}"#)
    }
}
