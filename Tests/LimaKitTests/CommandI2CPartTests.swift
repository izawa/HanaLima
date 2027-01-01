import Foundation
import Testing
@testable import LimaKit

/// Parts with commands instead of registers (docs/33, chapter 18), with a BH1750 as the example.
/// The recordings are of a real one, read well before or after each measurement ends.
struct CommandI2CPartTests {
    private static let file = BME280.file.deletingLastPathComponent().appending(path: "BH1750.yaml")
    private static func yaml() throws -> String { try String(contentsOf: file, encoding: .utf8) }
    private static func definition() throws -> I2CPartDefinition { try .load(file) }
    private static let ms: UInt64 = 1_000_000

    /// A bus with the part, at a time in milliseconds.
    private struct Bench {
        var bus: SimulatedI2CBus
        var now = 0.0
        init(_ part: I2CPartDefinition) { bus = SimulatedI2CBus([], parts: [part]) }
        private var time: UInt64 { UInt64(now * 1e6) }
        @discardableResult mutating func write(_ bytes: UInt8...) -> I2CAnswer { bus.transfer([.init(address: 0x23, .write(bytes))], time: time)[0] }
        mutating func read(_ count: Int = 2) -> [UInt8]? { bus.transfer([.init(address: 0x23, .read(count))], time: time)[0].bytes }
        mutating func number() -> Int? { read().map { Int($0[0]) << 8 | Int($0[1]) } }
        mutating func set(_ lux: Double) throws { try bus.setValue(lux, of: "illuminance", at: 0x23, time: time) }
    }

    @Test func answersAsTheRealPartDid() throws {
        let recording = try BME280.recording("bh1750-recording"), part = try Self.definition()
        for difference in try recording.differences(from: part) {
            guard case .byte(_, _, _, isExpected: true) = difference.kind else { Issue.record("\(difference)"); continue }
        }
        // Also whether it has a new value yet: the real one read about 87 for 1 and 69, and each value
        // in proportion, to within what the light changed meanwhile.
        var simulated = SimulatedI2CPart(part), compared = 0
        guard case .command(var inner) = simulated else { Issue.record(); return }
        try inner.set(87 / 1.2, of: "illuminance", time: 0)
        simulated = .command(inner)
        for entry in recording.entries {
            guard case .i2c(let messages, let answers) = entry.item else { continue }
            for (message, answer) in zip(messages, answers) {
                let got = simulated.perform(message.direction, time: entry.time)
                guard let real = answer.bytes, let bytes = got.bytes, real.count == 2 else { continue }
                let (a, b) = (Double(real[0]) * 256 + Double(real[1]), Double(bytes[0]) * 256 + Double(bytes[1]))
                #expect(abs(a - b) <= max(a, b) * 0.1, "\(a) and \(b) at \(entry.time / Self.ms) ms")
                compared += 1
            }
        }
        #expect(compared > 40)
    }

    @Test func refusesWhatTheDefinitionDoesNotTellOf() throws {
        let recording = try BME280.recording("bh1750-refusals")
        var requests: [I2CMessage.Direction] = []
        for difference in try recording.differences(from: Self.definition()) {
            #expect(difference.kind == .outcome(realSucceeded: true))
            guard case .i2c(let messages, _) = recording.entries[difference.entry - 1].item else { continue }
            requests.append(messages[difference.message].direction)
        }
        // The last one is with a setting of 30.
        #expect(requests == [.read(3), .read(1)] + [0x02, 0x12, 0x30, 0x80, 0xFF, 0x20].map { .write([$0]) })
        let comparison = try #require(try recording.comparisons(with: BoardDefinition(parts: [Self.definition()])).first)
        #expect(comparison.hasCommands && comparison.rows.last?.register == "one-time high")
    }

