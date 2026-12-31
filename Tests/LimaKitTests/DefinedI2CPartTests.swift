import Foundation
import Testing
@testable import LimaKit

/// Parts that a person defines (docs/33), with a BME280 as the example. The recordings are of a real one.
enum BME280 {
    static func text(_ name: String, _ suffix: String) throws -> String {
        try String(contentsOf: #require(Bundle.module.url(forResource: name, withExtension: suffix, subdirectory: "Fixtures")), encoding: .utf8)
    }
    /// The one that comes with the app.
    static let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/I2CParts/BME280.yaml").standardizedFileURL
    static func yaml() throws -> String { try String(contentsOf: file, encoding: .utf8) }
    static func definition() throws -> I2CPartDefinition { try .load(file) }
    static func recording(_ name: String) throws -> BoardRecording { try BoardRecording(Data(text(name, "jsonl").utf8)) }

    /// What the data sheet (4.2.3) makes of the calibration and the three results: °C, hPa, %.
    static func compute(calib00 c: [UInt8], calib26 e: [UInt8], data: [UInt8]) -> [Double] {
        func u(_ i: Int) -> Int { Int(c[i]) | Int(c[i + 1]) << 8 }
        func s(_ i: Int) -> Int { Int(Int16(truncatingIfNeeded: u(i))) }
        func s12(_ value: Int) -> Int { value >= 2048 ? value - 4096 : value }
        let p = [0, u(6)] + stride(from: 8, to: 24, by: 2).map(s)
        let h1 = Int(c[25]), h2 = Int(Int16(truncatingIfNeeded: Int(e[0]) | Int(e[1]) << 8)), h3 = Int(e[2])
        let h4 = s12(Int(e[3]) << 4 | Int(e[4] & 15)), h5 = s12(Int(e[5]) << 4 | Int(e[4] >> 4)), h6 = Int(Int8(bitPattern: e[6]))
        func raw(_ i: Int) -> Int { (Int(data[i]) << 16 | Int(data[i + 1]) << 8 | Int(data[i + 2])) >> 4 }
        let adcT = raw(3), adcP = raw(0), adcH = Int(data[6]) << 8 | Int(data[7])

        // A shift binds more tightly than * and + in Swift.
        let near = (adcT >> 4) - u(0)
        let fine = ((((adcT >> 3) - (u(0) << 1)) * s(2)) >> 11) + ((((near * near) >> 12) * s(4)) >> 14)
        var v1 = fine - 128000
        let v2 = v1 * v1 * p[6] + ((v1 * p[5]) << 17) + (p[4] << 35)
        v1 = ((v1 * v1 * p[3]) >> 8) + ((v1 * p[2]) << 12)
        v1 = (((1 << 47) + v1) * p[1]) >> 33
        var pressure = (((1048576 - adcP) << 31) - v2) * 3125 / v1
        pressure = ((pressure + ((p[9] * (pressure >> 13) * (pressure >> 13)) >> 25) + ((p[8] * pressure) >> 19)) >> 8) + (p[7] << 4)
        let v = fine - 76800
        let left = ((adcH << 14) - (h4 << 20) - (h5 * v) + 16384) >> 15
        let scaled = (((v * h6) >> 10) * (((v * h3) >> 11) + 32768)) >> 10
        let right = ((scaled + 2097152) * h2 + 8192) >> 14
        var humidity = left * right
        humidity -= ((((humidity >> 15) * (humidity >> 15)) >> 7) * h1) >> 4
        return [Double((fine * 5 + 128) >> 8) / 100, Double(pressure) / 25600, Double(min(max(humidity, 0), 419430400) >> 12) / 1024]
    }
}

struct DefinedI2CPartTests {
    private func transfer(_ part: inout DefinedI2CPart, _ bytes: [UInt8], read count: Int? = nil) -> [UInt8]? {
        guard part.write(bytes) == .ok([]) else { return nil }
        return count.map { part.read($0).bytes } ?? []
    }

    /// The driver's own traffic: what it does with the simulation it did with the part.
    @Test func answersTheDriverAsTheRealPartDid() throws {
        let differences = try BME280.recording("bme280-recording").differences(from: BME280.definition())
        #expect(!differences.isEmpty)
        for difference in differences {
            guard case .byte(let register, _, _, isExpected: true) = difference.kind else { Issue.record("\(difference)"); continue }
            #expect((0x88...0xA1).contains(register) || (0xE1...0xE7).contains(register) || (0xF7...0xFE).contains(register))
        }
    }

