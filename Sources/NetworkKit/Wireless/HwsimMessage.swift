import Foundation

/// The messages between Linux's `mac80211_hwsim` and the air (virtio device 29): generic netlink,
/// written from the kernel's description of them. Values are little-endian.
public enum HwsimMessage {
    public typealias Address = MACBytes

    /// One rate the guest wants tried, and how often. An index below zero ends the list.
    public struct Attempt: Equatable, Sendable {
        public var index: Int
        public var count: Int
        public init(index: Int, count: Int) { self.index = index; self.count = count }
    }

    /// A frame a guest sends. Every one must be answered with `result`, or the guest keeps it.
    public struct Transmission: Equatable, Sendable {
        public var radio: Address
        public var frame: [UInt8]
        public var flags: UInt32
        public var attempts: [Attempt]
        public var cookie: [UInt8]
        public var frequency: UInt32

        /// Whether the receiver of a frame that has one receiver acknowledges it.
        public var wantsAck: Bool { flags & HwsimMessage.noAck == 0 }
    }

    private enum Attribute: UInt16 {
        case receiver = 1, transmitter, frame, flags, rxRate, signal, txInfo, cookie, frequency = 19
    }
    private static let commandFrame: UInt8 = 2, commandResult: UInt8 = 3
    private static let noAck: UInt32 = 2, acknowledged: UInt32 = 4
    private static let headerLength = 20
    static let maxAttempts = 4
    /// The longest frame mac80211 makes (IEEE80211_MAX_MPDU_LEN_VHT), and the most tries at one rate hwsim takes.
    static let longestFrame = 11454, maxTries = 11

    /// Nil for anything that isn't a complete transmission: the guest is not trusted.
    public static func transmission(_ m: [UInt8]) -> Transmission? {
        guard m.count >= headerLength, m[16] == commandFrame else { return nil }
        var radio: Address?, frame: [UInt8]?, flags: UInt32?, attempts: [Attempt]?, cookie: [UInt8]?, frequency: UInt32?
        var at = headerLength
        while at + 4 <= m.count {
            let length = Int(m.le16(at))
            guard length >= 4, at + length <= m.count else { return nil }
            let value = m[(at + 4)..<(at + length)]
            switch Attribute(rawValue: m.le16(at + 2) & 0x3fff) {
            case .transmitter: radio = Address(value)
            case .frame: frame = Array(value)
            case .flags where value.count == 4: flags = m.le32(value.startIndex)
            case .frequency where value.count == 4: frequency = m.le32(value.startIndex)
            case .cookie where value.count == 8: cookie = Array(value)
            case .txInfo where value.count == 2 * maxAttempts:
                attempts = stride(from: value.startIndex, to: value.endIndex, by: 2)
                    .map { Attempt(index: Int(Int8(bitPattern: m[$0])), count: min(Int(m[$0 + 1]), maxTries)) }
            default: break
            }
            at += (length + 3) & ~3
        }
        // The shortest frame is an acknowledgement (10 bytes); the first address is the receiver.
        guard let radio, let frame, (10...longestFrame).contains(frame.count), let flags, let attempts, let cookie, let frequency else { return nil }
        return Transmission(radio: radio, frame: frame, flags: flags, attempts: attempts, cookie: cookie, frequency: frequency)
    }

    /// Whether a message for a guest is the answer to one of its transmissions.
    public static func isResult(_ m: [UInt8]) -> Bool { m.count > 16 && m[16] == commandResult }

    /// What became of a transmission.
    public static func result(of t: Transmission, acknowledged acked: Bool, attempts: [Attempt], signal: Int) -> [UInt8] {
        message(commandResult) { m in
            m.put(.transmitter, t.radio.bytes)
            m.put(.flags, (acked ? t.flags | acknowledged : t.flags).littleEndianBytes)
            m.put(.cookie, t.cookie)
            m.put(.signal, UInt32(bitPattern: Int32(signal)).littleEndianBytes)
            let reported = attempts.prefix(maxAttempts) + Array(repeating: Attempt(index: -1, count: 0), count: max(0, maxAttempts - attempts.count))
            m.put(.txInfo, reported.flatMap { [UInt8(bitPattern: Int8(clamping: $0.index)), UInt8(clamping: $0.count)] })
        }
    }

    /// A frame for a guest's radio. `rateIndex` is a place in the band's list of 802.11a/b/g
    /// rates: hwsim has no way to pass a newer one.
    public static func delivery(_ frame: [UInt8], to radio: Address, rateIndex: Int, signal: Int, frequency: UInt32) -> [UInt8] {
        message(commandFrame) { m in
            m.put(.receiver, radio.bytes)
            m.put(.frame, frame)
            m.put(.rxRate, UInt32(rateIndex).littleEndianBytes)
            m.put(.signal, UInt32(bitPattern: Int32(signal)).littleEndianBytes)
            m.put(.frequency, frequency.littleEndianBytes)
        }
    }

    private static func message(_ command: UInt8, _ body: (inout Builder) -> Void) -> [UInt8] {
        // Length (set below), a message type hwsim doesn't look at, no flags, sequence or port; then the command.
        var b = Builder(bytes: [0, 0, 0, 0, 0x10, 0, 0, 0] + [UInt8](repeating: 0, count: 8) + [command, 1, 0, 0])
        body(&b)
        b.bytes.replaceSubrange(0..<4, with: UInt32(b.bytes.count).littleEndianBytes)
        return b.bytes
    }

    private struct Builder {
        var bytes: [UInt8]
        mutating func put(_ a: Attribute, _ value: [UInt8]) {
            bytes += UInt16(value.count + 4).littleEndianBytes + a.rawValue.littleEndianBytes
            bytes += value
            while bytes.count % 4 != 0 { bytes.append(0) }
        }
    }
}

/// Six bytes, as a value that is cheap to hash.
public struct MACBytes: Hashable, Sendable, CustomStringConvertible {
    private let value: UInt64

    public init?(_ bytes: some Collection<UInt8>) {
        guard bytes.count == 6 else { return nil }
        value = bytes.reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// Six hexadecimal numbers with colons between them.
    public init?(string: String) {
        let parts = string.split(separator: ":", omittingEmptySubsequences: false)
        let bytes = parts.compactMap { $0.count == 2 ? UInt8($0, radix: 16) : nil }
        guard parts.count == 6 else { return nil }
        self.init(bytes)
    }

    /// An address for a VM's first radio: made up (locally administered), with room for those after it.
    public static func randomRadio() -> MACBytes {
        var bytes = (0..<6).map { _ in UInt8.random(in: 0...255) }
        bytes[0] = bytes[0] & 0xfc | 0x02
        bytes[5] &= 0xf0
        return MACBytes(bytes)!
    }

    /// The address after this one.
    public var next: MACBytes { MACBytes(bytes.dropLast() + [bytes[5] &+ 1])! }

    public var bytes: [UInt8] { (0..<6).map { UInt8(truncatingIfNeeded: value >> (40 - 8 * $0)) } }
    public var isGroup: Bool { value >> 40 & 1 != 0 }
    public var description: String { bytes.map { String(format: "%02x", $0) }.joined(separator: ":") }
}

extension [UInt8] {
    func le16(_ i: Int) -> UInt16 { UInt16(self[i]) | UInt16(self[i + 1]) << 8 }
    func le32(_ i: Int) -> UInt32 { UInt32(le16(i)) | UInt32(le16(i + 2)) << 16 }
}

extension FixedWidthInteger {
    var littleEndianBytes: [UInt8] { withUnsafeBytes(of: littleEndian) { Array($0) } }
}
