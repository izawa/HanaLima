import Foundation
import Testing
@testable import LimaKit

struct I2CWaveformTests {
    private static func ok(_ address: UInt8, write bytes: [UInt8]) -> I2CRecord.Message {
        .init(address: address, isRead: false, length: bytes.count, data: Data(bytes), outcome: .ok)
    }

    private static func ok(_ address: UInt8, read bytes: [UInt8]) -> I2CRecord.Message {
        .init(address: address, isRead: true, length: bytes.count, data: Data(bytes), outcome: .ok)
    }

    private static func failed(_ address: UInt8, write bytes: [UInt8], at byte: Int?) -> I2CRecord.Message {
        .init(address: address, isRead: false, length: bytes.count, data: Data(bytes), outcome: .failed, refusedByte: byte)
    }

    private static func record(_ messages: I2CRecord.Message..., count: Int? = nil) -> I2CRecord {
        I2CRecord(messages: messages, messageCount: count ?? messages.count, duration: 0)
    }

    private static let reading = record(ok(0x48, write: [0]), ok(0x48, read: [0x0C, 0x80]))

    /// Reads the wires as a part would: a bit at each rising clock, START and STOP while it is high.
    private func decode(_ waveform: I2CWaveform) throws -> String {
        var text: [String] = [], bits: [Bool] = []
        for (before, now) in zip(waveform.points, waveform.points.dropFirst()) {
            try #require(now.time > before.time)
            try #require((now.sda != before.sda) != (now.scl != before.scl), "one wire at a time")
            if now.scl, !before.scl {
                bits.append(now.sda)
                guard bits.count == 9 else { continue }
                text.append(String(format: "%02X", bits.prefix(8).reduce(0) { $0 << 1 | ($1 ? 1 : 0) }) + (bits[8] ? "n" : "a"))
                bits = []
            } else if now.scl, before.scl {
                // The clock before a START or STOP carries no bit.
                try #require(bits.count <= 1)
                bits = []
                text.append(now.sda ? "P" : "S")
            }
        }
        return text.joined(separator: " ")
    }

    @Test(arguments: I2CWaveform.Speed.allCases)
    func aReadingOfTheTemperature(speed: I2CWaveform.Speed) throws {
        let waveform = try I2CWaveform(Self.reading, speed: speed)
        #expect(try decode(waveform) == "S 90a 00a S 91a 0Ca 80n P")
        #expect(waveform.clocks == 45)
        #expect(speed.time(clocks: 45) == (speed == .standard ? 450_000 : 112_500))
        #expect(waveform.end > speed.time(clocks: 45))
        #expect(waveform.points.last?.sda == true && waveform.points.last?.scl == true)
    }

    @Test func marksCoverTheTransferWithoutGaps() throws {
        let waveform = try I2CWaveform(Self.reading, speed: .fast)
        #expect(waveform.marks.map(\.kind) == [.start, .address(0x48, isRead: false), .ack, .data(0), .ack, .repeatedStart,
                                               .address(0x48, isRead: true), .ack, .data(0x0C), .ack, .data(0x80), .nack, .stop])
        for (one, next) in zip(waveform.marks, waveform.marks.dropFirst()) { #expect(one.end == next.start) }
    }

    @Test func endsWhereAPartRefuses() throws {
        let skipped = I2CRecord.Message(address: 0x48, isRead: true, length: 2, data: Data(), outcome: .skipped)
        #expect(try decode(I2CWaveform(Self.record(Self.failed(0x10, write: [1, 2], at: 0), skipped), speed: .fast)) == "S 20n P")
        #expect(try decode(I2CWaveform(Self.record(Self.failed(0x48, write: [5, 6, 7], at: 1), skipped), speed: .fast)) == "S 90a 05n P")
        #expect(try decode(I2CWaveform(Self.record(Self.ok(0x48, write: [])), speed: .fast)) == "S 90a P")
    }

    @Test func saysWhyThereIsNone() {
        func reason(_ record: I2CRecord) -> I2CWaveform.Impossible? {
            do throws(I2CWaveform.Impossible) { _ = try I2CWaveform(record, speed: .fast); return nil } catch { return error }
        }
        #expect(reason(Self.record(Self.ok(0x48, read: []))) == .emptyRead)
        #expect(reason(Self.record(Self.ok(0x48, write: [0]), count: 65)) == .cut)
        #expect(reason(Self.record(.init(address: 0x48, isRead: true, length: 65, data: Data(count: 64), outcome: .ok))) == .cut)
        for byte in [nil, -1, 3] { #expect(reason(Self.record(Self.failed(0x48, write: [7, 1], at: byte))) == .refusedOtherwise) }
        #expect(reason(Self.record(Self.failed(0x48, write: [], at: 1))) == .refusedOtherwise)
        #expect(reason(Self.record(.init(address: 0, isRead: false, length: 0, data: Data(), outcome: .malformed))) == .malformed)
        #expect(reason(Self.record(.init(address: 0x48, isRead: false, length: 0, data: Data(), outcome: .unfinished))) == .unfinished)
    }

    /// What the simulated bus answers is what the waveform needs.
    @Test func aTransferOnTheSimulatedBus() throws {
        var bus = SimulatedI2CBus([.init(address: 0x48, celsius: 25)])
        func wires(_ messages: [I2CMessage]) throws -> String {
            try decode(I2CWaveform(I2CRecord(Array(zip(messages, bus.transfer(messages).map(Optional.some))), duration: 0), speed: .standard))
        }
        #expect(try wires([.init(address: 0x48, .write([0])), .init(address: 0x48, .read(2))]) == "S 90a 00a S 91a 0Ca 80n P")
        #expect(try wires([.init(address: 0x48, .write([5, 0, 0])), .init(address: 0x48, .read(2))]) == "S 90a 05n P")
        #expect(try wires([.init(address: 0x50, .read(1))]) == "S A1n P")
    }

    @Test func writesAVCD() throws {
        let text = String(decoding: BoardExport.vcd(try I2CWaveform(Self.record(Self.ok(0x48, write: [])), speed: .fast)), as: UTF8.self)
        #expect(text.hasPrefix("""
            $comment Computed from the bytes of a transfer for 400000 Hz, not measured. $end
            $timescale 1 ns $end
            $scope module board $end
            $var wire 1 ! SDA_calculated $end
            $var wire 1 " SCL_calculated $end
            $upscope $end
            $enddefinitions $end
            #0
            $dumpvars
            1!
            1"
            $end
            #1250
            0!
            #2500
            0"

            """))
        #expect(text.hasSuffix("1!\n#\(try I2CWaveform(Self.record(Self.ok(0x48, write: [])), speed: .fast).end)\n"))
    }
}