    /// Reads and writes chosen to find where the two part ways: only those that docs/33 tells of.
    @Test func differsFromTheRealPartOnlyWhereItIsMeantTo() throws {
        let recording = try BME280.recording("bme280-registers")
        var refused: [[UInt8]] = [], bytes: [String] = []
        for difference in try recording.differences(from: BME280.definition()) {
            guard case .i2c(let messages, _) = recording.entries[difference.entry - 1].item else { continue }
            switch difference.kind {
            case .outcome(let realSucceeded):
                #expect(realSucceeded)
                refused.append(messages.flatMap { if case .write(let bytes) = $0.direction { bytes } else { [UInt8]() } })
            case .byte(let register, let real, let simulated, isExpected: false):
                bytes.append(String(format: "%02X: %02X %02X", register, real, simulated))
            case .byte: break
            }
        }
        // Pairs of register and byte, numbers that aren't defined, a read past the end (0xFD), and two
        // reads that went on after 0xD0.
        #expect(refused == [[0xF2, 2, 0xF4, 0x28], [0xF5, 4, 0xF4], [0x10], [0xC0], [0xFD], [0xF0], [0xE8], [], [0xD0]])
        // The real part is still measuring when it is asked; then the pairs that weren't written, and
        // the read that went on where the refused one would have ended.
        #expect(bytes == ["F4: 25 24", "F2: 02 01", "F4: 28 24", "F2: 02 01", "F4: 28 24", "F5: 04 00", "D0: 00 60"])
    }

    @Test func theFormulasGiveWhatTheDriverSaid() throws {
        // Of the real part: calibration and the three results of one reading each.
        let calib00: [UInt8] = [0x4E, 0x6E, 0xDA, 0x66, 0x32, 0x00, 0xD3, 0x93, 0xB7, 0xD5, 0xD0, 0x0B, 0x5D, 0x1D, 0x63, 0x00, 0xF9, 0xFF,
                                0xAC, 0x26, 0x0A, 0xD8, 0xBD, 0x10, 0x00, 0x4B]
        let calib26: [UInt8] = [0x6C, 0x01, 0x00, 0x13, 0x0A, 0x00, 0x1E]
        func compute(_ data: [UInt8]) -> [Double] { BME280.compute(calib00: calib00, calib26: calib26, data: data) }
        #expect(compute([0x4D, 0x50, 0x60, 0x81, 0x7E, 0x00, 0x68, 0x6B])[0] == 24.67)
        #expect(abs(compute([0x4D, 0x50, 0x60, 0x81, 0x8C, 0x00, 0x68, 0x6B])[1] - 1008.93039062) < 1e-6)
        #expect(abs(compute([0x4D, 0x50, 0x60, 0x81, 0x94, 0x80, 0x68, 0x6B])[2] - 37.4794921875) < 1e-6)
    }

