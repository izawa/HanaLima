import CryptoKit
import Darwin
import Foundation
import Synchronization
import Testing
@testable import LimaKit

struct AtomS3WriterTests {
    private static let image = Data((0..<2500).map { UInt8(truncatingIfNeeded: $0) })
    private static let chip = AtomS3Writer.Target.chip("28:84:85:78:72:B8"), board = AtomS3Writer.Target.board("41532884857872B8")

    /// An AtomS3 Lite: its chip, and the firmware that runs after it was written.
    private final class Device: Sendable {
        let rom: FakeROM, firmware: FakeUSBBoard
        /// Whether it runs HanaLima's firmware at first.
        private let isBoard: Mutex<Bool>

        init(_ rom: FakeROM, isBoard: Bool = false, id: [UInt8] = [0x41, 0x53] + FakeROM.address) throws {
            self.rom = rom
            firmware = try FakeUSBBoard(kind: USBBoard.Kind.atomS3Lite.rawValue, id: id)
            self.isBoard = Mutex(isBoard)
        }

        var writer: AtomS3Writer {
            var writer = AtomS3Writer()
            writer.patience = .milliseconds(500)
            writer.ports = { [self] in
                // Asked once before it is opened at 1200 baud, which a pseudo-terminal doesn't tell.
                let runs = isBoard.withLock { let was = $0; $0 = false; return was } || rom.hasRestarted.withLock(\.self)
                return runs ? [.init(usbID: (0x303A, 0x4001), product: "HanaLima Board", serial: "41532884857872B8", path: firmware.path)]
                    : [.init(usbID: (0x303A, 0x1001), product: "USB JTAG/serial debug unit", serial: "28:84:85:78:72:B8", path: rom.path)]
            }
            return writer
        }

        func close() {
            rom.close()
            firmware.close()
        }
    }

    @Test(arguments: [chip, board]) func writes(_ target: AtomS3Writer.Target) throws {
        let device = try Device(FakeROM(), isBoard: target == Self.board)
        defer { device.close() }
        var progress: [Double] = []
        let serial = try device.writer.write(Self.image, to: target) { progress.append($0) }
        #expect(serial == "41532884857872B8")
        #expect(progress == [1 / 3, 2 / 3, 1])
        let goodbyes = device.firmware.goodbyes.withLock(\.self)
        #expect(goodbyes == 1)
        // The last block is filled up.
        let flash = device.rom.flash.withLock(\.self)
        #expect(flash == Array(Self.image) + [UInt8](repeating: 0xFF, count: 3 * 1024 - 2500))
    }

    /// Nothing may be erased.
    @Test(arguments: [
        (FakeROM.Trait.otherChip, AtomS3Writer.Failure.notAnAtomS3Lite), (.psram, .notAnAtomS3Lite), (.smallFlash, .notAnAtomS3Lite),
        (.secureBoot, .protected), (.secureLoader, .protected), (.encrypted, .protected), (.otherAddress, .lost("another chip answered")), (.runsAProgram, .notWaiting),
    ])
    func refuses(_ trait: FakeROM.Trait, _ failure: AtomS3Writer.Failure) throws {
        let device = try Device(FakeROM(trait))
        defer { device.close() }
        #expect(throws: failure) { try device.writer.write(Self.image, to: Self.chip) { _ in } }
        let commands = device.rom.commands.withLock(\.self)
        #expect(!commands.contains(0x02))
    }

    /// Another one, connected after the person chose.
    @Test(arguments: [chip, board]) func refusesSeveral(_ target: AtomS3Writer.Target) throws {
        let device = try Device(FakeROM(), isBoard: target == Self.board)
        defer { device.close() }
        var writer = device.writer
        let ports = writer.ports
        writer.ports = { ports() + [.init(usbID: (0x303A, 0x1001), product: "USB JTAG/serial debug unit", serial: "28:84:85:00:00:01", path: "/dev/null")] }
        #expect(throws: AtomS3Writer.Failure.severalDevices) { try writer.write(Self.image, to: target) { _ in } }
        let commands = device.rom.commands.withLock(\.self)
        #expect(commands.isEmpty)
    }

