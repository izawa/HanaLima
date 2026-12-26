import Foundation
import Testing
@testable import LimaKit

struct BoardI2CFaultTests {
    private static let board = BoardDefinition(i2c: [.init(address: 0x48, celsius: 25), .init(address: 0x49, celsius: 25)],
                                               gpio: .init(lines: ["A", "B"]))
    private static let point = I2CMessage(address: 0x48, .write([0])), read = I2CMessage(address: 0x48, .read(2))

    private let faults = BoardFaults()

    private func arm(_ kind: BoardFault.I2CKind, from: Int = 1, count: Int? = nil) throws {
        try faults.arm(.init(.i2c(address: 0x48, kind, from: from, count: count)), on: Self.board)
    }

    private func transfer(_ messages: [I2CMessage], _ bus: inout SimulatedI2CBus) -> [I2CAnswer] {
        faults.transfer(messages) { bus.transfer($0) }
    }

    @Test func aFailureStopsAtThePart() throws {
        var bus = SimulatedI2CBus(Self.board.i2c!)
        try arm(.fail)
        let answers = transfer([.init(address: 0x49, .write([7, 0, 0x80])), .init(address: 0x48, .write([7, 0, 0x80])), Self.read], &bus)
        #expect(answers == [.ok([]), .struck, .skipped])
        #expect(bus.sensors.map(\.offset) == [0, 1], "what came before is done, the part didn't get its own")
        // A transfer that doesn't get to the part, or isn't about it, doesn't count.
        #expect(transfer([.init(address: 0x10, .write([])), Self.read, Self.read], &bus) == [.refused(byte: 0), .skipped, .skipped])
        #expect(transfer([.init(address: 0x49, .read(2))], &bus) == [.ok([0, 0x80])], "the register it wrote")
        #expect(faults.status.map(\.seen) == [1] && faults.status.map(\.struck) == [1])
        // Also one that the part itself would have refused.
        #expect(transfer([.init(address: 0x48, .read(3))], &bus) == [.struck])
    }

    @Test func countsTransfersNotMessages() throws {
        var bus = SimulatedI2CBus(Self.board.i2c!)
        try arm(.replace(Data([1, 2])), from: 3, count: 2)
        let twice = [Self.point, Self.read, .init(address: 0x48, .read(1)), Self.read]
        let plain: [I2CAnswer] = [.ok([]), .ok([0x0C, 0x80]), .ok([0x0C]), .ok([0x0C, 0x80])]
        let other: I2CAnswer = .altered([1, 2], original: [0x0C, 0x80])
        for turn in 1...6 {
            #expect(transfer(twice, &bus) == ([3, 4].contains(turn) ? [.ok([]), other, .ok([0x0C]), other] : plain), "\(turn)")
            // Without a read of two bytes that succeeds.
            #expect(transfer([Self.point, .init(address: 0x48, .read(1)), .init(address: 0x48, .read(0))], &bus).allSatisfy { if case .ok = $0 { true } else { false } })
        }
        let status = try #require(faults.status.first)
        #expect(status.seen == 4 && status.struck == 2 && status.isFinished && !faults.isActive)
        // Its place is free.
        try arm(.fail)
        #expect(faults.isActive)
    }

    @Test func altersWhatWasReadBeforeAFailure() throws {
        var bus = SimulatedI2CBus(Self.board.i2c!)
        try arm(.xor(Data([0x80, 0])))
        #expect(transfer([Self.read, .init(address: 0x10, .read(1)), Self.read], &bus) == [.altered([0x8C, 0x80], original: [0x0C, 0x80]), .refused(byte: 0), .skipped])
    }

    /// As with a part that fails a while: a count for a failure begins with the first one that reaches it.
    @Test func failsTheThirdOnly() throws {
        var bus = SimulatedI2CBus(Self.board.i2c!)
        try arm(.fail, from: 3, count: 1)
        #expect((1...5).map { _ in transfer([Self.read], &bus) == [.struck] } == [false, false, true, false, false])
    }