    /// The guest gets the values asked for, whatever the other two are.
    @Test func theValuesComeOutOfTheFormulas() throws {
        var part = DefinedI2CPart(try BME280.definition()), worst = [0.0, 0, 0]
        let calib00 = try #require(transfer(&part, [0x88], read: 26)), calib26 = try #require(transfer(&part, [0xE1], read: 7))
        _ = transfer(&part, [0xF2, 1])
        _ = transfer(&part, [0xF4, 0x57])
        for celsius in stride(from: -40.0, through: 85, by: 12.5) {
            try part.set(celsius, of: "temperature")
            for step in 0...100 {
                let hPa = 300 + 8 * Double(step), percent = Double(step)
                try part.set(hPa, of: "pressure")
                try part.set(percent, of: "humidity")
                let got = BME280.compute(calib00: calib00, calib26: calib26, data: try #require(transfer(&part, [0xF7], read: 8)))
                worst = zip(worst, zip(got, [celsius, hPa, percent])).map { max($0, abs($1.0 - $1.1)) }
            }
        }
        #expect(worst.allSatisfy { $0 <= 0.01 }, "\(worst)")
    }

    @Test func measuresOnlyWhenTold() throws {
        var part = DefinedI2CPart(try BME280.definition())
        let nothing: [UInt8] = [0x80, 0, 0, 0x80, 0, 0, 0x80, 0]
        #expect(transfer(&part, [0xF7], read: 8) == nothing)
        #expect(transfer(&part, [0xF4, 0x54]) == [])  // No command.
        #expect(transfer(&part, [0xF7], read: 8) == nothing)
        #expect(transfer(&part, [0xF4, 0x55]) == [])
        #expect(transfer(&part, [0xF4], read: 1) == [0x54])
        let once = try #require(transfer(&part, [0xF7], read: 8))
        #expect(once != nothing)
        try part.set(30, of: "temperature")
        #expect(transfer(&part, [0xF7], read: 8) == once, "until the next command")
        #expect(transfer(&part, [0xF4, 0x57]) == [])
        let always = try #require(transfer(&part, [0xF7], read: 8))
        #expect(always != once)
        #expect(transfer(&part, [0xF4], read: 1) == [0x57])
        try part.set(31, of: "temperature")
        let warmer = try #require(transfer(&part, [0xF7], read: 8))
        #expect(warmer != always)
        #expect(transfer(&part, [0xF4, 0x54]) == [])  // Asleep: the last result stays.
        try part.set(32, of: "temperature")
        #expect(transfer(&part, [0xF7], read: 8) == warmer)
        #expect(transfer(&part, [0xE0, 0xB6]) == [])
        #expect(transfer(&part, [0xF7], read: 8) == nothing)
        #expect(transfer(&part, [0xF4], read: 1) == [0])
        #expect(part.measured == [1013, 32, 50])
    }

    /// As the real part answered (docs/33, chapter 13).
    @Test func leavesOutWhatIsNotEnabled() throws {
        var part = DefinedI2CPart(try BME280.definition())
        let skipped: [UInt8] = [0x80, 0, 0]
        func data() throws -> (pressure: [UInt8], temperature: [UInt8], humidity: [UInt8]) {
            let bytes = try #require(transfer(&part, [0xF7], read: 8))
            return (Array(bytes[0..<3]), Array(bytes[3..<6]), Array(bytes[6...]))
        }
        #expect(transfer(&part, [0xF4, 0x01]) == [])
        #expect(try data() == (skipped, skipped, [0x80, 0]))
        #expect(transfer(&part, [0xF4], read: 1) == [0])
        #expect(transfer(&part, [0xF4, 0x21]) == [])
        #expect(try data().pressure == skipped && data().temperature != skipped)
        #expect(transfer(&part, [0xF2, 1]) == [])
        #expect(try data().humidity == [0x80, 0], "only with the next command")
        #expect(transfer(&part, [0xF4, 0x25]) == [])
        #expect(try data().pressure != skipped && data().humidity != [0x80, 0])
        let humidity = try data().humidity
        #expect(transfer(&part, [0xF4, 0x21]) == [])
        #expect(try data().pressure == skipped && data().humidity == humidity)
        // Measuring all the time, it doesn't notice that the humidity is turned off.
        #expect(transfer(&part, [0xF4, 0x27]) == [])
        #expect(transfer(&part, [0xF2, 0]) == [])
        try part.set(60, of: "humidity")
        #expect(try data().humidity != humidity && data().humidity != [0x80, 0])
    }

    @Test func keepsToTheDefinition() throws {
        var part = DefinedI2CPart(try BME280.definition())
        #expect(part.write([]) == .ok([]))
        #expect(part.read(0) == .ok([]))
        #expect(part.write([0x10]) == .refused(byte: nil))
        #expect(part.write([0x10, 1]) == .refused(byte: nil))
        #expect(part.write([0xF2, 1, 0xF4, 0x25]) == .refused(byte: nil))
        #expect(transfer(&part, [0xF2], read: 4) == [0, 0, 0, 0])
        #expect(transfer(&part, [0xF2, 0xFF]) == [])
        #expect(transfer(&part, [0xF5, 0xFF]) == [])
        #expect(transfer(&part, [0xF3, 0xFF]) == [])
        #expect(transfer(&part, [0xD0, 0x12]) == [])
        #expect(transfer(&part, [0xE0, 0x12]) == [])  // Not the reset.
        #expect(transfer(&part, [0xF2], read: 4) == [7, 0, 0, 0xFD])
        #expect(transfer(&part, [0xFD], read: 6) == nil)
        #expect(transfer(&part, [0xD0], read: 1) == [0x60])
        #expect(part.read(1) == .refused(byte: nil))  // 0xD1.
        #expect(transfer(&part, [0xF2], read: 1) == [7])
        #expect(part.read(3) == .ok([0, 0, 0xFD]))
        #expect(throws: BoardDefinition.Failure.self) { try part.set(86, of: "temperature") }
        #expect(throws: BoardDefinition.Failure.self) { try part.set(.nan, of: "temperature") }
        #expect(throws: BoardDefinition.Failure.self) { try part.set(1, of: "light") }
    }

    @Test func canMeasureFromTheStart() throws {
        let text = try BME280.yaml().replacingOccurrences(of: "ctrl_meas, bytes: [0x00]", with: "ctrl_meas, bytes: [0x23]")
        var part = DefinedI2CPart(try .parse(yaml: text))
        let before = try #require(transfer(&part, [0xFA], read: 3))
        try part.set(30, of: "temperature")
        #expect(try #require(transfer(&part, [0xFA], read: 3)) != before)
    }

    @Test func aPartWithoutACommandAlwaysMeasures() throws {
        var part = DefinedI2CPart(try .parse(yaml: """
            version: 1
            name: Thermometer
            address: 0x18
            registers: [{ at: 0xFE, name: t, bytes: [0x00, 0x00] }, { at: 0x00, name: first, bytes: [0x07] }]
            values: [{ name: t, unit: ℃, at: 0xFE, format: s16le, min: -10, max: 10, initial: -1.5, scale: 256, offset: 0 }]
            """))
        #expect(transfer(&part, [0xFE], read: 3) == [0x80, 0xFE, 7])
        try part.set(2, of: "t")
        #expect(transfer(&part, [0xFE], read: 2) == [0, 2])
    }

    @Test(arguments: [
        ("address: 0x76", "address: 118", "address: notHexadecimal"), ("address: 0x76", "address: 0x78", "address: badAddress"),
        ("version: 1", "version: 3", "version: version"), ("name: BME280", "nane: BME280", "nane: unknownKey"),
        ("name: BME280", "", "name: missing"), ("bytes: [0x60]", "bytes: [60]", "registers[1].bytes: notHexadecimal"),
        ("bytes: [0x60]", "bytes: []", "registers[1].bytes: badCount"), ("at: 0xD0", "at: 0x89", "registers[1].at: duplicate"),
        ("resetOn: 0xB6", "resteOn: 0xB6", "registers[2].resteOn: unknownKey"), ("writable: [0x07]", "writable: [0x07, 0x07]", "registers[4].writable: badCount"),
        ("once: [0x01, 0x02]", "once: [0x04]", "registers[6].measure: badMeasure"), ("once: [0x01, 0x02]", "once: [0x03]", "registers[6].measure: badMeasure"),
        ("always: [0x03]", "always: [0x00]", "registers[6].measure: badMeasure"), ("ctrl_meas, bytes: [0x00]", "ctrl_meas, bytes: [0x01]", "registers[6].measure: badMeasure"),
        ("once: [0x01, 0x02]", "once: [0x00]", "registers[6].measure: badMeasure"), ("mask: 0x03", "maks: 0x03", "registers[6].measure.maks: unknownKey"),
        ("writable: [0xFF]", "writable: [0xFE]", "registers[6].measure: badMeasure"), ("scale: -448", "scale: 0x10", "values[0].scale: notANumber"),
        ("scale: -448", "scale: nan", "values[0].scale: notANumber"), ("scale: -448", "scale: 448000000", "values[0].format: outOfRange"),
        ("initial: 1013", "initial: 299", "values[0].initial: outOfRange"), ("at: 0xFA", "at: 0xF9", "values[1].at: duplicate"),
        ("at: 0xFA", "at: 0xD0", "values[1].at: noSuchRegister"), ("at: 0xFD, format: u16be", "at: 0xF4, format: u8", "values[2].format: outOfRange"),
        ("name: humidity", "name: pressure", "values[2].name: duplicate"), ("shift: 4,\n      min: -40", "shift: 24,\n      min: -40", "values[1].shift: outOfRange"),
        ("format: u16be", "format: u16", "values[2].format: outOfRange"), ("bytes: [0x60]", "bytes: [0x60], varies: yes", "registers[1].varies: syntax"),
        ("at: 0xF2, mask", "at: 0xF3, mask", "values[2].enabledBy: badMeasure"), ("mask: 0x1C", "mask: 0x00", "values[0].enabledBy: badMeasure"),
        ("notes:", "notes: &a", "YAML: syntax"), ("notes:", "[1, 2]:", "YAML: syntax"), ("notes:", "name: x\nnotes:", "YAML: syntax"),
    ])
    func refusesWhatItCannotFollow(old: String, new: String, problem: String) throws {
        let text = try BME280.yaml()
        #expect(text.contains(old))
        let error = #expect(throws: I2CPartDefinition.Problem.self) {
            try I2CPartDefinition.parse(yaml: text.replacingOccurrences(of: old, with: new, range: text.range(of: old)))
        }
        #expect(error?.description.hasPrefix(problem) == true, "\(String(describing: error))")
    }

