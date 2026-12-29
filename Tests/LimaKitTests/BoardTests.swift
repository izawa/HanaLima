import Foundation
import Testing
@testable import LimaKit

struct TMP117Tests {
    // #expect can't call a mutating method itself.
    private func write(_ sensor: inout TMP117, _ bytes: [UInt8]) -> Bool { sensor.write(bytes) == .ok([]) }

    private func read(_ register: UInt8, of sensor: inout TMP117) -> [UInt8]? {
        #expect(write(&sensor, [register]))
        return sensor.read(2).bytes
    }

    @Test(arguments: [(25.0, [0x0C, 0x80]), (-25, [0xF3, 0x80]), (0, [0, 0]), (-0.0078125, [0xFF, 0xFF]), (100, [0x32, 0])] as [(Double, [UInt8])])
    func temperatureMatchesTheDataSheet(celsius: Double, bytes: [UInt8]) {
        #expect(TMP117(celsius: celsius).read(2).bytes == bytes)
    }

    @Test func registersAfterPowerUp() {
        var sensor = TMP117(celsius: 25)
        #expect(read(0x01, of: &sensor) == [0x22, 0x20])
        #expect(read(0x02, of: &sensor) == [0x60, 0])
        #expect(read(0x03, of: &sensor) == [0x80, 0])
        #expect(read(0x07, of: &sensor) == [0, 0])
        #expect(read(0x0F, of: &sensor) == [0x01, 0x17])
        #expect(sensor.read(2).bytes == [0x01, 0x17])  // The pointer stays.
        #expect(sensor.read(1).bytes == [0x01])
        #expect(sensor.read(0).bytes == [])
    }

    @Test func offsetIsAddedAndSaturates() {
        var sensor = TMP117(celsius: 25)
        #expect(write(&sensor, [0x07, 0xFF, 0x80]))  // -1 °C
        #expect(read(0, of: &sensor) == [0x0C, 0])
        #expect(write(&sensor, [0x07, 0x7F, 0xFF]))
        #expect(read(0, of: &sensor) == [0x7F, 0xFF])
        sensor = TMP117(celsius: -25)
        #expect(write(&sensor, [0x07, 0x80, 0]))
        #expect(read(0, of: &sensor) == [0x80, 0])
    }

    @Test func storesLimitsAndConfiguration() {
        var sensor = TMP117(celsius: 25)
        #expect(write(&sensor, [0x02, 0x12, 0x34]))
        #expect(sensor.read(2).bytes == [0x12, 0x34])
        #expect(write(&sensor, [0x01, 0xF6, 0x21]))  // Shutdown; flags and the unused bit are ignored.
        #expect(sensor.read(2).bytes == [0x26, 0x20])
        #expect(write(&sensor, [0x01, 0x0A, 0x20]))  // 10 reads back as 00.
        #expect(sensor.read(2).bytes == [0x22, 0x20])
        #expect(write(&sensor, [0x01, 0x0E, 0x20]))  // One-shot ends in shutdown.
        #expect(sensor.read(2).bytes == [0x26, 0x20])
        #expect(write(&sensor, [0x01, 0, 0x02]))  // Soft reset.
        #expect(read(0x02, of: &sensor) == [0x60, 0])
        #expect(read(0x01, of: &sensor) == [0x22, 0x20])
        #expect(read(0, of: &sensor) == [0x0C, 0x80])
    }

    @Test func readOnlyRegistersIgnoreWrites() {
        var sensor = TMP117(celsius: 25)
        #expect(write(&sensor, [0x0F, 1, 2]))
        #expect(sensor.read(2).bytes == [0x01, 0x17])
    }

