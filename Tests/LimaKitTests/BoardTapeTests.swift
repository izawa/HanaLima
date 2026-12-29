import Foundation
import Testing
@testable import LimaKit

struct BoardTapeTests {
    private final class Clock { var now: UInt64 = 1000 }
    private let clock = Clock()
    private let tape: BoardTape
    private static let lines = BoardDefinition.GPIO(lines: ["LED", "SENSE", "BUTTON"], wires: [["LED", "SENSE"]])
    private static let read = [I2CMessage(address: 0x48, .write([0])), I2CMessage(address: 0x48, .read(2))]

    init() { tape = BoardTape { [clock] in clock.now } }

    private func gpio(_ type: UInt16, _ line: Int, _ value: UInt32 = 0) -> GPIORequest { .init(type: type, line: line, value: value) }

    /// Records what `body` does, and has the tape replay what came out of a file.
    private func replay(_ body: () throws -> Void) throws {
        try tape.record(hasBus: true, gpio: Self.lines, outside: [false, false, true])
        try body()
        let recording = try tape.finishRecording()
        #expect(tape.status.state == .saving)
        tape.saved(true)
        let copy = try BoardRecording(recording.encoded())
        #expect(copy == recording)
        try tape.replay(copy, hasBus: true, gpio: Self.lines)
    }

    private func transfer(_ messages: [I2CMessage]) -> [I2CAnswer] {
        tape.transfer(messages, time: clock.now) { _ in Issue.record("the simulation was asked"); return [] }
    }