    @Test func theBusHasBothKindsOfParts() throws {
        var bus = SimulatedI2CBus([.init(address: 0x48, celsius: 25)], parts: [try BME280.definition()])
        #expect(bus.transfer([.init(address: 0x76, .write([0xD0])), .init(address: 0x76, .read(1)), .init(address: 0x48, .read(2)), .init(address: 0x76, .read(1))])
                == [.ok([]), .ok([0x60]), .ok([0x0C, 0x80]), .refused(byte: nil)])
        #expect(bus.hasPart(at: 0x76) && !bus.hasPart(at: 0x77))
        #expect(bus.sensors.map(\.address) == [0x48])
        try bus.setValue(20, of: "humidity", at: 0x76)
        #expect(bus.parts.first?.values.map(\.value) == [1013, 25, 20])
        #expect(throws: BoardDefinition.Failure.self) { try bus.setValue(20, of: "humidity", at: 0x48) }
        #expect(throws: BoardDefinition.Failure.self) { try bus.setTemperature(20, at: 0x76) }
    }

    @Test func aBoardWithPartsIsAnotherVersion() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "hanalima-parts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID(), part = try BME280.definition()
        let board = BoardDefinition(i2c: [.init(address: 0x48, celsius: 25)], parts: [part])
        try board.save(instanceDir: dir, id: id, replacing: false)
        let read = try BoardDefinition.read(instanceDir: dir, id: id)
        #expect(read.definition == board && board.version == 2)
        #expect(read.isComplete)
        #expect(BoardDefinition(parts: [part]).hasBus)
        #expect(BoardDefinition(i2c: []).version == 1)