    /// As esptool takes a port.
    @Test func refusesALockedPort() throws {
        let device = try Device(FakeROM())
        defer { device.close() }
        let other = open(device.rom.path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        defer { close(other) }
        try #require(flock(other, LOCK_EX | LOCK_NB) == 0)
        #expect(throws: AtomS3Writer.Failure.inUse) { try device.writer.write(Self.image, to: Self.chip) { _ in } }
        let commands = device.rom.commands.withLock(\.self)
        #expect(commands.isEmpty)
    }

    /// Writes the firmware in the app to a real AtomS3 Lite. `HANALIMA_ATOM_WRITE` is its serial
    /// number, or the address of its chip after a long press of its button.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_ATOM_WRITE"] != nil))
    func writesToARealOne() throws {
        let serial = try #require(ProcessInfo.processInfo.environment["HANALIMA_ATOM_WRITE"])
        let writer = AtomS3Writer(), target = serial.contains(":") ? AtomS3Writer.Target.chip(serial) : .board(serial), image = try Data(contentsOf: Self.shipped)
        let path = try #require(writer.ports().first { $0.serial == serial }?.path)
        // Somebody else has it. A pseudo-terminal doesn't know of that.
        do {
            let other = try SerialPort(path: path)
            #expect(throws: AtomS3Writer.Failure.inUse) { try writer.write(image, to: target) { _ in } }
            withExtendedLifetime(other) {}
        }
        let start = ContinuousClock.now
        print("wrote \(try writer.write(image, to: target) { _ in }) in \(ContinuousClock.now - start)")
    }

    private static let shipped = URL(filePath: #filePath).appending(path: "../../../Resources/Firmware/HanaLima-AtomS3-Lite.bin").standardized

    @Test func tellsWhenItWasInterrupted() throws {
        for trait in [FakeROM.Trait.forgets, .refusesABlock] {
            let device = try Device(FakeROM(trait))
            defer { device.close() }
            do {
                _ = try device.writer.write(Self.image, to: Self.chip) { _ in }
                Issue.record("it was written")
            } catch {
                guard case .interrupted = error else { throw error }
            }
            let hasRestarted = device.rom.hasRestarted.withLock(\.self)
            #expect(!hasRestarted)
        }
    }

    /// The driver of a running VM looks for its board all the time.
    @Test func startsInAVM() throws {
        let device = try Device(FakeROM())
        defer { device.close() }
        let vm = open(device.firmware.path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        defer { close(vm) }
        try #require(flock(vm, LOCK_EX | LOCK_NB) == 0)
        #expect(try device.writer.write(Self.image, to: Self.chip) { _ in } == "41532884857872B8")
    }

    /// Another board that shows up isn't the one that was written.
    @Test func tellsWhenItDoesNotStart() throws {
        let device = try Device(FakeROM(), id: [UInt8](repeating: 1, count: 8))
        defer { device.close() }
        #expect(throws: AtomS3Writer.Failure.notStarted) { try device.writer.write(Self.image, to: Self.chip) { _ in } }
    }

    @Test func slip() {
        let packets: [[UInt8]] = [[1, 0xC0, 0xDB, 2], [0xDC]], stream = packets.flatMap(SLIP.encode)
        // What a program said before, and any split.
        for split in 0...stream.count {
            var decoder = SLIP.Decoder()
            let received = decoder.receive([7, 8]) + decoder.receive(stream[..<split]) + decoder.receive(stream[split...])
            #expect(received == packets)
        }
    }

    /// What release.sh compares to the sources: an image for the ESP32-S3, for the start of its flash.
    @Test func theImageInTheApp() throws {
        let image = try Data(contentsOf: Self.shipped)
        #expect(image[0] == 0xE9 && image[12] == 9 && image[0x8000] == 0xAA && image[0x10000] == 0xE9 && image.count < 8 << 20)
    }
}

/// The loader of an ESP32-S3 on a pseudo-terminal.
final class FakeROM: Sendable {
    enum Trait: Sendable { case none, otherChip, psram, smallFlash, secureBoot, secureLoader, encrypted, otherAddress, runsAProgram, forgets, refusesABlock }

    static let address: [UInt8] = [0x28, 0x84, 0x85, 0x78, 0x72, 0xB8]
    let path: String
    let commands = Mutex<[UInt8]>([]), flash = Mutex<[UInt8]>([]), hasRestarted = Mutex(false)
    private let master: Int32, trait: Trait
    private let isDone = Mutex(false)

    init(_ trait: Trait = .none) throws {
        self.trait = trait
        (master, path) = try FakeUSBBoard.terminal()
        _ = fcntl(master, F_SETFL, O_NONBLOCK)
        Thread.detachNewThread { [self] in run() }
    }

    func close() { isDone.withLock { $0 = true } }

    private func run() {
        defer { Darwin.close(master) }
        var decoder = SLIP.Decoder()
        while !isDone.withLock(\.self) {
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = read(master, &buffer, buffer.count)
            guard count > 0 else { usleep(500); continue }
            for packet in decoder.receive(buffer.prefix(count)) where trait != .runsAProgram { answer(packet[1], Array(packet[8...])) }
        }
    }

    private func answer(_ command: UInt8, _ data: [UInt8]) {
        commands.withLock { $0.append(command) }
        var value: [UInt8] = [0, 0, 0, 0], answer: [UInt8] = [], status: UInt8 = 0
        func word(_ at: Int) -> UInt32 { data[at..<at + 4].reversed().reduce(0) { $0 << 8 | UInt32($1) } }
        switch command {
        case 0x02: flash.withLock { $0 = [] }
        case 0x03:
            if trait == .refusesABlock { status = 1 } else { flash.withLock { $0 += data[16...] } }
        case 0x09: if word(0) == 0x6000_8098, word(4) != 0 { hasRestarted.withLock { $0 = true } }
        case 0x0A where trait == .secureLoader: status = 1
        case 0x0A:
            let address = Self.address, other: UInt8 = trait == .otherAddress ? 1 : 0
            value = switch word(0) {
            case 0x6000_7044: [address[5] ^ other, address[4], address[3], address[2]]
            case 0x6000_7048: [address[1], address[0], 0, 0]
            // As read from a real one.
            case 0x6000_7050: trait == .smallFlash ? [0, 0, 0x08, 0x94] : [0, 0, 0x08, 0x8C]
            case 0x6000_7054: trait == .psram ? [0x09, 0, 0, 0] : [0x01, 0, 0, 0]
            default: value
            }
        case 0x13:
            let length = Int(word(4)), sum = Insecure.MD5.hash(data: flash.withLock { Array($0.prefix(length)) }).flatMap { Array(String(format: "%02x", $0).utf8) }
            answer = trait == .forgets ? Array(sum.reversed()) : sum
        case 0x14:
            answer = [trait == .secureBoot ? 1 : trait == .secureLoader ? 4 : 0, 0, 0, 0, trait == .encrypted ? 1 : 0] + [UInt8](repeating: 0, count: 7)
                + [trait == .otherChip ? 5 : 9, 0, 0, 0, 0, 0, 0, 0]
        default: break
        }
        let body = answer + [status, status, 0, 0], frame = SLIP.encode([1, command, UInt8(body.count), 0] + value + body)
        for _ in 0..<(command == 0x08 ? 8 : 1) { _ = frame.withUnsafeBytes { write(master, $0.baseAddress, $0.count) } }
    }
}
