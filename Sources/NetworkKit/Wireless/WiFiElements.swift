import Foundation

/// The information elements of a beacon or an association request: what a radio says it can do.
/// Elements this code doesn't know are kept and simply never asked for.
public struct WiFiElements: Equatable, Sendable {
    private var plain: [UInt8: [UInt8]] = [:]
    private var extended: [UInt8: [UInt8]] = [:]

    public init(_ bytes: some Collection<UInt8>) {
        let b = Array(bytes)
        var at = 0
        while at + 2 <= b.count {
            let end = at + 2 + Int(b[at + 1])
            guard end <= b.count else { break }
            if b[at] != 255 {
                plain[b[at]] = Array(b[(at + 2)..<end])
            } else if end > at + 2 {
                extended[b[at + 2]] = Array(b[(at + 3)..<end])
            }
            at = end
        }
    }

    /// The element `id`, if it has at least `length` bytes.
    func element(_ id: UInt8, atLeast length: Int) -> [UInt8]? { plain[id].flatMap { $0.count >= length ? $0 : nil } }
    /// The element with the extended number `id` (without that number), if it has at least `length` bytes.
    func extendedElement(_ id: UInt8, atLeast length: Int) -> [UInt8]? { extended[id].flatMap { $0.count >= length ? $0 : nil } }
}

/// The few fields of an 802.11 frame the air looks at. Everything else passes unread.
struct WiFiFrame {
    let bytes: [UInt8]

    /// Type and subtype.
    private var kind: UInt8 { bytes[0] & 0xfc }
    var receiver: MACBytes { MACBytes(bytes[4..<10])! }
    /// Nil for acknowledgements and the like, which don't name their sender.
    var transmitter: MACBytes? { bytes.count >= 16 ? MACBytes(bytes[10..<16]) : nil }
    /// Data frames of stations that take part in 802.11n or newer carry a QoS field, as do the
    /// empty ones that only ask whether the other side is still there.
    var isQoSData: Bool { (kind == 0x88 || kind == 0xc8) && bytes.count >= 26 }

    /// Whether it carries something for the network, unlike management frames and empty data frames.
    var hasData: Bool { kind & 0x4c == 0x08 }

    /// What a frame says about a station's connection.
    enum Event: Equatable {
        case authenticates(station: MACBytes, ap: MACBytes)
        /// The access point's answer to an association request, unless it refuses.
        case isLetIn(station: MACBytes, ap: MACBytes)
        /// Either side ends it. Without a station, the access point ends all.
        case leaves(station: MACBytes?, ap: MACBytes)
        case data(station: MACBytes, ap: MACBytes, isUp: Bool, isProtected: Bool)
    }

    var event: Event? {
        guard bytes.count >= 24, let transmitter else { return nil }
        let ap = MACBytes(bytes[16..<22])!
        switch kind {
        case 0xb0 where transmitter != ap: return .authenticates(station: transmitter, ap: ap)
        case 0x10, 0x30: return bytes.count >= 28 && bytes.le16(26) == 0 ? .isLetIn(station: receiver, ap: transmitter) : nil
        case 0xa0, 0xc0: return .leaves(station: transmitter != ap ? transmitter : receiver.isGroup ? nil : receiver, ap: ap)
        default:
            guard hasData, !receiver.isGroup else { return nil }
            let isProtected = bytes[1] & 0x40 != 0
            switch bytes[1] & 3 {
            case 1: return .data(station: transmitter, ap: receiver, isUp: true, isProtected: isProtected)
            case 2: return .data(station: receiver, ap: transmitter, isUp: false, isProtected: isProtected)
            default: return nil
            }
        }
    }

    /// Of a beacon.
    var announcesEncryption: Bool { bytes[34] & 0x10 != 0 }

    /// What an AP announces about its network.
    var beaconElements: WiFiElements? {
        guard kind == 0x80, bytes.count >= 36 else { return nil }
        return WiFiElements(bytes[36...])
    }

    /// What a station says when it asks an AP to let it in (first time, or again).
    var associationElements: WiFiElements? {
        switch kind {
        case 0x00 where bytes.count >= 28: WiFiElements(bytes[28...])
        case 0x20 where bytes.count >= 34: WiFiElements(bytes[34...])
        default: nil
        }
    }
}