        #expect(throws: BoardDefinition.Problem.empty) { try BoardDefinition(parts: []).validate() }
        #expect(throws: BoardDefinition.Problem.duplicateAddress(0x76)) { try BoardDefinition(parts: [part, part]).validate() }
        var broken = part
        broken.registers[1].bytes = []
        #expect(throws: BoardDefinition.Problem.part(name: "BME280", .init(place: "registers[1].bytes", reason: .badCount))) {
            try BoardDefinition(parts: [broken]).validate()
        }
        #expect(throws: I2CPartDefinition.Problem.self) { try BoardRecording(hasBus: true, gpio: nil, outside: []).differences(from: broken) }
        // More than can be read again.
        let large = (0x08...0x77 as ClosedRange<UInt8>).map { address in
            var part = part
            (part.address, part.values) = (address, nil)
            part.registers = (0...0xFF).map { .init(at: $0, name: String(repeating: "x", count: 64), bytes: [0]) }
            return part
        }
        #expect(throws: BoardDefinition.Failure.self) { try BoardDefinition(parts: large).save(instanceDir: dir, id: id, replacing: true) }
        #expect(try BoardDefinition.load(instanceDir: dir, id: id) == board)
        // One of the two without the other.
        let text = try String(contentsOf: BoardDefinition.url(instanceDir: dir, id: id), encoding: .utf8)
        #expect(throws: BoardDefinition.Problem.version(1)) {
            try JSONDecoder().decode(BoardDefinition.self, from: Data(text.replacingOccurrences(of: "\"version\" : 2", with: "\"version\" : 1").utf8)).validate()
        }
    }

    @Test func theLogNamesRegistersAndValues() throws {
        let part = try BME280.definition()
        var bus = SimulatedI2CBus([], parts: [part]), decoder = I2CDecoder(BoardDefinition(parts: [part]), fromStart: true)
        func decode(_ bytes: [UInt8], read count: Int? = nil) -> [I2CDecoder.Meaning?] {
            let messages = [I2CMessage(address: 0x76, .write(bytes))] + (count.map { [I2CMessage(address: 0x76, .read($0))] } ?? [])
            return decoder.decode(I2CRecord(zip(messages, bus.transfer(messages)).map { ($0, $1) }, duration: 0))
        }
        #expect(decode([0xD0], read: 1) == [nil, .registers(["id"], [])])
        guard case .registers(_, let before) = decode([0xF7], read: 8)[1] else { Issue.record(); return }
        #expect(before.isEmpty, "nothing is measured yet: \(before)")
        #expect(decode([0xF2, 1]) == [.registers(["ctrl_hum"], [])])
        #expect(decode([0xF4, 0x25]) == [.registers(["ctrl_meas"], [])])
        guard case .registers(let names, let values) = decode([0xF7], read: 8)[1] else { Issue.record(); return }
        #expect(names.isEmpty && values.map(\.name) == ["pressure", "temperature", "humidity"])
        #expect(zip(values, [1013, 25, 50]).allSatisfy { abs($0.value - $1) < 0.02 }, "\(values)")
        #expect(decode([0xF5], read: 5)[1] == .undefinedRegister(0xF6))
        // Refused by the definition, and the pointer is where it was.
        #expect(decode([0x10]) == [.undefinedRegister(0x10)])
        #expect(decode([0xF2, 1, 0xF4]) == [.severalBytes])
        #expect(decode([0xD0], read: 2)[1] == .undefinedRegister(0xD1))
        decoder.loseTrack()
        let read = I2CMessage(address: 0x76, .read(1))
        #expect(decoder.decode(I2CRecord(zip([read], bus.transfer([read])).map { ($0, $1) }, duration: 0)) == [.unknownRegister])
    }

    /// Its calibration isn't the definition's: read by that, 37 % would be 84 %.
    @Test func theLogNamesOnlyTheRegistersOfARealBME280() throws {
        var decoder = I2CDecoder(BoardDefinition(parts: [try BME280.definition()], real: [0x76]), fromStart: true)
        func pass(_ direction: I2CMessage.Direction, _ answer: I2CAnswer) -> I2CDecoder.Meaning? {
            decoder.decode(I2CRecord([(I2CMessage(address: 0x76, direction), answer)], duration: 0))[0]
        }
        #expect(pass(.read(2), .ok([0x68, 0x6B])) == .unknownRegister)
        _ = pass(.write([0xFD]), .ok([]))
        #expect(pass(.read(2), .ok([0x68, 0x6B])) == .registers(["data"], []))
        // It may have got the number before it failed.
        _ = pass(.write([0xFD]), .ok([]))
        #expect(pass(.write([0xF4, 1]), .refused(byte: 1)) == nil && pass(.read(2), .ok([0, 0])) == .unknownRegister)
        // Several registers at once, which the simulated one refuses.
        _ = pass(.write([0xF2, 1, 0xF4, 0x25]), .ok([]))
        #expect(pass(.read(1), .ok([0])) == .unknownRegister)
    }

    @Test func theLogDoesNotGuess() throws {
        let part = try I2CPartDefinition.parse(yaml: """
            version: 1
            name: Counter
            address: 0x48
            registers: [{ at: 0x00, name: count, bytes: [0x00] }, { at: 0x01, name: mode, bytes: [0x00], writable: [0xFF] }]
            values: [{ name: count, unit: "", at: 0x00, format: u8, min: 0, max: 100, initial: 100, scale: 1, offset: 0 }]
            """)
        var decoder = I2CDecoder(BoardDefinition(parts: [part]), fromStart: true)
        let read = I2CMessage(address: 0x48, .read(1)), point = I2CMessage(address: 0x48, .write([0]))
        func record(_ pairs: [(I2CMessage, I2CAnswer)]) -> I2CRecord { I2CRecord(pairs.map { ($0, $1) }, duration: 0) }
        #expect(decoder.decode(record([(point, .ok([])), (read, .ok([100]))]))[1] == .registers([], [.init(name: "count", value: 100, unit: "", fractionDigits: 2)]))
        // Read together with another register.
        let two = I2CMessage(address: 0x48, .read(2))
        #expect(decoder.decode(record([(point, .ok([])), (two, .ok([7, 0]))]))[1] == .registers(["mode"], [.init(name: "count", value: 7, unit: "", fractionDigits: 2)]))
        #expect(decoder.decode(record([(point, .ok([])), (read, .ok([101]))]))[1] == .registers(["count"], []), "it can't have measured that")
        #expect(decoder.decode(record([(I2CMessage(address: 0x48, .write([9])), .failed(.unsupported))])) == [nil])
        // Refused as a whole, by a replay for example.
        #expect(decoder.decode(record([(I2CMessage(address: 0x48, .write([1, 2])), .refused(byte: nil))])) == [nil])
        // No room was left for the register number.
        let long = Array(repeating: (I2CMessage(address: 0x50, .read(64)), I2CAnswer.ok(Array(repeating: 0, count: 64))), count: 4)
        #expect(decoder.decode(record(long + [(point, .ok([])), (read, .ok([7]))])).suffix(2) == [nil, .unknownRegister])

        var draft = BoardDraft(BoardDefinition(parts: [part]))
        #expect(draft.freeAddress == 0x49)
        draft.addSensor()
        #expect(draft.sensors.map(\.address) == [0x49])
        // Of 65 messages the last one is kept, but not the one before it that set the pointer.
        let empty = Array(repeating: (I2CMessage(address: 0x48, .write([])), I2CAnswer.ok([])), count: 63)
        let cut = record(empty + [(I2CMessage(address: 0x48, .write([1])), .ok([])), (I2CMessage(address: 0x48, .read(2)), .refused(byte: nil))])
        #expect(cut.messages.count == 64 && decoder.decode(cut).last == .some(.unknownRegister))
        // What isn't in a recording never came to the part.
        decoder.isReplaying = true
        #expect(decoder.decode(record([(I2CMessage(address: 0x48, .write([9])), .refused(byte: nil))])) == [nil])

        // Bits that the part never sets, and bytes from before it has measured.
        let shifted = try I2CPartDefinition.parse(yaml: """
            version: 1
            name: Light
            address: 0x20
            registers: [{ at: 0x00, name: go, bytes: [0x00], writable: [0x01], measure: { mask: 0x01, once: [0x01] } }, { at: 0x01, name: light, bytes: [0x00] }]
            values: [{ name: light, unit: lx, at: 0x01, format: u8, shift: 1, min: 0, max: 100, initial: 25, scale: 1, offset: 0 }]
            """)
        #expect(shifted.values?[0].value([0x32]) == 25 && shifted.values?[0].value([0x33]) == nil)
        var other = I2CDecoder(BoardDefinition(parts: [shifted]), fromStart: true)
        let light = (I2CMessage(address: 0x20, .write([1])), I2CMessage(address: 0x20, .read(1)))
        #expect(other.decode(record([(light.0, .ok([])), (light.1, .ok([0]))]))[1] == .registers(["light"], []))
        #expect(other.decode(record([(light.0, .ok([])), (light.1, .ok([0x32]))]))[1] == .registers([], [.init(name: "light", value: 25, unit: "lx", fractionDigits: 2)]))
        #expect(throws: I2CPartDefinition.Problem(place: "YAML", reason: .syntax("longer than 64 KiB"))) {
            let file = FileManager.default.temporaryDirectory.appending(path: "hanalima-long-\(UUID().uuidString).yaml")
            defer { try? FileManager.default.removeItem(at: file) }
            try Data(repeating: 0x20, count: 65_537).write(to: file)
            _ = try I2CPartDefinition.load(file)
        }

        var huge = part
        huge.values?[0].initial = 1e20
        #expect(BoardDraft(BoardDefinition(parts: [huge])).parts[0].initials == ["1e+20"])
    }

    /// A real part at an address where a TMP117 could be isn't taken for one.
    @Test func theLogKnowsOnlyTheSimulatedParts() {
        var decoder = I2CDecoder(BoardDefinition(i2c: [.init(address: 0x48, celsius: 25)]), fromStart: true)
        let messages = [I2CMessage(address: 0x49, .write([0])), I2CMessage(address: 0x49, .read(2))]
        #expect(decoder.decode(I2CRecord([(messages[0], .ok([])), (messages[1], .ok([1, 2]))], duration: 0)) == [nil, nil])
    }

    @Test func theEditorKeepsTheDefinition() throws {
        let part = try BME280.definition(), board = BoardDefinition(i2c: [.init(address: 0x48, celsius: 25)], parts: [part])
        var draft = BoardDraft(board)
        #expect(try draft.definition() == board)
        draft.sensors = []
        draft.parts[0].address = "0x77"
        draft.parts[0].initials[1] = " 21,5"
        let edited = try draft.definition()
        #expect(edited.i2c == nil && edited.version == 2 && edited.parts?[0].address == 0x77 && edited.parts?[0].values?[1].initial == 21.5)
        #expect(edited.parts?[0].registers == part.registers)
        draft.add(part)
        #expect(try draft.definition().parts?.map(\.address) == [0x77, 0x76])
        draft.parts[1].address = "77"
        #expect(throws: BoardDefinition.Problem.part(name: "BME280", .init(place: "address", reason: .notHexadecimal))) { try draft.definition() }
        draft.parts[1].address = "0x77"
        #expect(throws: BoardDefinition.Problem.duplicateAddress(0x77)) { try draft.definition() }
        draft.parts[1].address = "0x76"
        draft.parts[1].initials[0] = "warm"
        #expect(throws: BoardDefinition.Problem.self) { try draft.definition() }
        draft.parts = []
        #expect(try draft.definition() == BoardDefinition(i2c: []))
    }

    /// It answers for no part that is marked, and an older driver doesn't take the board.
    @Test func aRealPartIsNotSimulated() throws {
        let sensors = [BoardDefinition.Sensor(address: 0x48, celsius: 25), .init(address: 0x49, celsius: 30)]
        let board = BoardDefinition(i2c: sensors, parts: [try BME280.definition()], real: [0x49, 0x76])
        try board.validate()
        #expect(board.version == 2 && board.addresses == [0x48] && BoardDefinition(i2c: sensors, real: [0x48]).version == 2)
        var bus = SimulatedI2CBus(board)
        #expect(!bus.hasPart(at: 0x49) && bus.transfer([I2CMessage(address: 0x76, .write([0xD0]))]) == [.failed(.noBoard)])
        #expect(bus.transfer([I2CMessage(address: 0x50, .write([0xD0]))]) == [.refused(byte: 0)])
        // Not even the part of it that is for the simulated sensor, which would add 2 °C.
        let before = bus.sensors
        #expect(bus.transfer([I2CMessage(address: 0x48, .write([7, 1, 0])), I2CMessage(address: 0x49, .read(2))]) == [.failed(.unsupported), .skipped])
        #expect(bus.sensors == before)
        #expect(throws: BoardFault.Refusal.invalid) { try BoardFaults().arm(BoardFault(.i2c(address: 0x76, .fail, from: 1, count: nil)), on: board) }
        try BoardFaults().arm(BoardFault(.i2c(address: 0x76, .fail, from: 1, count: nil)), on: board, realParts: [0x76])
        for real in [[], [0x48, 0x48], [0x50]] as [[UInt8]] {
            #expect(throws: BoardDefinition.Problem.badReal) { try BoardDefinition(i2c: sensors, real: real).validate() }
        }
        // The mark goes with the part when its address changes, and the definition stays.
        var draft = BoardDraft(board)
        #expect(try draft.definition() == board)
        draft.parts[0].address = "0x77"
        draft.sensors[1].isReal = false
        #expect(try draft.definition().real == [0x77] && draft.definition().parts?.count == 1)
        draft.parts[0].isReal = false
        #expect(try draft.definition().real == nil)
    }

    @Test func aPartGoesToAFileAndBack() throws {
        var part = try BME280.definition()
        #expect(try I2CPartDefinition.parse(yaml: part.yaml()) == part)
        part.notes = "a & b * c: \"d\" \\ # e\n改行、👨‍👩‍👧 \u{2028}é - "
        part.name = "- true: 1"
        part.registers[0].name = "null"
        part.registers[1].varies = false
        part.values?[0].unit = ""
        part.values?[0].offset = 1048576.0000001
        part.values?[1].scale = 1e-7
        part.values?[1].offset = 262144
        #expect(try I2CPartDefinition.parse(yaml: part.yaml()) == part)
        part.values = []
        #expect(try I2CPartDefinition.parse(yaml: part.yaml()) == part)
        // What is in the sheet, not what was read in.
        var draft = BoardDraft(BoardDefinition(parts: [try BME280.definition()]))
        draft.parts[0].address = "0x77"
        draft.parts[0].initials[1] = "30"
        let written = try I2CPartDefinition.parse(yaml: draft.parts[0].yaml())
        #expect(written.address == 0x77 && written.values?[1].initial == 30)
        draft.parts[0].initials[1] = "warm"
        #expect(throws: (any Error).self) { try draft.parts[0].yaml() }
    }

    @Test func aFaultCanBeAsLongAsAReadOfAllValues() throws {
        let board = BoardDefinition(parts: [try BME280.definition()]), faults = BoardFaults()
        #expect(throws: BoardFault.Refusal.invalid) { try faults.arm(BoardFault(.i2c(address: 0x76, .replace(Data(count: 9)), from: 1, count: nil)), on: board) }
        try faults.arm(BoardFault(.i2c(address: 0x76, .xor(Data([0, 0, 0, 0, 0, 0, 0, 1])), from: 1, count: nil)), on: board)
        var bus = SimulatedI2CBus([], parts: board.simulatedParts)
        let answers = faults.transfer([I2CMessage(address: 0x76, .write([0xF7])), I2CMessage(address: 0x76, .read(8))]) { bus.transfer($0) }
        #expect(answers.last == .altered([0x80, 0, 0, 0x80, 0, 0, 0x80, 1], original: [0x80, 0, 0, 0x80, 0, 0, 0x80, 0]))
    }

    @Test func comparesARecordingWithTheBoard() throws {
        let part = try BME280.definition()
        // Marked as real: that is how it was recorded.
        let driver = try BME280.recording("bme280-recording").comparisons(with: BoardDefinition(parts: [part], real: [0x76]))
        #expect(driver.count == 1 && driver[0].rows.isEmpty && driver[0].messages == driver[0].compared && driver[0].expected == ["calib00", "calib26", "data"])
        let direct = try #require(BME280.recording("bme280-registers").comparisons(with: BoardDefinition(parts: [part])).first)
        let byte = try #require(direct.rows.first { $0.first.start == 0xF4 && $0.register == "ctrl_meas" })
        #expect(byte.count == 1 && byte.first.kind == .byte(register: 0xF4, real: 0x25, simulated: 0x24, isExpected: false))
        let other24 = try #require(direct.rows.first { $0.first.kind == .byte(register: 0xF4, real: 0x28, simulated: 0x24, isExpected: false) })
        #expect(other24.count == 2 && direct.compared < direct.messages)
        let refused = try #require(direct.rows.first { $0.first.start == 0x10 })
        #expect(refused.register == nil && refused.first.kind == .outcome(realSucceeded: true))
        #expect(Set(direct.rows.map(\.id)).count == direct.rows.count)
        // Without the USB board nobody knows what the part would have said.
        var away = BoardRecording(hasBus: true, gpio: nil, outside: [])
        away.entries = [.init(time: 0, item: .i2c([I2CMessage(address: 0x76, .write([0xD0])), I2CMessage(address: 0x76, .read(1))], [.failed(.noBoard), .skipped]))]
        let none = try #require(away.comparisons(with: BoardDefinition(parts: [part])).first)
        #expect(none.messages == 2 && none.compared == 0 && none.rows.isEmpty)
        // Asking for the part without data is about no register, wherever the last read ended.
        var asked = away
        let ask = BoardRecording.Entry(time: 0, item: .i2c([I2CMessage(address: 0x76, .write([]))], [.refused(byte: 0)]))
        asked.entries = [ask, .init(time: 0, item: .i2c([I2CMessage(address: 0x76, .write([0xD0]))], [.ok([])])), ask]
        #expect(try asked.comparisons(with: BoardDefinition(parts: [part])).first?.rows.map(\.count) == [2])
        var many = away
        many.entries = (0..<20).map { value in
            .init(time: 0, item: .i2c([I2CMessage(address: 0x76, .write([0])), I2CMessage(address: 0x76, .read(256))], [.ok([]), .ok(Array(repeating: UInt8(value + 1), count: 256))]))
        }
        var whole = part
        (whole.registers, whole.values) = ([.init(at: 0, name: "all", bytes: Array(repeating: 0, count: 256))], nil)
        let limited = try #require(many.comparisons(with: BoardDefinition(parts: [whole])).first)
        #expect(limited.rows.count == I2CPartComparison.maxRows && limited.omitted == 20 * 256 - limited.rows.count)
        var other = part
        other.address = 0x77
        #expect(try BME280.recording("bme280-registers").comparisons(with: BoardDefinition(i2c: [.init(address: 0x48, celsius: 1)], parts: [other])).isEmpty)
    }
}
