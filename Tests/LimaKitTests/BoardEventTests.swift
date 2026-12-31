import Foundation
import Testing
@testable import LimaKit

struct BoardTraceTests {
    private func trace(_ count: Int, _ kind: BoardEvent.Kind = .interrupt(line: 0)) -> BoardTrace {
        let trace = BoardTrace()
        for _ in 0..<count { trace.record(kind) }
        return trace
    }

    @Test func givesWhatCameAfterAnEvent() {
        let trace = trace(3)
        #expect(trace.events(after: 0).map(\.sequence) == [1, 2, 3])
        #expect(trace.events(after: 2).map(\.sequence) == [3])
        #expect(trace.events(after: 3).isEmpty)
        #expect(trace.events(after: .max).isEmpty)
        #expect(BoardTrace().events(after: 0).isEmpty)
    }

    @Test func dropsTheOldestAndBatchesTheRest() {
        let trace = trace(BoardTrace.capacity + 10)
        var numbers: [UInt64] = []
        while case let batch = trace.events(after: numbers.last ?? 0), !batch.isEmpty {
            #expect(batch.count <= BoardTrace.maxBatch)
            numbers += batch.map(\.sequence)
        }
        #expect(numbers == Array(11...UInt64(BoardTrace.capacity + 10)))
        let times = trace.events(after: 0).map(\.time)
        #expect(times == times.sorted())
    }

    @Test func aPauseIsOneEvent() {
        let trace = BoardTrace()
        for paused in [true, true, false, false] { trace.setPaused(paused) }
        #expect(trace.events(after: 0).map(\.kind) == [.paused, .resumed])
    }

    /// The largest transfers: base64 of 0xFF is all slashes, which JSON escapes.
    @Test func aBatchFitsItsLimitAsJSON() throws {
        let message = I2CMessage(address: 0x7F, .write(Array(repeating: 0xFF, count: 65535)))
        let record = I2CRecord(Array(repeating: (message, nil), count: 65), instead: .unfinished, duration: .max)
        #expect(record.messages.count == 64)
        #expect(record.messageCount == 65)
        #expect(record.messages.map(\.data.count).prefix(5) == [64, 64, 64, 64, 0])
        let trace = trace(BoardTrace.capacity, .i2c(record))
        let batch = trace.events(after: 0)
        #expect(batch.count > 10)
        #expect(batch[0].sequence > 1)  // By weight, before the number of events.
        #expect(try JSONEncoder().encode(batch).count <= BoardTrace.maxBatchWeight)
        #expect(try JSONDecoder().decode([BoardEvent].self, from: JSONEncoder().encode(batch)) == batch)
    }

    @Test func aFailureTooFarBackIsKept() {
        let ok = I2CMessage(address: 0x48, .write([]))
        let record = I2CRecord(Array(repeating: (ok, .ok([])), count: 70) + [(I2CMessage(address: 0x10, .read(1)), .refused(byte: 0))], duration: 0)
        #expect(record.messages.count == 64)
        #expect(!record.succeeded)
        #expect(record.messages.last?.address == 0x10)
        let malformed = I2CRecord(Array(repeating: (ok, nil), count: 70) + [(nil, nil)], duration: 0)
        #expect(malformed.messages.last?.outcome == .malformed)
    }
}

struct BoardRecordingTests {
    private final class Log { var kinds: [BoardEvent.Kind] = [] }
    private let log = Log()

    private func request(_ address: UInt8, read count: Int? = nil, write bytes: [UInt8] = [], more: Bool = false, flags: UInt8 = 0) -> VirtioI2CRequest {
        VirtioI2CRequest(header: Data([address << 1, 0, 0, 0, (more ? 1 : 0) | (count == nil ? 0 : 2) | flags, 0, 0, 0]),
                         readableBytes: bytes.count, writableBytes: (count ?? 0) + 1) { _ in Data(bytes) }
    }

    /// "address direction length data outcome" for each message of the last transfer.
    private var last: [String]? {
        guard case .i2c(let record) = log.kinds.last else { return nil }
        return record.messages.map { "\($0.address) \($0.isRead ? "r" : "w") \($0.length) \(Array($0.data)) \($0.outcome)" }
    }