    @Test(arguments: [[0x05], [0x07, 1], [0x07, 1, 2, 3], [0xFF, 0, 0]] as [[UInt8]])
    func refusedWritesChangeNothing(bytes: [UInt8]) {
        var sensor = TMP117(celsius: 25)
        #expect(sensor.write(bytes) == .refused(byte: [1, 3].contains(bytes.count) ? 1 : nil))
        #expect(sensor.read(2).bytes == [0x0C, 0x80])
        #expect(sensor.read(3) == .refused(byte: nil))
        #expect(sensor.read(-1) == .refused(byte: nil))
    }
}

struct SimulatedI2CBusTests {
    private var bus = SimulatedI2CBus([.init(address: 0x48, celsius: 25), .init(address: 0x49, celsius: -25)])

    private mutating func transfer(_ messages: [I2CMessage]) -> [I2CAnswer] { bus.transfer(messages) }

    @Test mutating func addressesReachTheirOwnSensor() {
        #expect(transfer([.init(address: 0x48, .read(2)), .init(address: 0x49, .read(2))]) == [.ok([0x0C, 0x80]), .ok([0xF3, 0x80])])
        #expect(transfer([.init(address: 0x49, .write([]))]) == [.ok([])])
        #expect(transfer([.init(address: 0x4A, .write([]))]) == [.refused(byte: 0)])
    }

    /// The pointer set before the failure stays; the write after it is not carried out.
    @Test mutating func aFailureStopsTheTransferButUndoesNothing() {
        #expect(transfer([.init(address: 0x48, .write([0x0F])), .init(address: 0x10, .read(1)),
                              .init(address: 0x49, .write([0x0F]))]) == [.ok([]), .refused(byte: 0), .skipped])
        #expect(transfer([.init(address: 0x48, .read(2)), .init(address: 0x49, .read(2))]) == [.ok([0x01, 0x17]), .ok([0xF3, 0x80])])
    }
}

struct VirtioI2CTests {
    private var transfer = VirtioI2CTransfer<Int>()
    private var executed: [[I2CMessage]] = []

    private static func request(_ address: UInt8, read count: Int? = nil, write bytes: [UInt8] = [], more: Bool = false) -> VirtioI2CRequest {
        VirtioI2CRequest(header: Data([address << 1, 0, 0, 0, (more ? 1 : 0) | (count == nil ? 0 : 2), 0, 0, 0]),
                         readableBytes: bytes.count, writableBytes: (count ?? 0) + 1) { _ in Data(bytes) }
    }

    /// Every message succeeds, except at address 0x10.
    private mutating func receive(_ request: VirtioI2CRequest, _ element: Int) -> [[UInt8]] {
        transfer.receive(request, element: element) { messages, _ in
            executed.append(messages)
            return messages.map { message in
                guard message.address != 0x10 else { return .refused(byte: 0) }
                if case .read(let count) = message.direction { return .ok(Array(repeating: 7, count: count)) }
                return .ok([])
            }
        }.map { [UInt8($0.element)] + ($0.data.map(Array.init) ?? [0xEE]) }
    }

    private mutating func giveUp() -> [Int] { transfer.giveUp().map(\.element) }

    @Test func parsesTheHeader() {
        let write = Self.request(0x48, write: [1, 2])
        #expect(write.message == I2CMessage(address: 0x48, .write([1, 2])))
        #expect(!write.more)
        let read = Self.request(0x7F, read: 2, more: true)
        #expect(read.message == I2CMessage(address: 0x7F, .read(2)))
        #expect(read.more)
        #expect(Self.request(0x48, read: 0).message == I2CMessage(address: 0x48, .read(0)))
        #expect(Self.request(0x48).message == I2CMessage(address: 0x48, .write([])))
        #expect(Self.request(0x48, read: 65535).message != nil)
    }

