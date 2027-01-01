import CryptoKit
import Darwin
import Foundation

/// The loader in the ROM of an ESP32-S3 that waits for a program, at the other end of its USB
/// port (docs/32 chapter 6). Every call blocks.
/// The protocol: https://docs.espressif.com/projects/esptool/en/latest/esp32s3/advanced-topics/serial-protocol.html
final class ESP32S3ROM {
    typealias Failure = SerialPort.Failure

    struct Chip {
        /// Six bytes that no other chip has.
        var address: [UInt8]
        /// An ESP32-S3FN8, as in the AtomS3 Lite: 8 MB of flash and no PSRAM in the chip.
        var isFN8: Bool
    }

    /// The chip may refuse a program that isn't signed or encrypted, and never start again.
    struct Protected: Error {}

    private enum Command: UInt8 {
        case flashBegin = 0x02, flashData = 0x03, sync = 0x08, writeRegister = 0x09, readRegister = 0x0A
        case setFlash = 0x0B, attachFlash = 0x0D, flashMD5 = 0x13, securityInfo = 0x14
    }

    private static let blockSize = 1024, flashSize: UInt32 = 8 << 20
    private let port: SerialPort
    private var decoder = SLIP.Decoder()
    private var packets: [[UInt8]] = []

    /// Throws when nothing there waits for a program.
    init(path: String) throws {
        port = try SerialPort(path: path)
        for attempt in 1... {
            do {
                _ = try exchange(.sync, [0x07, 0x07, 0x12, 0x20] + [UInt8](repeating: 0x55, count: 32), timeout: .milliseconds(200))
                break
            } catch where attempt == 10 { throw error } catch {}
        }
        // It answers this one several times.
        usleep(50_000)
        _ = try port.read()
        (decoder, packets) = (.init(), [])
    }