    /// A real part answers later. What is to fail isn't sent at all, and the fault may be gone,
    /// or another, when the answers come.
    @Test func aPartThatAnswersLater() throws {
        let write = I2CMessage(address: 0x6B, .write([3, 8])), read = I2CMessage(address: 0x6B, .read(1)), other = I2CMessage(address: 0x48, .write([0]))
        func arm(_ kind: BoardFault.I2CKind, from: Int = 1) throws -> BoardFault {
            let fault = BoardFault(.i2c(address: 0x6B, kind, from: from, count: nil))
            #expect(throws: BoardFault.Refusal.invalid) { try faults.arm(fault, on: Self.board) }
            try faults.arm(fault, on: Self.board, realParts: [0x6B])
            return fault
        }
        func counts() -> [[Int]] { faults.status.map { [$0.seen, $0.struck] } }

        // Before it strikes everything is sent, and counted when it comes back.
        var fault = try arm(.fail, from: 2)
        var transfer = faults.begin([write, read])
        #expect(transfer.sent == [write, read] && counts() == [[0, 0]])
        #expect(faults.finish(transfer, [.ok([]), .ok([5])]) == [.ok([]), .ok([5])] && counts() == [[1, 0]])
        // Then nothing of it, or only what comes before.
        transfer = faults.begin([write, read])
        #expect(transfer.sent.isEmpty)
        #expect(faults.finish(transfer, []) == [.struck, .skipped] && counts() == [[2, 1]])
        transfer = faults.begin([other, write, read])
        #expect(transfer.sent == [other])
        #expect(faults.finish(transfer, [.ok([])]) == [.ok([]), .struck, .skipped] && counts() == [[3, 2]])
        transfer = faults.begin([other, write, read])
        #expect(faults.finish(transfer, [.failed(.unknown)]) == [.failed(.unknown), .skipped, .skipped] && counts() == [[3, 2]])
        // Not about the part.
        transfer = faults.begin([other])
        #expect(transfer.sent == [other] && faults.finish(transfer, [.ok([])]) == [.ok([])] && counts() == [[3, 2]])

        // Cleared while the part had it: what wasn't sent has failed all the same.
        transfer = faults.begin([write])
        try faults.clear(fault.id)
        #expect(faults.finish(transfer, []) == [.struck] && counts().isEmpty)
        // And a part's answer stays as it is, also under the next fault.
        fault = try arm(.replace(Data([0x77])))
        transfer = faults.begin([write, read])
        #expect(transfer.sent == [write, read])
        try faults.clear(fault.id)
        #expect(faults.finish(transfer, [.ok([]), .ok([5])]) == [.ok([]), .ok([5])])
        transfer = faults.begin([write, read])
        fault = try arm(.xor(Data([0xF0])))
        #expect(faults.finish(transfer, [.ok([]), .ok([5])]) == [.ok([]), .ok([5])] && counts() == [[0, 0]])
        transfer = faults.begin([write, read])
        #expect(faults.finish(transfer, [.ok([]), .ok([5])]) == [.ok([]), .altered([0xF5], original: [5])] && counts() == [[1, 1]])
        // A read that failed at the part isn't one to change.
        transfer = faults.begin([write, read])
        #expect(faults.finish(transfer, [.ok([]), .failed(.clockHeld)]) == [.ok([]), .failed(.clockHeld)] && counts() == [[1, 1]])
        // Armed again with the ID it had, it is another fault for a transfer that began under the first.
        try faults.clear(fault.id)
        let once = BoardFault(.i2c(address: 0x6B, .replace(Data([0x77])), from: 1, count: 1))
        try faults.arm(once, on: Self.board, realParts: [0x6B])
        transfer = faults.begin([write, read])
        try faults.clear(once.id)
        try faults.arm(once, on: Self.board, realParts: [0x6B])
        #expect(faults.finish(transfer, [.ok([]), .ok([5])]) == [.ok([]), .ok([5])] && counts() == [[0, 0]])
        try faults.clear(once.id)

        // What the USB board sent nothing of didn't get to the part: the fault waits for one that does.
        fault = try arm(.fail, from: 2)
        for reason in [I2CAnswer.Failure.noBoard, .unsupported] {
            transfer = faults.begin([write, read])
            #expect(faults.finish(transfer, [.failed(reason), .skipped]) == [.failed(reason), .skipped] && counts() == [[0, 0]])
        }
        // A part that doesn't answer was tried.
        transfer = faults.begin([write, read])
        #expect(faults.finish(transfer, [.refused(byte: 0), .skipped]) == [.refused(byte: 0), .skipped] && counts() == [[1, 0]])
        transfer = faults.begin([write, read])
        #expect(transfer.sent.isEmpty && faults.finish(transfer, []) == [.struck, .skipped] && counts() == [[2, 1]])
    }