    @Test(arguments: [
        ([0x91, 0, 0, 0, 0, 0, 0, 0], 0, 1),  // bit 0 of the address
        ([0x90, 1, 0, 0, 0, 0, 0, 0], 0, 1),  // more than 7 bits
        ([0x90, 0, 0, 0, 4, 0, 0, 0], 0, 1),  // unknown flags
        ([0x90, 0, 0, 0, 0, 0, 0, 1], 0, 1),
        ([0x90, 0, 0, 0, 0, 0, 0, 0], 1, 0),  // no room for the status
        ([0x90, 0, 0, 0, 0, 0, 0, 0], 1, 2),  // a write with room for data
        ([0x90, 0, 0, 0, 2, 0, 0, 0], 1, 3),  // a read with data
        ([0x90, 0, 0, 0, 2, 0, 0, 0], 0, 65537),
        ([0x90, 0, 0, 0, 0, 0, 0, 0], 65536, 1),
        ([0x90, 0, 0, 0], 0, 1),
    ] as [([UInt8], Int, Int)])
    func refusesWhatLinuxDoesNotSend(header: [UInt8], readable: Int, writable: Int) {
        let request = VirtioI2CRequest(header: Data(header), readableBytes: readable, writableBytes: writable) { _ in
            Issue.record("read the payload of a malformed request")
            return Data()
        }
        #expect(request.message == nil)
        #expect(request.reply(nil)?.last == ((1...65536).contains(writable) ? 1 : nil))
        #expect(request.reply(nil)?.count == ((1...65536).contains(writable) ? writable : nil))
    }

    @Test mutating func answersACompleteTransferLastRequestFirst() {
        #expect(receive(Self.request(0x48, write: [0], more: true), 1) == [])
        #expect(receive(Self.request(0x48, read: 2), 2) == [[2, 7, 7, 0], [1, 0]])
        #expect(executed == [[.init(address: 0x48, .write([0])), .init(address: 0x48, .read(2))]])
        #expect(!transfer.isWaiting)
        #expect(receive(Self.request(0x48), 3) == [[3, 0]])
    }

    @Test mutating func aFailedReadIsPaddedUpToItsStatus() {
        #expect(receive(Self.request(0x48, more: true), 1) == [])
        #expect(receive(Self.request(0x10, read: 2), 2) == [[2, 0, 0, 1], [1, 0]])
    }

    @Test mutating func aMalformedRequestFailsTheWholeTransfer() {
        #expect(receive(Self.request(0x48, more: true), 1) == [])
        let malformed = VirtioI2CRequest(header: Data([0x91, 0, 0, 0, 1, 0, 0, 0]), readableBytes: 0, writableBytes: 1) { _ in Data() }
        #expect(receive(malformed, 2) == [])
        #expect(receive(Self.request(0x48), 3) == [[3, 1], [2, 1], [1, 1]])
        #expect(executed.isEmpty)
        #expect(receive(Self.request(0x48), 4) == [[4, 0]])
    }

    @Test mutating func givesUpOnATransferWithoutAnEnd() {
        #expect(receive(Self.request(0x48, more: true), 1) == [])
        #expect(receive(Self.request(0x48, more: true), 2) == [])
        #expect(transfer.isWaiting)
        #expect(giveUp() == [2, 1])
        #expect(!transfer.isWaiting)
        // The rest of it is refused, then a new transfer works.
        #expect(receive(Self.request(0x48, more: true), 3) == [])
        #expect(receive(Self.request(0x48), 4) == [[4, 1], [3, 1]])
        #expect(executed.isEmpty)
        #expect(receive(Self.request(0x48), 5) == [[5, 0]])
    }

