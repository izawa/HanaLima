import Foundation

/// How messages are cut out of the byte stream from and to the USB board (docs/30, chapter 5):
/// COBS(body + CRC-32) and a zero byte. The firmware's side is Firmware/common/frame.c.
enum BoardFrame {
    static let maxBody = 587
    private static let crcSize = 4

    static func encode(_ body: [UInt8]) -> [UInt8] {
        let crc = crc32(body)
        var wire: [UInt8] = [0], codeAt = 0
        for byte in body + (0..<4).map({ UInt8(truncatingIfNeeded: crc >> (8 * $0)) }) {
            if wire.count - codeAt == 255 {
                wire[codeAt] = 255
                codeAt = wire.count
                wire.append(0)
            }
            if byte == 0 {
                wire[codeAt] = UInt8(wire.count - codeAt)
                codeAt = wire.count
            }
            wire.append(byte)
        }
        wire[codeAt] = UInt8(wire.count - codeAt)
        return wire + [0]
    }

    /// Nil for a damaged frame. `wire` is without the zero byte at the end.
    fileprivate static func decode(_ wire: [UInt8]) -> [UInt8]? {
        var bytes: [UInt8] = [], at = 0
        while at < wire.count {
            let code = Int(wire[at])
            guard code > 0, at + code <= wire.count else { return nil }
            bytes += wire[at + 1 ..< at + code]
            at += code
            if code != 255, at < wire.count { bytes.append(0) }
        }
        guard bytes.count > crcSize, bytes.count <= maxBody + crcSize else { return nil }
        let body = Array(bytes.dropLast(crcSize))
        let crc = bytes.suffix(crcSize).reversed().reduce(0) { $0 << 8 | UInt32($1) }
        return crc == crc32(body) ? body : nil
    }

    /// CRC-32/ISO-HDLC.
    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        ~bytes.reduce(~0) { crc, byte in
            (0..<8).reduce(crc ^ UInt32(byte)) { crc, _ in crc >> 1 ^ (crc & 1 == 1 ? 0xEDB8_8320 : 0) }
        }
    }

    /// Takes the stream in pieces of any size. Damaged frames are dropped.
    struct Decoder {
        private static let maxWire = maxBody + crcSize + (maxBody + crcSize) / 254 + 1
        private var wire: [UInt8] = []

        /// The bodies that `bytes` completes.
        mutating func receive(_ bytes: some Sequence<UInt8>) -> [[UInt8]] {
            var bodies: [[UInt8]] = []
            for byte in bytes {
                if byte != 0 {
                    // One more than fits is enough to know that it is too long.
                    if wire.count <= Self.maxWire { wire.append(byte) }
                    continue
                }
                if wire.count <= Self.maxWire, let body = decode(wire) { bodies.append(body) }
                wire = []
            }
            return bodies
        }
    }
}