    /// The simulated sensors, and the USB board's parts once they are known.
    @Test func whatAFaultCanBeAbout() {
        func parts(_ sensors: [UInt8], _ hardware: BoardStatus.Hardware?) -> [UInt8] {
            BoardStatus(runID: UUID(), sensors: sensors.map { .init(address: $0, celsius: 25, offset: 0, reading: 25) }, lines: [], lastEvent: 0,
                        hardware: hardware).faultableParts
        }
        #expect(parts([0x48], nil) == [0x48])
        #expect(parts([0x48], .init(serial: "A", state: .connected)) == [0x48])
        #expect(parts([0x48], .init(serial: "A", state: .connected, partAddresses: [0x6B])) == [0x48, 0x6B])
        #expect(parts([], .init(serial: "A", state: .missing)) == [])
        #expect(parts([0x6B], .init(serial: "A", state: .connected, partAddresses: [0x6B])) == [0x6B])
    }

    /// Another part may be there when the USB board is back.
    @Test func endsWithItsPart() throws {
        let real = BoardFault(.i2c(address: 0x4B, .fail, from: 1, count: nil))
        #expect(throws: BoardFault.Refusal.invalid) { try faults.arm(real, on: Self.board) }
        try faults.arm(real, on: Self.board, realParts: [0x40, 0x4B])
        #expect(faults.clearI2C(unlessAbout: [0x48, 0x40, 0x4B]) == nil && faults.isActive)
        #expect(faults.clearI2C(unlessAbout: [0x48]) == real && faults.status.isEmpty)
        #expect(faults.clearI2C(unlessAbout: []) == nil)
    }

    @Test func recordsBothValues() {
        let record = I2CRecord([(Self.point, .ok([])), (Self.read, .altered([0x2D, 0], original: [0x0C, 0x80]))], duration: 0)
        #expect(record.succeeded && record.isInjected)
        #expect(record.messages[1].data == Data([0x2D, 0]) && record.messages[1].injected == .bytes(original: Data([0x0C, 0x80])))
        var decoder = I2CDecoder(BoardDefinition(i2c: [.init(address: 0x48, celsius: 25)]), fromStart: true)
        let meanings = decoder.decodeWithOriginals(record)
        #expect(meanings[1].meaning == .temperature(90) && meanings[1].original == .temperature(25))
        // Also when it is too far back to be kept.
        let long = I2CRecord(Array(repeating: (Self.point, .ok([])), count: 64) + [(Self.read, .altered([1, 2], original: [3, 4])), (Self.read, .refused(byte: 0))], duration: 0)
        #expect(long.isInjected && long.messages.count == 64)
        let failed = I2CRecord([(Self.read, .struck)], duration: 0).messages[0]
        #expect(failed.outcome == .failed && failed.injected == .failure && failed.refusedByte == 0)
    }