    /// Each request can have 64 KiB, and the driver would keep them all.
    @Test mutating func endsATransferThatOnlyGrows() {
        let more = Self.request(0x48, more: true), limit = VirtioI2CTransfer<Int>.maxRequests
        for round in 1...2 {
            for index in 1..<limit { #expect(later(more, index).isEmpty) }
            let replies = later(more, limit)
            #expect(replies.map(\.element) == (1...limit).reversed(), "round \(round)")
            #expect(replies.allSatisfy { $0.data == Data([1]) })
            #expect(!transfer.isWaiting)
        }
        #expect(receive(Self.request(0x48), 1) == [[1, 1]])  // still the end of that one
        #expect(receive(Self.request(0x48), 2) == [[2, 0]])
        #expect(executed.count == 1)
    }

    @Test mutating func resetForgetsTheTransfer() {
        #expect(receive(Self.request(0x48, more: true), 1) == [])
        transfer.reset()
        #expect(giveUp().isEmpty)
        #expect(receive(Self.request(0x48), 2) == [[2, 0]])
        #expect(executed.last?.count == 1)
    }

    private mutating func later(_ request: VirtioI2CRequest, _ element: Int) -> [VirtioReply<Int>] {
        transfer.receive(request, element: element) { _, _ in nil }
    }

    /// The parts are at the end of a cable: the requests stay with the transfer until the answers come.
    @Test mutating func answersLater() {
        for round in 1...2 {
            #expect(later(Self.request(0x6B, more: true), 1).isEmpty)
            #expect(transfer.isWaiting && !transfer.isExecuting)
            #expect(later(Self.request(0x6B, read: 1), 2).isEmpty)
            // Not a transfer without an end: nothing may give up on it.
            #expect(!transfer.isWaiting && transfer.isExecuting)
            #expect(giveUp().isEmpty)
            if round == 1 {
                let replies = transfer.finish([.ok([]), .ok([7])])
                #expect(replies.map(\.element) == [2, 1])
                #expect(replies.map(\.data) == [Data([7, 0]), Data([0])])
            } else {
                transfer.reset()
            }
            #expect(!transfer.isWaiting && !transfer.isExecuting)
            #expect(transfer.finish([.ok([]), .ok([7])]).isEmpty)
        }
        #expect(receive(Self.request(0x48), 3) == [[3, 0]])
    }
}

struct BoardDefinitionTests {
    private func load(_ json: String?) throws -> BoardDefinition {
        let dir = FileManager.default.temporaryDirectory.appending(path: "hanalima-board-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        if let json { try Data(json.utf8).write(to: BoardDefinition.url(instanceDir: dir, id: id)) }
        return try BoardDefinition.load(instanceDir: dir, id: id)
    }

    @Test func loadsSensors() throws {
        let json = #"{"version": 1, "i2c": [{"type": "tmp117", "address": 72, "celsius": 25}, {"type": "tmp117", "address": 73, "celsius": -25.5}]}"#
        #expect(try load(json) == BoardDefinition(i2c: [.init(address: 0x48, celsius: 25), .init(address: 0x49, celsius: -25.5)]))
    }

    @Test func loadsLinesWithoutABus() throws {
        #expect(try load(#"{"version": 1, "gpio": {"lines": ["LED", "Red LED"], "wires": [["Red LED", "LED"]]}}"#)
                == BoardDefinition(gpio: .init(lines: ["LED", "Red LED"], wires: [["Red LED", "LED"]])))
        #expect(try load(#"{"version": 1, "gpio": {"lines": ["A"]}}"#).i2c == nil)
        #expect(try load(#"{"version": 1, "gpio": {"lines": ["A", "B"], "pins": {"B": "gp15", "A": "gp27"}}}"#).gpio?.pins == ["B": .gp15, "A": .gp27])
    }

    @Test(arguments: [
        #""lines": []"#, #""lines": [""]"#, #""lines": ["A", "A"]"#, #""lines": ["線"]"#, #""lines": ["12345678901234567890123456789012"]"#,
        #""lines": ["A", "B"], "wires": [["A"]]"#, #""lines": ["A", "B"], "wires": [["A", "A"]]"#, #""lines": ["A", "B"], "wires": [["A", "C"]]"#,
        #""lines": ["A", "B", "C"], "wires": [["A", "B"], ["B", "C"]]"#,
        #""lines": ["A"], "pins": {"B": "gp15"}"#, #""lines": ["A"], "pins": {"A": "gp16"}"#,
        #""lines": ["A", "B"], "pins": {"A": "gp15", "B": "gp15"}"#, #""lines": ["A", "B"], "wires": [["A", "B"]], "pins": {"A": "gp15"}"#,
    ])
    func refusesBadLines(gpio: String) {
        #expect(throws: BoardDefinition.Failure.self) { try load(#"{"version": 1, "gpio": {\#(gpio)}}"#) }
    }