    @Test func i2cAnswersComeFromTheRecording() throws {
        let long = (0..<300).map { UInt8($0 & 0xFF) }
        let transfers: [([I2CMessage], [I2CAnswer])] = [
            (Self.read, [.ok([]), .ok([0x0C, 0x80])]),
            (Self.read, [.ok([]), .ok([0x0D, 0])]),
            ([.init(address: 0x20, .read(0))], [.refused(byte: 0)]),
            ([.init(address: 0x48, .write(long)), .init(address: 0x48, .write([]))], [.refused(byte: nil), .skipped]),
        ]
        try replay { for (messages, answers) in transfers { #expect(tape.transfer(messages, time: clock.now) { _ in answers } == answers) } }
        for (messages, answers) in transfers { #expect(transfer(messages) == answers) }
        #expect(tape.status == .init(state: .replaying, done: 4, total: 4))

        // One more than there were.
        #expect(transfer(Self.read) == [.refused(byte: nil), .skipped])
        #expect(tape.status.mismatch == .init(entry: nil, request: .i2c(message: 0, expected: nil, got: .init(address: 0x48, isRead: false, length: 1, differs: nil, bytes: Data([0]), offset: 0))))
        try tape.endReplay()
        #expect(tape.transfer(Self.read, time: clock.now) { _ in [.ok([]), .ok([1, 2])] } == [.ok([]), .ok([1, 2])])
    }

    @Test func oneByteStopsTheReplay() throws {
        var bytes = [UInt8](repeating: 7, count: 40)
        let write = I2CMessage(address: 0x48, .write(bytes))
        try replay {
            _ = tape.transfer(Self.read, time: clock.now) { _ in [.ok([]), .ok([0, 0])] }
            _ = tape.transfer([Self.read[0], write], time: clock.now) { _ in [.ok([]), .ok([])] }
            tape.add(gpio(2, 0), answer: 0)
        }
        _ = transfer(Self.read)
        bytes[30] = 8
        #expect(transfer([Self.read[0], .init(address: 0x48, .write(bytes))]) == [.refused(byte: nil), .skipped])
        let mismatch = try #require(tape.status.mismatch)
        #expect(mismatch.entry == 2)
        guard case .i2c(1, let expected?, let got?) = mismatch.request else { Issue.record("\(mismatch)"); return }
        #expect(expected.differs == 30 && got.differs == 30 && got.offset == 26)
        #expect(expected.bytes == Data(repeating: 7, count: 14) && got.bytes[4] == 8)
        // It has stopped for everything, also for what would fit.
        #expect(transfer([Self.read[0], write]).first == .refused(byte: nil))
        #expect(tape.prepare(gpio(2, 0)).verdict == .refuse)
        #expect(tape.status.mismatch == mismatch && tape.status.done == 1)
    }

    @Test func anotherShapeIsAMismatch() throws {
        for other in [[Self.read[0]], Self.read + [Self.read[1]], [Self.read[0], .init(address: 0x49, .read(2))], [Self.read[0], .init(address: 0x48, .read(1))],
                      [.init(address: 0x48, .write([0, 0])), Self.read[1]]] {
            try replay { _ = tape.transfer(Self.read, time: clock.now) { _ in [.ok([]), .ok([0, 0])] } }
            #expect(transfer(other).allSatisfy { $0.bytes == nil })
            #expect(tape.status.mismatch?.entry == 1)
            try tape.endReplay()
        }
    }

    @Test func linesDontWaitForEachOther() throws {
        try replay {
            tape.add(gpio(3, 0, 1), answer: 0)
            tape.add(gpio(4, 1), answer: 1)
            tape.add(gpio(3, 0, 0), answer: 0)
        }
        #expect(tape.prepare(gpio(3, 0, 1)).verdict == .simulate)
        #expect(tape.prepare(gpio(3, 0, 0)).verdict == .simulate)
        // LED has let go by now, but this is what was read.
        #expect(tape.prepare(gpio(4, 1)).verdict == .answer(1))
        #expect(tape.prepare(gpio(4, 1)).verdict == .refuse)
        #expect(tape.status.mismatch == .init(entry: nil, request: .gpio(expected: nil, got: gpio(4, 1))))
    }

    @Test func inputsComeAfterTheRequestsBeforeThem() throws {
        try replay {
            clock.now += 50
            tape.add(gpio(6, 2, 3), answer: 0)
            clock.now += 300
            tape.addOutside(line: 2, high: false)
            tape.add(gpio(4, 2), answer: 0)
            clock.now += 100
            tape.addOutside(line: 2, high: true)
            tape.add(gpio(4, 2), answer: 1)
        }
        clock.now += 10_000
        #expect(tape.nextInput == nil && tape.takeInputs().isEmpty)  // The program isn't there yet.
        #expect(tape.prepare(gpio(6, 2, 3)).inputs.isEmpty)
        #expect(tape.nextInput == clock.now + 300)
        clock.now += 299
        #expect(tape.takeInputs().isEmpty)
        clock.now += 1
        #expect(tape.takeInputs() == [.outside(line: 2, high: false)])
        #expect(tape.nextInput == nil)
        _ = tape.prepare(gpio(4, 2))
        // This guest is faster than the recorded one.
        #expect(tape.prepare(gpio(4, 2)) == ([.outside(line: 2, high: true)], .answer(1)))
        #expect(tape.status == .init(state: .replaying, done: 5, total: 5))
    }

    @Test func anInputWaitsForBothEndsOfAWire() throws {
        func record() throws {
            try replay {
                tape.add(gpio(3, 0, 0), answer: 0)
                tape.addOutside(line: 1, high: true)
                tape.add(gpio(4, 1), answer: 1)
            }
        }
        try record()
        #expect(tape.nextInput == nil)
        #expect(tape.prepare(gpio(4, 1)) == ([], .refuse))
        #expect(tape.status.mismatch == .init(entry: 3, request: .tooEarly(gpio(4, 1))))
        try tape.endReplay()
        try record()
        _ = tape.prepare(gpio(3, 0, 0))
        #expect(tape.nextInput == clock.now)
    }

    /// A real pin refuses what a simulated line wouldn't.
    @Test func repeatsARefusal() throws {
        try tape.record(hasBus: true, gpio: Self.lines, outside: [false, false, false])
        tape.add(gpio(5, 0, 1), answer: 0)
        tape.add(gpio(3, 0, 1), answer: nil)
        let recording = try tape.finishRecording()
        tape.saved(true)
        try tape.replay(recording, hasBus: true, gpio: Self.lines)
        #expect(tape.prepare(gpio(5, 0, 1)).verdict == .simulate)
        #expect(tape.prepare(gpio(3, 0, 1)).verdict == .refuse)
        #expect(tape.status.mismatch == nil)
    }

    @Test func endings() throws {
        #expect(throws: BoardTape.Refusal.wrongState) { try tape.finishRecording() }
        try tape.record(hasBus: true, gpio: nil, outside: [])
        #expect(throws: BoardTape.Refusal.empty) { try tape.finishRecording() }
        #expect(throws: BoardTape.Refusal.wrongState) { try tape.record(hasBus: true, gpio: nil, outside: []) }
        tape.guestRestarted()
        #expect(tape.status == .init(state: .idle, lastEnd: .guestRestarted))
        try tape.record(hasBus: true, gpio: nil, outside: [])
        _ = tape.transfer(Self.read, time: clock.now) { _ in [.ok([]), .ok([0, 0])] }
        let recording = try tape.finishRecording()
        tape.guestRestarted()  // It is being written.
        #expect(tape.status.state == .saving)
        tape.saved(false)
        #expect(tape.status.lastEnd == .notSaved)
        #expect(throws: BoardTape.Refusal.otherBoard) { try tape.replay(recording, hasBus: true, gpio: Self.lines) }

        var gpio = BoardDefinition.GPIO(lines: ["A", "B"], pins: ["A": .gp15])
        let real = BoardRecording(hasBus: true, gpio: gpio, outside: [false, false])
        gpio.pins = ["A": .gp27]
        #expect(real.fits(hasBus: true, gpio: gpio))
        for pins in [nil, ["B": .gp15]] as [[String: BoardDefinition.Pin]?] {
            gpio.pins = pins
            #expect(!real.fits(hasBus: true, gpio: gpio))
        }
        // A pin that can be an output is another thing, whichever it is.
        gpio.pins = ["A": .gp26]
        #expect(!real.fits(hasBus: true, gpio: gpio))
        let output = BoardRecording(hasBus: true, gpio: gpio, outside: [])
        gpio.pins = ["A": .gp14]
        #expect(output.fits(hasBus: true, gpio: gpio))

        try tape.record(hasBus: true, gpio: nil, outside: [])
        for _ in 0...BoardRecording.maxEntries { _ = tape.transfer([Self.read[0]], time: clock.now) { _ in [.ok([])] } }
        #expect(tape.status.lastEnd == .tooLong)
    }

    @Test func aDamagedFileIsRefused() throws {
        try tape.record(hasBus: true, gpio: Self.lines, outside: [false, false, false])
        _ = tape.transfer(Self.read, time: clock.now) { _ in [.ok([]), .ok([0x0C, 0x80])] }
        tape.add(gpio(4, 1), answer: 1)
        let text = String(decoding: try tape.finishRecording().encoded(), as: UTF8.self)
        #expect(try BoardRecording(Data(text.utf8)).entries.count == 2)
        let lines = text.split(separator: "\n").map(String.init)
        for bad in [String(text.dropLast()), lines[0...2].joined(separator: "\n") + "\n", ([lines[0], lines[2], lines[3]]).joined(separator: "\n") + "\n",
                    text.replacingOccurrences(of: "\"line\":1", with: "\"line\":3"), text.replacingOccurrences(of: "DIA=", with: "DA=="),
                    text.replacingOccurrences(of: "\"address\":72", with: "\"address\":200"), text.replacingOccurrences(of: "\"answer\":1,", with: ""),
                    lines[0...1].joined(separator: "\n") + "\n" + lines[2].replacing(#/"ns":\d+/#, with: "\"ns\":\(UInt64.max)") + "\n" + lines[3] + "\n",
                    lines[0] + String(repeating: "\n", count: 1 << 20)] {
            #expect(bad != text)
            #expect(throws: BoardRecording.Unusable.damaged) { try BoardRecording(Data(bad.utf8)) }
        }
        #expect(throws: BoardRecording.Unusable.version(2)) { try BoardRecording(Data(text.replacingOccurrences(of: "\"version\":1", with: "\"version\":2").utf8)) }
        #expect(throws: BoardRecording.Unusable.notARecording) { try BoardRecording(Data("{\"format\":\"hanalima-board-events\",\"version\":1}\n".utf8)) }
    }
}