    @Test func transfersAndWhyTheyFailed() {
        var bus = SimulatedI2CBus([.init(address: 0x48, celsius: 25)])
        var transfer = VirtioI2CTransfer<Int>(record: { [log] in log.kinds.append($0) })
        func send(_ requests: VirtioI2CRequest...) { for request in requests { _ = transfer.receive(request, element: 0) { bus.transfer($0, time: $1) } } }

        send(request(0x48, write: [0], more: true), request(0x48, read: 2))
        #expect(last == ["72 w 1 [0] ok", "72 r 2 [12, 128] ok"])
        send(request(0x48, write: [0], more: true), request(0x10, read: 2, more: true), request(0x48, read: 2))
        #expect(last == ["72 w 1 [0] ok", "16 r 2 [] failed", "72 r 2 [] skipped"])
        send(request(0x48, write: [0], more: true), request(0x48, flags: 4))
        #expect(last == ["72 w 1 [0] skipped", "0 w 0 [] malformed"])
        send(request(0x48, write: [0], more: true))
        let count = log.kinds.count
        _ = transfer.giveUp()
        #expect(last == ["72 w 1 [0] unfinished"])
        send(request(0x48, read: 1))
        #expect(last == ["72 r 1 [] unfinished"])
        #expect(log.kinds.count == count + 2)
        // Still recording after a reset, which itself is the device's to report.
        transfer.reset()
        send(request(0x48, read: 2))
        #expect(last == ["72 r 2 [12, 128] ok"])
    }

    @Test func linesAndTheirCauses() throws {
        var gpio = VirtioGPIO<String>(.init(lines: ["LED", "SENSE", "BUTTON"], wires: [["LED", "SENSE"]]), record: { [log] in log.kinds.append($0) })
        func send(_ type: UInt8, _ line: UInt8, _ value: UInt8) {
            _ = gpio.request(Data([type, 0, line, 0, value, 0, 0, 0]), writableBytes: 2, element: "r")
        }
        func events(_ body: () throws -> Void) rethrows -> [BoardEvent.Kind] {
            log.kinds = []
            try body()
            return log.kinds
        }
        #expect(events { send(3, 1, 2); send(3, 0, 1); send(6, 1, 3) } == [
            .direction(line: 1, from: .none, to: .input), .direction(line: 0, from: .none, to: .output), .trigger(line: 1, from: .off, to: .both)])
        #expect(events { send(5, 0, 1) } == [.level(line: 0, high: true, cause: .guest), .level(line: 1, high: true, cause: .wire)])
        // Reading a value and setting the same one again would only push the rest out.
        #expect(events { send(5, 0, 1); send(4, 1, 0); send(6, 1, 3) }.isEmpty)
        #expect(events { _ = gpio.waitForInterrupt(Data([1, 0]), writableBytes: 1, element: "e") } == [.interrupt(line: 1)])
        #expect(events { _ = gpio.waitForInterrupt(Data([1, 0]), writableBytes: 1, element: "e"); send(6, 1, 0) } == [.trigger(line: 1, from: .both, to: .off)])
        #expect(try events { _ = try gpio.setOutside(true, of: 2) }.isEmpty)  // Nobody reads it yet.
        #expect(events { send(3, 2, 2) } == [.direction(line: 2, from: .none, to: .input), .level(line: 2, high: true, cause: .guest)])
        #expect(try events { _ = try gpio.setOutside(false, of: 2) } == [.level(line: 2, high: false, cause: .outside)])
    }
}

struct OutsideValueTests {
    /// 0 LED — 1 SENSE, 2 BUTTON.
    private static let names = ["LED", "SENSE", "BUTTON"]
    private var gpio = VirtioGPIO<String>(.init(lines: names, wires: [["LED", "SENSE"]]))

    private mutating func send(_ type: UInt8, _ line: UInt8, _ value: UInt8) -> [String] {
        gpio.request(Data([type, 0, line, 0, value, 0, 0, 0]), writableBytes: 2, element: "r").map(\.element)
    }
    private mutating func wait(_ line: UInt8, _ element: String) -> [String] {
        gpio.waitForInterrupt(Data([line, 0]), writableBytes: 1, element: element).map(\.element)
    }
    private mutating func set(_ high: Bool, _ line: Int) -> [String]? { try? gpio.setOutside(high, of: line).map(\.element) }
    private var levels: [Bool] { gpio.status(names: Self.names).map(\.high) }

