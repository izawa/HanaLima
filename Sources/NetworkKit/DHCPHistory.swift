import Foundation

/// One DHCP message netd's responder took up, with the reply it decided on (docs/17). The reply
/// is what netd built, not proof that it arrived: a fault or a full queue can still drop it.
public struct DHCPExchange: Codable, Sendable, Hashable {
    public enum Message: String, Codable, Sendable {
        case discover, offer, request, decline, ack, nak, release, inform

        /// The message for an option 53 value, or nil for one netd doesn't deal in.
        public init?(code: UInt8) {
            let all: [Message] = [.discover, .offer, .request, .decline, .ack, .nak, .release, .inform]
            guard (1...8).contains(code) else { return nil }
            self = all[Int(code) - 1]
        }

        public var name: String { rawValue.uppercased() }

        /// What a client sends and netd takes up (an OFFER, ACK or NAK from a client is ignored).
        public var isFromClient: Bool { [.discover, .request, .decline, .release, .inform].contains(self) }
    }

    /// Counts up within one run of the helper: the order even when the clock steps back.
    public var sequence: UInt64
    public var at: Date
    /// The transaction ID, to tell retries apart.
    public var xid: UInt32
    public var message: Message
    /// The address the client asked for or holds (option 50, else `ciaddr`).
    public var requested: String?
    /// netd's answer; nil when it answered nothing (a DISCOVER with no address left, a RELEASE).
    public var reply: Message?
    /// The address the reply hands out (OFFER, ACK); never set for a NAK.
    public var address: String?

    public init(sequence: UInt64, at: Date, xid: UInt32, message: Message, requested: String? = nil,
                reply: Message? = nil, address: String? = nil) {
        self.sequence = sequence; self.at = at; self.xid = xid; self.message = message
        self.requested = requested; self.reply = reply; self.address = address
    }
}

/// The recent exchanges of one client, by the MAC in its DHCP messages (`chaddr`).
public struct DHCPClientHistory: Codable, Sendable, Hashable, Identifiable {
    public var mac: String
    /// Oldest first.
    public var exchanges: [DHCPExchange]

    public var id: String { mac }

    public init(mac: String, exchanges: [DHCPExchange]) { self.mac = mac; self.exchanges = exchanges }
}

/// The responder's recent exchanges, bounded: `perClient` for each of at most `maxClients`
/// MACs. A full client loses its oldest exchange; a new client past the limit pushes out the
/// one heard from least recently. Lives in memory for one run of the helper.
public struct DHCPHistory: Sendable {
    public static let maxClients = 32
    public static let perClient = 8

    private var clients: [String: [DHCPExchange]] = [:]
    private var sequence: UInt64 = 0

    public init() {}

    public mutating func record(mac: String, at: Date, xid: UInt32, message: DHCPExchange.Message,
                                requested: String?, reply: DHCPExchange.Message?, address: String?) {
        sequence += 1
        if clients[mac] == nil, clients.count >= Self.maxClients,
           let stalest = clients.min(by: { ($0.value.last?.sequence ?? 0) < ($1.value.last?.sequence ?? 0) })?.key {
            clients[stalest] = nil
        }
        var exchanges = clients[mac, default: []]
        exchanges.append(DHCPExchange(sequence: sequence, at: at, xid: xid, message: message,
                                      requested: requested, reply: reply, address: address))
        clients[mac] = Array(exchanges.suffix(Self.perClient))
    }

    /// The clients, the one heard from most recently first.
    public var snapshot: [DHCPClientHistory] {
        clients.map { DHCPClientHistory(mac: $0.key, exchanges: $0.value) }
            .sorted { ($0.exchanges.last?.sequence ?? 0) > ($1.exchanges.last?.sequence ?? 0) }
    }
}