    @Test(arguments: [
        nil, "", #"{"i2c": []}"#, #"{"version": 1}"#, #"{"version": 2, "i2c": []}"#,
        #"{"version": 1, "i2c": [{"type": "bme280", "address": 72, "celsius": 25}]}"#,
        #"{"version": 1, "i2c": [{"type": "tmp117", "address": 71, "celsius": 25}]}"#,
        #"{"version": 1, "i2c": [{"type": "tmp117", "address": 72, "celsius": 151}]}"#,
        #"{"version": 1, "i2c": [{"type": "tmp117", "address": 72, "celsius": 1}, {"type": "tmp117", "address": 72, "celsius": 2}]}"#,
    ] as [String?])
    func refusesABadDefinition(json: String?) {
        #expect(throws: BoardDefinition.Failure.self) { try load(json) }
    }
}

struct VirtioGPIOTests {
    /// 0 LED — 1 SENSE, 2 A — 3 B, 4 FREE.
    private var gpio = VirtioGPIO<String>(.init(lines: ["LED", "SENSE", "A", "B", "FREE"], wires: [["LED", "SENSE"], ["B", "A"]]))

    private enum Message: UInt8 { case names = 1, getDirection, setDirection, getValue, setValue, setTrigger }
    private static let output: UInt8 = 1, input: UInt8 = 2

    /// The replies as "element: bytes"; the answer to the request itself is "r".
    private mutating func send(_ message: Message, _ line: UInt8 = 0, _ value: UInt8 = 0) -> [String] {
        text(gpio.request(Data([message.rawValue, 0, line, 0, value, 0, 0, 0]), writableBytes: 2, element: "r"))
    }

    private mutating func wait(_ line: UInt8, _ element: String) -> [String] {
        text(gpio.waitForInterrupt(Data([line, 0]), writableBytes: 1, element: element))
    }

    private func text(_ replies: [VirtioReply<String>]) -> [String] {
        replies.map { "\($0.element): \($0.data.map { Array($0).map(String.init).joined(separator: " ") } ?? "nothing")" }
    }

    /// SENSE is an input that reports `trigger`; LED drives 0.
    private mutating func watch(_ trigger: UInt8) {
        _ = send(.setDirection, 1, Self.input)
        _ = send(.setDirection, 0, Self.output)
        _ = send(.setTrigger, 1, trigger)
    }

    @Test mutating func namesAndConfiguration() {
        let names = Array("LED\0SENSE\0A\0B\0FREE\0".utf8)
        #expect(Array(gpio.configuration) == [5, 0, 0, 0, UInt8(names.count), 0, 0, 0])
        let replies = gpio.request(Data([1, 0, 0, 0, 0, 0, 0, 0]), writableBytes: 1 + names.count, element: "r")
        #expect(replies.first?.data.map(Array.init) == [0] + names)
    }

    @Test mutating func aWireCarriesTheOutput() {
        #expect(send(.getDirection, 1) == ["r: 0 0"])
        #expect(send(.setDirection, 1, Self.input) == ["r: 0 0"])
        #expect(send(.getDirection, 1) == ["r: 0 2"])
        #expect(send(.setValue, 0, 1) == ["r: 0 0"])  // Kept until the line is an output.
        #expect(send(.getValue, 1) == ["r: 0 0"])
        #expect(send(.setDirection, 0, Self.output) == ["r: 0 0"])
        #expect(send(.getValue, 0) == ["r: 0 1"])
        #expect(send(.getValue, 1) == ["r: 0 1"])
        #expect(send(.getValue, 3) == ["r: 0 0"])
        // Freeing the output ends its value, and forgets it.
        #expect(send(.setDirection, 0, 0) == ["r: 0 0"])
        #expect(send(.getValue, 1) == ["r: 0 0"])
        _ = send(.setDirection, 0, Self.output)
        #expect(send(.getValue, 1) == ["r: 0 0"])
    }