    @Test(arguments: [
        .i2c(address: 0x4A, .fail, from: 1, count: nil), .i2c(address: 0x48, .fail, from: 0, count: nil), .i2c(address: 0x48, .fail, from: 1, count: 0),
        .i2c(address: 0x48, .replace(Data()), from: 1, count: 1), .i2c(address: 0x48, .replace(Data([1, 2, 3])), from: 1, count: 1),
        .i2c(address: 0x48, .xor(Data([0, 0])), from: 1, count: 1),
        .gpio(line: 2, .invert), .gpio(line: -1, .invert), .gpio(line: 0, .chatter(times: 0, milliseconds: 20)),
        .gpio(line: 0, .chatter(times: 21, milliseconds: 20)), .gpio(line: 0, .chatter(times: 3, milliseconds: 201)),
    ] as [BoardFault.Target])
    func refusesWhatDoesNotFit(target: BoardFault.Target) {
        #expect(throws: BoardFault.Refusal.invalid) { try faults.arm(.init(target), on: Self.board) }
    }

    @Test func readsBytes() {
        for text in ["0C 80", "0c80", " 0x0C  0x80 "] { #expect(BoardFault.bytes(hex: text) == Data([0x0C, 0x80])) }
        for text in ["", " ", "0", "0C 8", "0x", "+1", "G0", "０C"] { #expect(BoardFault.bytes(hex: text) == nil, "\(text)") }
        #expect(BoardFault.celsius(Data([0x2D, 0])) == 90 && BoardFault.celsius(Data([1])) == nil)
    }

    @Test func oneOnEachBus() throws {
        let first = BoardFault(.gpio(line: 0, .invert))
        try faults.arm(first, on: Self.board)
        try arm(.fail)
        #expect(throws: BoardFault.Refusal.armed) { try arm(.fail) }
        #expect(throws: BoardFault.Refusal.invalid) { try BoardFaults.twice(first.id) }
        #expect(throws: BoardFault.Refusal.gone) { try faults.clear(UUID()) }
        #expect(try faults.clear(first.id) == first)
        #expect(faults.status.count == 1)
        let request = DriverControl.Request(op: .boardArm, boardFault: first)
        #expect(try JSONDecoder().decode(DriverControl.Request.self, from: JSONEncoder().encode(request)).boardFault == first)
    }
}

extension BoardFaults {
    fileprivate static func twice(_ id: UUID) throws {
        let faults = BoardFaults(), board = BoardDefinition(i2c: [.init(address: 0x48, celsius: 25)], gpio: .init(lines: ["A"]))
        try faults.arm(.init(id: id, .gpio(line: 0, .invert)), on: board)
        try faults.arm(.init(id: id, .i2c(address: 0x48, .fail, from: 1, count: nil)), on: board)
    }
}

/// Line 0 LED — 1 SENSE, 2 FREE. SENSE has the fault.
struct BoardGPIOFaultTests {
    private final class Events { var all: [BoardEvent.Kind] = [] }

    private let events = Events()
    private var gpio: VirtioGPIO<Int>

    init() {
        gpio = VirtioGPIO(.init(lines: ["LED", "SENSE", "FREE"], wires: [["LED", "SENSE"]])) { [events] in events.all.append($0) }
        // SENSE reads LED and waits for both edges.
        send(3, 1, 2)
        send(3, 0, 1)
        send(6, 1, 3)
        wait()
        events.all = []
    }

    @discardableResult
    private mutating func send(_ type: UInt8, _ line: UInt8, _ value: UInt8) -> UInt8? {
        gpio.request(Data([type, 0, line, 0, value, 0, 0, 0]), writableBytes: 2, element: 0).last?.data?.last
    }

    private mutating func wait() { _ = gpio.waitForInterrupt(Data([1, 0]), writableBytes: 1, element: 1) }
    private var line: BoardStatus.Line { gpio.status(names: ["", "", ""])[1] }

    /// What happened since the last call; the guest is ready for the next interrupt again.
    private mutating func happened() -> [BoardEvent.Kind] {
        wait()
        defer { events.all = [] }
        return events.all
    }

    private func level(_ high: Bool, _ cause: BoardEvent.Cause) -> [BoardEvent.Kind] { [.level(line: 1, high: high, cause: cause), .interrupt(line: 1)] }
    private func source(_ high: Bool, _ cause: BoardEvent.Cause = .fault) -> [BoardEvent.Kind] { [.source(line: 1, high: high, cause: cause)] }

    @Test mutating func aStuckLineHidesItsSource() {
        _ = gpio.setFault((1, .stuck(true)))
        #expect(happened() == source(false) + level(true, .fault))
        #expect(send(4, 1, 0) == 1 && send(4, 0, 0) == 0, "the other end keeps its value")
        send(5, 0, 1)
        #expect(happened() == [.level(line: 0, high: true, cause: .guest)] + source(true, .wire))
        send(5, 0, 0)
        #expect(line.high && !line.source)
        events.all = []
        _ = gpio.setFault(nil)
        #expect(happened() == level(false, .fault))
    }

    @Test mutating func anInvertedLineHasTheOtherEdge() {
        _ = gpio.setFault((1, .invert))
        #expect(happened() == source(false) + level(true, .fault))
        send(5, 0, 1)
        #expect(happened() == [.level(line: 0, high: true, cause: .guest)] + source(true, .wire) + level(false, .fault), "the filter for faults shows both")
    }

    @Test mutating func onlyAnInputHasTheFault() {
        _ = gpio.setFault((1, .stuck(true)))
        send(6, 1, 0)
        send(3, 1, 0)
        #expect(!line.high)
        send(5, 1, 0)
        send(3, 1, 1)
        #expect(!line.high && send(4, 1, 0) == 0, "an output has its own value")
        events.all = []
        send(3, 1, 2)
        #expect(events.all == [.direction(line: 1, from: .output, to: .input), .level(line: 1, high: true, cause: .fault)], "no edge")
        gpio.reset()
        #expect(!line.high && gpio.isFree)
        send(3, 1, 2)
        #expect(line.high, "it outlives a restart")
    }

    @Test mutating func aLevelIsReportedWhileTheFaultLasts() {
        send(6, 1, 4)
        wait()
        events.all = []
        _ = gpio.setFault((1, .stuck(true)))
        #expect(happened() == source(false) + level(true, .fault) + [.interrupt(line: 1)])
        _ = gpio.setFault(nil)
        events.all = []
        wait()
        #expect(events.all.isEmpty && gpio.heldCount == 1)
    }

    @Test mutating func aChangeChattersAndSettles() {
        _ = gpio.setFault((1, .chatter(times: 2, milliseconds: 5)))
        #expect(happened() == source(false) && gpio.flipInterval == nil)
        send(5, 0, 1)
        #expect(happened() == [.level(line: 0, high: true, cause: .guest)] + source(true, .wire) + level(true, .wire))
        #expect(gpio.flipInterval == 5_000_000)
        for high in [false, true, false, true] {
            #expect(gpio.flipInterval != nil)
            let step = gpio.bounceStep
            _ = gpio.flip()
            #expect(happened() == level(high, .fault) && gpio.bounceStep != step)
        }
        #expect(gpio.flipInterval == nil && line.high)
        // Another change in the middle starts again, from its own value.
        send(5, 0, 0)
        _ = gpio.flip()
        #expect(line.high && !line.source)
        send(5, 0, 1)
        #expect(line.high && line.source)
        for high in [false, true, false, true] {
            _ = gpio.flip()
            #expect(line.high == high)
        }
        #expect(gpio.flipInterval == nil)
        // Clearing it, a restart and another direction end it at once.
        for end in 0..<3 {
            send(5, 0, line.source ? 0 : 1)
            _ = gpio.flip()
            #expect(line.high != line.source)
            switch end {
            case 0: send(3, 1, 1); send(3, 1, 2)
            case 1:
                _ = gpio.setFault(nil)
                #expect(gpio.flipInterval == nil && line.high == line.source)
                _ = gpio.setFault((1, .chatter(times: 1, milliseconds: 1)))
            default: gpio.reset()
            }
            #expect(gpio.flipInterval == nil && line.high == line.source)
        }
    }
}