    /// Linux's `bh1750` waits for 1.74 ms times the setting and 15 ms.
    @Test func measuresInTimeForLinux() throws {
        for (setting, real) in [(31, 56.3), (69, 121), (138, 240), (254, 439)] {
            var bench = Bench(try Self.definition())
            for command in [0, 0x40 | setting >> 5, 0x60 | setting & 31, 0x20] { bench.write(UInt8(command)) }
            bench.now = real - 2
            #expect(bench.number() == 0, "\(setting)")
            bench.now = 1.74 * Double(setting) + 15
            #expect(bench.number() == Int((120 * Double(setting) / 69).rounded()), "\(setting)")
        }
    }

    @Test func aMeasurementEndsOnTime() throws {
        var bench = Bench(try Self.definition())
        bench.write(0x20)
        bench.now = 121.999999
        #expect(bench.number() == 0)
        bench.now = 122
        #expect(bench.number() == 120)
        // One-time: neither the light nor time changes it any more, and a reset does nothing.
        try bench.set(1000)
        bench.now = 9999
        bench.write(0x07)
        #expect(bench.number() == 120)
    }

    @Test func continuousMeasuringGoesOn() throws {
        var bench = Bench(try Self.definition())
        bench.write(0x10)
        bench.now = 130
        try bench.set(1000)
        #expect(bench.number() == 120)
        bench.now = 244
        #expect(bench.number() == 1200)
        // The setting counts from the next one, which begins at 366 and takes 244.
        bench.now = 250
        bench.write(0x44); bench.write(0x6A)
        bench.now = 609
        #expect(bench.number() == 1200)
        bench.now = 610
        #expect(bench.number() == 2400)
        // After a long time without a read: as after the last of them.
        bench.now = 3_600_000
        #expect(bench.number() == 2400)
        // With a setting out of range nothing new comes, not even with 0.
        bench.write(0x40); bench.write(0x60)
        bench.now = 3_700_000
        try bench.set(0)
        bench.now = 3_800_000
        #expect(bench.number() == 2400)
        #expect(bench.write(0x10) == .refused(byte: nil))
        bench.write(0x42); bench.write(0x65)
        bench.now = 3_801_000
        #expect(bench.number() == 0)
    }

    @Test func theModesDiffer() throws {
        for (command, end, number) in [(0x20, 122, 120), (0x21, 122, 240), (0x23, 17, 120), (0x10, 122, 120), (0x11, 122, 240), (0x13, 17, 120)] {
            var bench = Bench(try Self.definition())
            bench.write(UInt8(command))
            bench.now = Double(end) - 1
            #expect(bench.number() == 0)
            bench.now = Double(end)
            #expect(bench.number() == number)
        }
        var bench = Bench(try Self.definition())
        #expect(bench.write() == .ok([]) && bench.read(2) == [0, 0] && bench.read(0) == nil)
        #expect(bench.bus.parts.first?.values.map(\.value) == [100])
        #expect(throws: BoardDefinition.Failure.self) { try bench.set(54613) }
    }

    // MARK: - The definition

    @Test func readsBackTheSame() throws {
        let part = try Self.definition()
        #expect(part.registers.isEmpty && part.commandSet?.commands.count == 11)
        #expect(try I2CPartDefinition.parse(yaml: part.yaml()) == part)
        let board = BoardDefinition(parts: [part])
        #expect(board.version == 3)
        #expect(try BoardDefinition(parts: [BME280.definition()]).version == 2)
        let read = try JSONDecoder().decode(BoardDefinition.self, from: JSONEncoder().encode(board))
        #expect(read == board)
        try read.validate()
    }

    /// As it is attached in the app.
    @Test func theDraftKeepsTheCommands() throws {
        var draft = BoardDraft(BoardDefinition())
        draft.add(try Self.definition())
        draft.parts[0].address = "0x5C"
        draft.parts[0].initials = ["42.5"]
        var expected = try Self.definition()
        expected.address = 0x5C
        expected.values?[0].initial = 42.5
        let board = try draft.definition()
        #expect(board.version == 3 && board.parts == [expected])
        #expect(try I2CPartDefinition.parse(yaml: draft.parts[0].yaml()) == expected)
        draft.parts[0].isReal = true
        #expect(try draft.definition().version == 3 && draft.definition().simulatedParts.isEmpty)
    }