    @Test mutating func bothEndsOfAWireFeelIt() {
        for line: UInt8 in 0...2 { _ = send(3, line, 2); _ = send(6, line, 3) }
        for line: UInt8 in 0...2 { #expect(wait(line, "\(line)") == []) }
        #expect(set(true, 1) == ["1", "0"])
        #expect(levels == [true, true, false])
        #expect(set(true, 0) == [])
        #expect(set(true, 2) == ["2"])
        #expect(set(true, 3) == nil)
    }

    @Test mutating func anOutputWinsAndTheValueComesBackAfterIt() {
        _ = send(3, 1, 2)
        #expect(set(true, 1) == [])
        _ = send(3, 0, 1)
        #expect(levels == [false, false, false])
        #expect(set(false, 0) == nil)
        #expect(set(false, 1) == nil)
        _ = send(3, 0, 0)
        #expect(levels == [false, true, false])
        // Freeing the line and restarting the guest don't change what is outside.
        _ = send(3, 1, 0)
        gpio.reset()
        #expect(levels == [false, false, false])
        _ = send(3, 1, 2)
        #expect(levels == [false, true, false])
    }

    @Test mutating func aLevelInterruptFollowsIt() {
        _ = send(3, 2, 2)
        _ = send(6, 2, 4)
        #expect(wait(2, "a") == [])
        #expect(set(true, 2) == ["a"])
        #expect(wait(2, "b") == ["b"])
        #expect(set(false, 2) == [])
        #expect(wait(2, "c") == [])
    }

    @Test mutating func twoOutputsThatDisagree() {
        _ = send(3, 0, 1)
        _ = send(3, 1, 1)
        _ = send(5, 0, 1)
        let status = BoardStatus(runID: UUID(), sensors: [], lines: gpio.status(names: Self.names), lastEvent: 0)
        #expect(status.isInConflict(0) && status.isInConflict(1) && !status.isInConflict(2))
        #expect(status.isDriven(1) && !status.isDriven(2))
    }
}

struct I2CDecoderTests {
    private typealias Meaning = I2CDecoder.Meaning

    private func record(_ messages: [I2CMessage], _ bus: inout SimulatedI2CBus) -> I2CRecord {
        I2CRecord(zip(messages, bus.transfer(messages)).map { ($0, $1) }, duration: 0)
    }

    /// Whatever is written, a read is understood as the register the sensor really gave.
    @Test func followsTheSensorThroughRandomTransfers() {
        var random = SystemRandomNumberGenerator()
        var bus = SimulatedI2CBus([.init(address: 0x48, celsius: 25), .init(address: 0x49, celsius: -25)])
        var shadow: [UInt8: TMP117] = [0x48: TMP117(celsius: 25), 0x49: TMP117(celsius: -25)]
        var decoder = I2CDecoder(BoardDefinition(i2c: [.init(address: 0x48, celsius: 25), .init(address: 0x49, celsius: -25)]), fromStart: true)
        for _ in 0..<5000 {
            let address = UInt8.random(in: 0x48...0x49, using: &random)
            let register = ([0, 1, 2, 3, 7, 0x0F, 5] as [UInt8]).randomElement(using: &random)!
            let choices: [[UInt8]] = [[], [register], [register, .random(in: 0...255), .random(in: 0...255)], [register, 1]]
            let bytes = choices.randomElement(using: &random)!
            let meanings = decoder.decode(record([.init(address: address, .write(bytes)), .init(address: address, .read(2))], &bus))
            guard shadow[address]!.write(bytes) == .ok([]) else {
                #expect(meanings[1] == nil)
                continue
            }
            let value = shadow[address]!.read(2).bytes!.reduce(0) { $0 << 8 | UInt16($1) }, celsius = Double(Int16(bitPattern: value)) / 128
            let expected: Meaning = switch shadow[address]!.pointer {
            case .temperature: .temperature(celsius)
            case .configuration: .configuration(value)
            case .highLimit: .highLimit(celsius)
            case .lowLimit: .lowLimit(celsius)
            case .offset: .offset(celsius)
            case .deviceID: .deviceID(value)
            }
            #expect(meanings[1] == expected)
        }
    }

    @Test func saysSoWhenItMissedTheRegister() {
        var bus = SimulatedI2CBus([.init(address: 0x48, celsius: -10.5)])
        // A real one also has registers that aren't simulated.
        var real = I2CDecoder(BoardDefinition(i2c: [.init(address: 0x48, celsius: 25)], real: [0x48]), fromStart: true)
        func pass(_ direction: I2CMessage.Direction, _ bytes: [UInt8] = []) -> I2CDecoder.Meaning? {
            real.decode(I2CRecord([(I2CMessage(address: 0x48, direction), .ok(bytes))], duration: 0))[0]
        }
        #expect(pass(.read(2), [0x0C, 0x80]) == .unknownRegister)
        _ = pass(.write([0]))
        #expect(pass(.read(2), [0x0C, 0x80]) == .temperature(25))
        _ = pass(.write([5]))
        #expect(pass(.read(2), [0x0C, 0x80]) == .unknownRegister)
        var decoder = I2CDecoder(BoardDefinition(i2c: [.init(address: 0x48, celsius: -10.5)]), fromStart: false)
        let read = I2CMessage(address: 0x48, .read(2))
        #expect(decoder.decode(record([read], &bus)) == [.unknownRegister])
        #expect(decoder.decode(record([.init(address: 0x48, .write([0])), read], &bus)) == [nil, .temperature(-10.5)])
        #expect(decoder.decode(record([read], &bus)) == [.temperature(-10.5)])
        #expect(decoder.decode(record([.init(address: 0x48, .read(1)), .init(address: 0x10, .read(2))], &bus)) == [nil, nil])
    }
}