    /// Nil when it isn't an ESP32-S3, and `Protected` when it is set up so. Changes nothing.
    func chip() throws -> Chip? {
        let info = try exchange(.securityInfo).data
        guard info.count >= 16, info[12..<16].elementsEqual([9, 0, 0, 0]) else { return nil }
        // Secure boot, the secure loader, which refuses what follows, and how often the encryption was switched.
        guard info[0] & 0b101 == 0, info[4] == 0 else { throw Protected() }
        // The block of the chip's fuses with its address and what is in it.
        let words = try (0..<6).map { try register(0x6000_7044 + 4 * $0) }
        return Chip(address: [8, 0].map { UInt8(truncatingIfNeeded: words[1] >> $0) } + [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: words[0] >> $0) },
                    // The package, the flash, and the PSRAM with its third bit in the next word.
                    isFN8: words[3] >> 21 & 7 == 0 && words[3] >> 27 & 7 == 1 && words[4] >> 3 & 3 == 0 && words[5] >> 19 & 1 == 0)
    }

    /// Puts an image at the start of the flash. What was there is gone from the first moment on.
    func write(_ image: Data, progress: (Double) -> Void) throws {
        // The loader doesn't stop the watchdog when it was called from a program.
        try unlocked { try setRegister(Self.watchdog, 0) }
        try unlocked(0x6000_80B8, key: 0x8F1D_312A) { try setRegister(0x6000_80B4, 0x84B0_0000) }
        _ = try exchange(.attachFlash, Self.bytes([0, 0]))
        _ = try exchange(.setFlash, Self.bytes([0, Self.flashSize, 65536, 4096, 256, 0xFFFF]))
        let bytes = [UInt8](image), size = Self.blockSize, count = (bytes.count + size - 1) / size
        _ = try exchange(.flashBegin, Self.bytes([UInt32(bytes.count), UInt32(count), UInt32(size), 0, 0]), timeout: .seconds(60))
        for index in 0..<count {
            var block = Array(bytes[index * size..<min(bytes.count, (index + 1) * size)])
            block += [UInt8](repeating: 0xFF, count: size - block.count)
            _ = try exchange(.flashData, Self.bytes([UInt32(size), UInt32(index), 0, 0]) + block, checksum: block.reduce(0xEF, ^))
            progress(Double(index + 1) / Double(count))
        }
        let sum = try exchange(.flashMD5, Self.bytes([0, UInt32(bytes.count), 0, 0]), timeout: .seconds(60)).data
        guard sum.elementsEqual(Insecure.MD5.hash(data: image).flatMap { String(format: "%02x", $0).utf8 }) else {
            throw Failure(description: "the flash has something else than what was written")
        }
    }

    /// Starts the program, by the watchdog: after a long press of the button the port's signals
    /// lead back here.
    func restart() throws {
        try setRegister(Self.watchdogLock, Self.watchdogKey)
        try setRegister(0x6000_809C, 2000)
        try setRegister(Self.watchdog, 1 << 31 | 5 << 28 | 1 << 8 | 2)
        // It may be gone already.
        try? setRegister(Self.watchdogLock, 0)
    }

    // MARK: - Registers

    private static let watchdog: UInt32 = 0x6000_8098, watchdogLock: UInt32 = 0x6000_80B0, watchdogKey: UInt32 = 0x50D8_3AA1

    private func unlocked(_ lock: UInt32 = watchdogLock, key: UInt32 = watchdogKey, _ body: () throws -> Void) throws {
        try setRegister(lock, key)
        try body()
        try setRegister(lock, 0)
    }

    private func register(_ address: UInt32) throws -> UInt32 { try exchange(.readRegister, Self.bytes([address])).value }

    private func setRegister(_ address: UInt32, _ value: UInt32) throws {
        _ = try exchange(.writeRegister, Self.bytes([address, value, .max, 0]))
    }

    // MARK: - Packets

    private static func bytes(_ words: [UInt32]) -> [UInt8] {
        words.flatMap { word in [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: word >> $0) } }
    }

    /// None is sent again: without an answer it isn't known what became of it.
    private func exchange(_ command: Command, _ data: [UInt8] = [], checksum: UInt8 = 0, timeout: Duration = .seconds(3)) throws -> (value: UInt32, data: [UInt8]) {
        let deadline = ContinuousClock.now + timeout
        try port.write(SLIP.encode([0, command.rawValue, UInt8(data.count & 0xFF), UInt8(data.count >> 8), checksum, 0, 0, 0] + data), until: deadline)
        while true {
            while packets.isEmpty {
                try port.wait(for: POLLIN, until: deadline)
                packets = decoder.receive(try port.read())
            }
            let answer = packets.removeFirst()
            guard answer.count >= 12, answer[0] == 1, answer[1] == command.rawValue else { continue }
            // Four bytes of status are last.
            let status = answer.suffix(4)
            guard status.first == 0 else { throw Failure(description: "the chip refused \(command): \(status.dropFirst().first ?? 0)") }
            return (answer[4..<8].reversed().reduce(0) { $0 << 8 | UInt32($1) }, Array(answer[8..<answer.count - 4]))
        }
    }
}

/// How the loader's packets are told apart.
enum SLIP {
    private static let end: UInt8 = 0xC0, escape: UInt8 = 0xDB

    static func encode(_ packet: [UInt8]) -> [UInt8] {
        [end] + packet.flatMap { $0 == end ? [escape, 0xDC] : $0 == escape ? [escape, 0xDD] : [$0] } + [end]
    }

    struct Decoder {
        /// Nil before the first packet: what a program said before isn't one.
        private var packet: [UInt8]?
        private var isEscaped = false

        mutating func receive(_ bytes: some Sequence<UInt8>) -> [[UInt8]] {
            var packets: [[UInt8]] = []
            for byte in bytes {
                if byte == end {
                    if let packet, !packet.isEmpty { packets.append(packet) }
                    (packet, isEscaped) = ([], false)
                } else if isEscaped {
                    packet?.append(byte == 0xDC ? end : escape)
                    isEscaped = false
                } else if byte == escape {
                    isEscaped = true
                } else {
                    packet?.append(byte)
                }
            }
            return packets
        }
    }
}