    @Test(arguments: [
        ("version: 2", "version: 1", "commands", nil),
        ("version: 2", "version: 3", "version", .version),
        ("write: [0x01]", "write: [0x00]", "commands[1].write", .duplicate),
        ("write: [0x23]", "write: [0x47]", "commands[9].write", .duplicate),
        ("write: [0x23]", "write: [0x23, 0x00]", "commands[8].write", .badCount),
        ("write: [0x23]", "write: [23]", "commands[8].write", .notHexadecimal),
        ("mask: [0xF8]", "mask: [0xBF]", "commands[9].mask", .badCommand),
        ("mask: [0xF8]", "mask: [0xF5]", "commands[9].mask", .badCommand),
        ("shift: 5", "shift: 6", "commands[9].shift", .outOfRange),
        ("action: reset", "action: reset, timeMs: 5", "commands[2].timeMs", .badCommand),
        ("action: reset", "action: reset, gain: 2", "commands[2].gain", .badCommand),
        ("timeMs: 122, gain: 2 }\n  - { write: [0x13]", "timeMs: 122, gain: 1e308 }\n  - { write: [0x13]", "commands[4].gain", .badCommand),
        ("action: reset", "action: explode", "commands[2].action", .outOfRange),
        ("action: always, timeMs: 17", "action: always", "commands[5].timeMs", .badCommand),
        ("action: always, timeMs: 17", "action: always, timeMs: 0", "commands[5].timeMs", .outOfRange),
        ("integration: { initial: 69, min: 31, max: 254 }", "", "commands[9].action", .badCommand),
        ("initial: 69", "initial: 30", "integration", .outOfRange),
        ("min: 31, max: 254", "min: 69, max: 68", "integration", .outOfRange),
        ("max: 254", "max: 256", "integration.max", .outOfRange),
        ("max: 54612", "max: 122000", "values[0].format", .outOfRange),
        ("at: 0x00", "at: 0x01", "values[0].at", .noSuchRegister),
        ("response: [0x00, 0x00]", "response: []", "response", .badCount),
        ("offset: 0 }", "offset: 0, enabledBy: { at: 0x00, mask: 0x01 } }", "values[0].enabledBy", .badMeasure),
    ] as [(String, String, String, I2CPartDefinition.Problem.Reason?)])
    func refusesAMistake(_ old: String, _ new: String, _ place: String, _ reason: I2CPartDefinition.Problem.Reason?) throws {
        let text = try Self.yaml()
        #expect(text.contains(old))
        let problem = #expect(throws: I2CPartDefinition.Problem.self) { try I2CPartDefinition.parse(yaml: text.replacingOccurrences(of: old, with: new)) }
        // Which of the unknown keys comes first isn't fixed.
        guard let reason else { #expect(problem?.reason == .unknownKey); return }
        #expect(problem == .init(place: place, reason: reason))
    }

    @Test func timesThatComeOutEvenAreExact() throws {
        let set = I2CPartDefinition.CommandSet(response: [0], integration: .init(initial: 100, min: 1, max: 200),
                                               commands: [.init(write: [1], name: "measure", action: .once, timeMs: 100)])
        #expect((UInt8(1)...200).allSatisfy { set.time(set.commands[0], $0) == UInt64($0) * Self.ms })
    }

    /// 5.75 lx × 1.2 × 75 ÷ 69 is 7.5.
    @Test func valuesThatComeOutEvenAreExact() throws {
        let part = try Self.definition(), set = try #require(part.commandSet), value = try #require(part.values?.first)
        #expect(value.bytes(5.75, factor: set.factor(try #require(set.command(0x20)), 75)) == [0, 8])
    }

    /// As the real part did under a strong light, also at the settings that count more (docs/33, chapter 19).
    @Test func stopsAtTheEndOfItsRoom() throws {
        let part = try Self.definition(), set = try #require(part.commandSet), value = try #require(part.values?.first)
        func bytes(_ lux: Double, _ command: UInt8, _ setting: UInt8) throws -> [UInt8] {
            value.bytes(lux, factor: set.factor(try #require(set.command(command)), setting))
        }
        #expect(try bytes(54612, 0x20, 69) == [0xFF, 0xFE] && bytes(54612, 0x21, 69) == [0xFF, 0xFF] && bytes(8000, 0x21, 254) == [0xFF, 0xFF])
        // 65535 ÷ 1.2 ÷ 2 × 69 ÷ 254: more light than this looks the same.
        let factor = set.factor(try #require(set.command(0x21)), 254)
        #expect(abs(try #require(value.value([0xFF, 0xFF], factor: factor)) - 7418) < 1)
        let signed = I2CPartDefinition.Value(name: "t", unit: "", at: 0, format: .s16be, shift: 4, min: -10, max: 10, initial: 0, scale: 100, offset: 0)
        #expect(signed.bytes(10, factor: .init(times: 9)) == [0x7F, 0xF0] && signed.bytes(-10, factor: .init(times: 9)) == [0x80, 0x00])
    }

    /// Refused as a whole, although the part has the command: it didn't get it.
    @Test func aRefusedCommandIsNotCarriedOut() throws {
        var decoder = I2CDecoder(BoardDefinition(parts: [try Self.definition()]), fromStart: true)
        let write = I2CMessage(address: 0x23, .write([0x20])), read = I2CMessage(address: 0x23, .read(2))
        #expect(decoder.decode(I2CRecord([(write, .refused(byte: nil))], duration: 0, uptime: 0)) == [nil])
        #expect(decoder.decode(I2CRecord([(read, .ok([0, 0]))], duration: 0, uptime: Self.ms)) == [.reading([], isEarly: false)])
    }

    @Test func valuesNeedACommandThatMeasures() throws {
        var part = try Self.definition()
        part.commandSet?.commands.removeAll { $0.timeMs != nil }
        #expect(throws: I2CPartDefinition.Problem(place: "commands", reason: .badMeasure)) { try part.validate() }
        part.values = nil
        try part.validate()
    }

    /// A byte that no value is in is the same in all parts, also after they have measured.
    @Test func comparesTheRestOfTheResponse() throws {
        var part = try Self.definition()
        part.commandSet?.response = [0, 0, 7]
        var recording = BoardRecording(hasBus: true, gpio: nil, outside: [])
        func add(_ direction: I2CMessage.Direction, _ answer: [UInt8], at ms: UInt64) {
            recording.entries.append(.init(time: ms * Self.ms, item: .i2c([.init(address: 0x23, direction)], [.ok(answer)])))
        }
        add(.write([0x20]), [], at: 0)
        add(.read(3), [0, 0, 8], at: 60)
        add(.read(3), [0, 90, 8], at: 200)
        let comparison = try #require(try recording.comparisons(with: BoardDefinition(parts: [part])).first)
        #expect(comparison.rows.map(\.first.kind) == [.byte(register: 2, real: 8, simulated: 7, isExpected: false)] && comparison.rows[0].count == 2)
        #expect(comparison.expected == ["illuminance"])
    }

    // MARK: - The log

    /// Both kinds of parts can be real. Simulated ones aren't named.
    @Test func namesTheRealParts() throws {
        var part = try Self.definition()
        part.address = 0x23
        let sensors = [BoardDefinition.Sensor(address: 0x48, celsius: 25), .init(address: 0x49, celsius: 25)]
        #expect(BoardDefinition(i2c: sensors, parts: [part], real: [0x23, 0x49]).realPartNames == [0x23: part.name, 0x49: "TMP117"])
        #expect(BoardDefinition(i2c: sensors, parts: [part]).realPartNames.isEmpty)
    }

    @Test func aRealPartIsReadByItsDefinition() throws {
        var decoder = I2CDecoder(BoardDefinition(parts: [try Self.definition()], real: [0x23]), fromStart: true)
        func pass(_ direction: I2CMessage.Direction, _ answer: I2CAnswer, at ms: UInt64) -> I2CDecoder.Meaning? {
            decoder.decode(I2CRecord([(I2CMessage(address: 0x23, direction), answer)], duration: 0, uptime: ms * Self.ms))[0]
        }
        let lux = I2CDecoder.Meaning.reading([.init(name: "illuminance", value: 100, unit: "lx", fractionDigits: 0)], isEarly: false)
        // It may have measured before the VM started.
        #expect(pass(.read(2), .ok([0, 82]), at: 0) == nil)
        #expect(pass(.write([0x20]), .ok([]), at: 1) == .command("one-time high", setting: nil))
        #expect(pass(.read(2), .ok([0, 120]), at: 200) == lux)
        // It isn't the definition that refuses: the part may be missing.
        #expect(pass(.write([0x02]), .refused(byte: 0), at: 210) == nil && pass(.read(3), .refused(byte: 0), at: 211) == nil)
        #expect(pass(.write([0x20]), .failed(.noBoard), at: 212) == nil && pass(.read(2), .ok([0, 120]), at: 213) == lux)
        // It also measures with 5, which the definition doesn't have.
        for byte: UInt8 in [0x40, 0x65] { _ = pass(.write([byte]), .ok([]), at: 220) }
        #expect(pass(.write([0x20]), .ok([]), at: 221) == .command("one-time high", setting: nil))
        #expect(pass(.read(2), .ok([0, 9]), at: 400) == nil)
        for byte: UInt8 in [0x42, 0x65, 0x20] { _ = pass(.write([byte]), .ok([]), at: 410) }
        #expect(pass(.read(2), .ok([0, 120]), at: 600) == lux)
        // The same while it measures again and again.
        _ = pass(.write([0x10]), .ok([]), at: 610)
        #expect(pass(.read(2), .ok([0, 120]), at: 800) == lux)
        _ = pass(.write([0x40]), .ok([]), at: 801)
        #expect(pass(.read(2), .ok([0, 9]), at: 1200) == nil)
        _ = pass(.write([0x42]), .ok([]), at: 1201)
        #expect(pass(.read(2), .ok([0, 120]), at: 1600) == lux)
        // A read changes nothing, whatever becomes of it.
        #expect(pass(.read(2), .failed(.clockHeld), at: 1601) == nil && pass(.read(2), .ok([0, 120]), at: 1602) == lux)
        // The part may have got these.
        var other = decoder
        let two = I2CRecord([(I2CMessage(address: 0x23, .write([0x40, 0])), .refused(byte: 2))], duration: 0, uptime: 1603 * Self.ms)
        let read = I2CRecord([(I2CMessage(address: 0x23, .read(2)), .ok([0, 9]))], duration: 0, uptime: 2000 * Self.ms)
        #expect(other.decode(two) == [nil] && other.decode(read) == [nil])
        #expect(pass(.write([0x40]), .failed(.unknown), at: 1603) == nil && pass(.read(2), .ok([0, 9]), at: 2000) == nil)
    }

    @Test func theLogTellsOfReadsThatCameTooEarly() throws {
        let part = try Self.definition(), board = BoardDefinition(parts: [part])
        var bus = SimulatedI2CBus(board), decoder = I2CDecoder(board, fromStart: true)
        func pass(_ directions: I2CMessage.Direction..., at ms: Double, isKnown: Bool = true) -> [I2CDecoder.Meaning?] {
            let messages = directions.map { I2CMessage(address: 0x23, $0) }, time = UInt64(ms * 1e6)
            return decoder.decode(I2CRecord(zip(messages, bus.transfer(messages, time: time)).map { ($0, $1) }, duration: 0, uptime: isKnown ? time : nil))
        }
        func lux(_ value: Double) -> [I2CDecoder.Value] { [.init(name: "illuminance", value: value, unit: "lx", fractionDigits: 0)] }
        #expect(pass(.read(2), at: 0) == [.reading([], isEarly: false)])
        #expect(pass(.write([0x20]), .read(2), at: 1) == [.command("one-time high", setting: nil), .reading([], isEarly: true)])
        #expect(pass(.read(2), at: 130) == [.reading(lux(100), isEarly: false)])
        #expect(pass(.write([0x21]), at: 140) == [.command("one-time high 2", setting: nil)])
        #expect(pass(.read(2), at: 200) == [.reading(lux(100), isEarly: true)])
        #expect(pass(.write([0x44]), at: 210) == [.command("integration high", setting: 0x85)])
        #expect(pass(.write([0x6A]), at: 210) == [.command("integration low", setting: 138)])
        #expect(pass(.read(2), at: 300) == [.reading(lux(100), isEarly: false)], "with twice the number")
        #expect(pass(.write([0x02]), at: 310) == [.undefinedCommand(2)])
        #expect(pass(.write([0x20, 0]), at: 310) == [.severalBytes])
        #expect(pass(.read(3), at: 310) == [.readLength(expected: 2)] && pass(.read(0), at: 310) == [.readLength(expected: 2)])
        _ = pass(.write([0x40]), at: 311)
        #expect(pass(.write([0x10]), at: 311) == [.integration(10)])
        _ = pass(.write([0x42]), at: 312)
        _ = pass(.write([0x65]), at: 312)
        // A continuous one is early only before the first.
        _ = pass(.write([0x10]), at: 320)
        #expect(pass(.read(2), at: 330) == [.reading(lux(100), isEarly: true)])
        #expect(pass(.read(2), at: 450) == [.reading(lux(100), isEarly: false)])
        #expect(pass(.read(2), at: 600) == [.reading(lux(100), isEarly: false)])

        // A recording's answers aren't the part's, which stays as it is.
        decoder.replay(true)
        let command = I2CMessage(address: 0x23, .write([0x07])), read = I2CMessage(address: 0x23, .read(2))
        let replayed = I2CRecord([(command, .ok([])), (read, .ok([1, 2])), (.init(address: 0x23, .write([0x44])), .ok([]))], duration: 0, uptime: 601 * Self.ms)
        #expect(decoder.decode(replayed) == [.command("reset", setting: nil), nil, .command("integration high", setting: nil)])
        // More messages than a record keeps, also not for the part.
        #expect(decoder.decode(I2CRecord(Array(repeating: (read, .ok([1, 2])), count: 65), duration: 0, uptime: 602 * Self.ms)).allSatisfy { $0 == nil })
        decoder.replay(false)
        #expect(pass(.read(2), at: 610) == [.reading(lux(100), isEarly: false)])
        // A fault: the part didn't get this one, and returned something else than what came here.
        #expect(decoder.decode(I2CRecord([(command, .struck)], duration: 0, uptime: 611 * Self.ms)) == [nil])
        #expect(decoder.decode(I2CRecord([(read, .altered([0xFF, 0xFF], original: [0, 120]))], duration: 0, uptime: 612 * Self.ms)) == [nil])
        #expect(pass(.read(2), at: 613) == [.reading(lux(100), isEarly: false)])
        // Nothing can be made of the bytes, but too early is too early.
        _ = pass(.write([0x20]), at: 614)
        #expect(decoder.decode(I2CRecord([(read, .altered([0xFF, 0xFF], original: [0, 120]))], duration: 0, uptime: 615 * Self.ms)) == [.reading([], isEarly: true)])
        // Without the time, or with events missing, nothing is guessed.
        decoder.loseTrack()
        #expect(pass(.write([0x20]), at: 620) == [.command("one-time high", setting: nil)])
        #expect(pass(.read(2), at: 900) == [nil])
        decoder = I2CDecoder(board, fromStart: true)
        #expect(pass(.read(2), at: 910, isKnown: false) == [nil])
    }
}