    @Test mutating func aWireWorksBothWaysAndTwoOutputsKeepTheirValues() {
        _ = send(.setDirection, 2, Self.output)
        _ = send(.setValue, 2, 1)
        _ = send(.setDirection, 3, Self.input)
        #expect(send(.getValue, 3) == ["r: 0 1"])
        _ = send(.setDirection, 3, Self.output)
        #expect(send(.getValue, 3) == ["r: 0 0"])
        #expect(send(.getValue, 2) == ["r: 0 1"])
    }

    @Test(arguments: [(1, ["e: 1", "r: 0 0"], ["r: 0 0"]), (2, ["r: 0 0"], ["e: 1", "r: 0 0"]), (3, ["e: 1", "r: 0 0"], ["r: 0 0"])] as [(UInt8, [String], [String])])
    mutating func reportsTheEdgesAskedFor(trigger: UInt8, rising: [String], falling: [String]) {
        watch(trigger)
        #expect(wait(1, "e") == [])
        #expect(send(.setValue, 0, 1) == rising)
        #expect(send(.setValue, 0, 1) == ["r: 0 0"])
        #expect(send(.setValue, 0, 0) == falling)
        #expect(wait(1, "f") == (trigger == 3 ? ["f: 1"] : []))  // The falling edge was latched.
    }

    /// A part drives the line: the guest may use it as an input only.
    @Test mutating func aLineFromARealPartIsNoOutput() throws {
        gpio = VirtioGPIO(.init(lines: ["READY", "LED"], pins: ["READY": .gp27]))
        #expect(send(.setDirection, 0, Self.output) == ["r: 1 0"])
        #expect(send(.getDirection, 0) == ["r: 0 0"])
        #expect(send(.setDirection, 1, Self.output) == ["r: 0 0"])
        #expect(send(.setDirection, 0, Self.input) == ["r: 0 0"])
        _ = send(.setTrigger, 0, 1)
        #expect(wait(0, "e") == [])
        // A pulse, as it comes from the board.
        #expect(text(try gpio.setOutside(true, of: 0)) == ["e: 1"])
        #expect(text(try gpio.setOutside(false, of: 0)) == [])
        #expect(send(.setDirection, 0, 0) == ["r: 0 0"])
    }

    /// What a USB board has to do before the guest gets its answer.
    @Test mutating func aPinIsAnOutputWhenTheBoardSaysSo() throws {
        gpio = VirtioGPIO(.init(lines: ["OUT", "SENSE", "PLAIN"], pins: ["OUT": .gp26, "SENSE": .gp27]))
        func change(_ message: Message, _ line: Int, _ value: UInt32 = 0) -> USBBoard.PinChange? {
            gpio.pinChange(for: .init(type: UInt16(message.rawValue), line: line, value: value))?.change
        }
        let output = UInt32(Self.output), input = UInt32(Self.input)
        // As Linux does it: the value, then the direction.
        #expect(change(.setValue, 0, 1) == nil)
        #expect(send(.setValue, 0, 1) == ["r: 0 0"])
        #expect(change(.setDirection, 0, output) == .begin(high: true))
        // The board refused it: the line is as it was.
        #expect(text(gpio.request(Data([3, 0, 0, 0, 1, 0, 0, 0]), writableBytes: 2, element: "r", verdict: .refuse)) == ["r: 1 0"])
        #expect(send(.getDirection, 0) == ["r: 0 0"])
        #expect(change(.setDirection, 0) == nil && change(.setDirection, 0, input) == nil)
        #expect(send(.setDirection, 0, Self.output) == ["r: 0 0"])
        #expect(change(.setValue, 0, 0) == .set(high: false) && change(.getValue, 0) == nil && change(.setTrigger, 0, 1) == nil)
        #expect(change(.setDirection, 0, input) == .release && change(.setDirection, 0) == .release)
        // Only the pins that can be outputs are for the board.
        #expect(send(.setDirection, 1, Self.output) == ["r: 1 0"])
        for line in 1...2 { #expect(change(.setDirection, line, output) == nil && change(.setValue, line, 1) == nil) }

        // What the pin is meanwhile shows when it is an input again, and is no edge.
        #expect(text(try gpio.setOutside(true, of: 0)) == [] && send(.setValue, 0, 0) == ["r: 0 0"])
        #expect(send(.getValue, 0) == ["r: 0 0"])
        _ = send(.setTrigger, 0, 3)
        #expect(wait(0, "e") == [])
        #expect(send(.setDirection, 0, Self.input) == ["r: 0 0"])
        #expect(send(.getValue, 0) == ["r: 0 1"])
        // Linux takes the line for free whatever the board says.
        #expect(text(gpio.request(Data([3, 0, 0, 0, 0, 0, 0, 0]), writableBytes: 2, element: "r", verdict: .refuse)) == ["e: 0", "r: 0 0"])
        #expect(gpio.isFree)
    }

    @Test mutating func latchesOneEdgeUntilTheGuestIsReady() {
        watch(3)
        for value: UInt8 in [1, 0, 1] { #expect(send(.setValue, 0, value) == ["r: 0 0"]) }
        #expect(wait(1, "e") == ["e: 1"])
        #expect(wait(1, "f") == [])
        // Releasing the output is an edge too.
        #expect(send(.setDirection, 0, 0) == ["f: 1", "r: 0 0"])
    }

    @Test mutating func linesDoNotWaitForEachOther() {
        watch(3)
        _ = send(.setDirection, 3, Self.input)
        _ = send(.setTrigger, 3, 3)
        #expect(wait(1, "e") == [])
        #expect(wait(3, "f") == [])
        #expect(gpio.heldCount == 2)
        _ = send(.setDirection, 2, Self.output)
        #expect(send(.setValue, 2, 1) == ["f: 1", "r: 0 0"])
        #expect(gpio.heldCount == 1)
    }

    @Test mutating func reportsALevelOnlyWhileItLasts() {
        watch(4)
        _ = send(.setValue, 0, 1)
        _ = send(.setValue, 0, 0)
        #expect(wait(1, "e") == [])  // Not latched.
        #expect(send(.setValue, 0, 1) == ["e: 1", "r: 0 0"])
        #expect(wait(1, "f") == ["f: 1"])  // Still high.
        _ = send(.setValue, 0, 0)
        #expect(wait(1, "g") == [])
        #expect(send(.setTrigger, 1, 8) == ["g: 1", "r: 0 0"])  // And low is what it asks for now.
    }

    @Test mutating func aLineThatBecomesAnInputHasALevelButNoEdge() {
        _ = send(.setDirection, 0, Self.output)
        _ = send(.setValue, 0, 1)
        _ = send(.setTrigger, 1, 4)
        #expect(wait(1, "e") == [])
        #expect(send(.setDirection, 1, Self.input) == ["e: 1", "r: 0 0"])
        _ = send(.setDirection, 1, 0)
        _ = send(.setTrigger, 1, 3)
        #expect(wait(1, "f") == [])
        #expect(send(.setDirection, 1, Self.input) == ["r: 0 0"])
    }

    @Test(arguments: [0, 1, 3]) mutating func aRequestWithoutRoomForItsAnswerChangesNothing(room: Int) {
        watch(3)
        #expect(wait(1, "e") == [])
        #expect(text(gpio.request(Data([5, 0, 0, 0, 1, 0, 0, 0]), writableBytes: room, element: "r")) == [room == 0 ? "r: nothing" : "r: 1"])
        #expect(send(.getValue, 0) == ["r: 0 0"])
    }

    /// Linux queues an element that came back as invalid again at once, so an enabled line must
    /// never send one, whatever the type was before.
    @Test mutating func changingTheTypeKeepsTheElement() {
        watch(1)
        #expect(wait(1, "e") == [])
        for trigger: UInt8 in [2, 3, 4, 1] { #expect(send(.setTrigger, 1, trigger) == ["r: 0 0"]) }
        #expect(send(.setTrigger, 1, 0) == ["e: 0", "r: 0 0"])
        #expect(wait(1, "f") == ["f: 0"])
    }

    @Test mutating func turningTheInterruptOffForgetsTheEdge() {
        watch(3)
        _ = send(.setValue, 0, 1)
        _ = send(.setTrigger, 1, 0)
        _ = send(.setTrigger, 1, 3)
        #expect(wait(1, "e") == [])
        #expect(send(.setDirection, 1, 0) == ["e: 0", "r: 0 0"])  // As does freeing the line.
        #expect(send(.getDirection, 1) == ["r: 0 0"])
    }

    @Test mutating func resetForgetsEverything() {
        watch(3)
        _ = send(.setValue, 0, 1)
        _ = send(.setTrigger, 3, 3)
        #expect(wait(3, "e") == [])
        gpio.reset()
        #expect(gpio.heldCount == 0)
        #expect(send(.getDirection, 0) == ["r: 0 0"])
        #expect(wait(1, "f") == ["f: 0"])
        watch(3)
        #expect(wait(1, "g") == [])
        #expect(send(.getValue, 1) == ["r: 0 0"])
    }

    @Test mutating func refusesWhatLinuxDoesNotSend() {
        #expect(send(.getValue, 5) == ["r: 1 0"])
        #expect(send(.setValue, 0, 2) == ["r: 1 0"])
        #expect(send(.setDirection, 0, 3) == ["r: 1 0"])
        #expect(send(.setTrigger, 0, 5) == ["r: 1 0"])
        #expect(send(.names) == ["r: 1"])  // The names don't fit in 2 bytes.
        #expect(text(gpio.request(Data([5, 0, 0, 0, 1, 1, 0, 0]), writableBytes: 2, element: "r")) == ["r: 1 0"])
        #expect(text(gpio.request(Data([7, 0, 0, 0, 0, 0, 0, 0]), writableBytes: 2, element: "r")) == ["r: 1 0"])
        for bytes: [UInt8] in [[7, 0, 0, 0, 0, 0, 0, 0], [5, 0, 0, 0, 2, 0, 0, 0], [5, 0, 0, 0, 1, 1, 0, 0], [6, 0, 0, 0, 5, 0, 0, 0], [4, 0, 9, 0, 0, 0, 0, 0]] {
            #expect(gpio.lineRequest(Data(bytes), writableBytes: 2) == nil, "not for a recording")
        }
        #expect(gpio.lineRequest(Data([5, 0, 0, 0, 1, 0, 0, 0]), writableBytes: 2) != nil)
        #expect(text(gpio.request(nil, writableBytes: 2, element: "r")) == ["r: 1"])
        #expect(text(gpio.request(nil, writableBytes: 0, element: "r")) == ["r: nothing"])
        #expect(wait(5, "e") == ["e: 0"])
        #expect(text(gpio.waitForInterrupt(nil, writableBytes: 1, element: "e")) == ["e: 0"])
        watch(3)
        #expect(wait(1, "e") == [])
        #expect(wait(1, "f") == ["f: 0"])  // One element for each line.
        #expect(gpio.heldCount == 1)
    }
}
