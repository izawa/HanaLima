import Foundation
import Testing
@testable import NetworkKit

@Suite struct GuestOnlyDHCPTests {
    private static let subnet = IPv4Subnet(cidr: "192.168.233.0/29")!
    private static let serverIP = IPv4("192.168.233.1")!
    private static let serverMAC: [UInt8] = [2, 0, 0, 0, 0, 1]
    private static let first: [UInt8] = [0x52, 0x55, 0x55, 1, 2, 3]
    private static let second: [UInt8] = [0x52, 0x55, 0x55, 1, 2, 4]
    private static let third: [UInt8] = [0x52, 0x55, 0x55, 1, 2, 5]
    private static let reserved: [UInt8] = [0x52, 0x55, 0x55, 0xa, 0xb, 0xc]
    private static let fixedIP: [UInt8] = [192, 168, 233, 6]
    private static let bootp = 42

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_762_192_000)
        func read() -> Date { lock.lock(); defer { lock.unlock() }; return value }
        func advance(_ seconds: TimeInterval) { lock.lock(); defer { lock.unlock() }; value += seconds }
    }

    private func server(clock: Clock = Clock()) -> GuestOnlyDHCP {
        GuestOnlyDHCP(subnet: Self.subnet, serverIP: Self.serverIP, serverMAC: Self.serverMAC,
                      reservations: [.init(mac: "52:55:55:A:B:C", ip: "192.168.233.6")],
                      leaseTime: 80, now: { clock.read() })
    }

    private func handle(_ server: GuestOnlyDHCP, _ frame: [UInt8], port: Int = 0) -> [UInt8]? {
        if case .reply(let reply) = outcome(server, frame, port: port) { reply } else { nil }
    }

    private func outcome(_ server: GuestOnlyDHCP, _ frame: [UInt8], port: Int = 0, isForeign: Bool = false) -> GuestOnlyDHCP.Outcome {
        frame.withUnsafeBytes { server.handle($0, from: port, isForeign: isForeign) }
    }

    /// Options stay explicit so malformed packets can be built without sockets.
    private static func request(_ type: UInt8, mac: [UInt8] = first, requested: [UInt8]? = nil,
                                ciaddr: [UInt8] = [0, 0, 0, 0], broadcast: Bool = false,
                                hostname: String? = nil, extra: [UInt8] = []) -> [UInt8] {
        var body = [UInt8](repeating: 0, count: 236)
        body[0] = 1; body[1] = 1; body[2] = 6
        body.replaceSubrange(4..<8, with: [0x12, 0x34, 0x56, 0x78])
        body[10] = broadcast ? 0x80 : 0
        body.replaceSubrange(12..<16, with: ciaddr)
        body.replaceSubrange(28..<34, with: mac)
        body += [99, 130, 83, 99, 53, 1, type]
        if let requested { body += [50, 4] + requested }
        if let hostname { body += [12, UInt8(hostname.utf8.count)] + Array(hostname.utf8) }
        body += extra + [255]
        let udpLength = body.count + 8
        let total = udpLength + 20
        let ip: [UInt8] = [0x45, 0, UInt8(total >> 8), UInt8(total & 255), 0, 0, 0, 0, 64, 17, 0, 0,
                           0, 0, 0, 0, 255, 255, 255, 255]
        return [UInt8](repeating: 255, count: 6) + mac + [8, 0] + ip
            + [0, 68, 0, 67, UInt8(udpLength >> 8), UInt8(udpLength & 255), 0, 0] + body
    }

    private static func yiaddr(_ frame: [UInt8]) -> [UInt8] { Array(frame[(bootp + 16)..<(bootp + 20)]) }

    private static func options(_ frame: [UInt8]) -> [UInt8: [UInt8]] {
        var result: [UInt8: [UInt8]] = [:]
        var i = bootp + 240
        while i < frame.count {
            let code = frame[i]
            if code == 255 { break }
            if code == 0 { i += 1; continue }
            guard i + 1 < frame.count else { break }
            let count = Int(frame[i + 1])
            guard i + 2 + count <= frame.count else { break }
            result[code] = Array(frame[(i + 2)..<(i + 2 + count)])
            i += 2 + count
        }
        return result
    }

    @Test func offerRequestAndWireFormat() throws {
        let server = server()
        #expect(server.leases.isEmpty)
        let discover = Self.request(1, hostname: "lima-foo", extra: [61, 3, 1, 9, 9])
        let offer = try #require(handle(server, discover))
        let ip = Self.yiaddr(offer)
        #expect(ip == [192, 168, 233, 2])
        #expect(Self.options(offer)[53] == [2])
        #expect(Array(offer[0..<6]) == Self.first)
        #expect(Array(offer[6..<12]) == Self.serverMAC)
        #expect(Array(offer[26..<30]) == [192, 168, 233, 1])
        #expect(Array(offer[30..<34]) == ip)
        #expect(Array(offer[34..<38]) == [0, 67, 0, 68])
        #expect(Array(offer[40..<42]) == [0, 0])
        #expect(offer[42] == 2 && offer[43] == 1 && offer[44] == 6)
        #expect(Array(offer[46..<50]) == Array(discover[46..<50]))
        #expect(Array(offer[52..<58]) == Array(discover[52..<58]))
        #expect(Array(offer[62..<66]) == [192, 168, 233, 1])
        #expect(Array(offer[70..<86]) == Array(discover[70..<86]))
        #expect(Array(offer[278..<282]) == [99, 130, 83, 99])
        #expect(offer.count == 42 + 300)
        #expect(Int(offer[16]) << 8 | Int(offer[17]) == offer.count - 14)
        #expect(Int(offer[38]) << 8 | Int(offer[39]) == offer.count - 34)
        #expect(DHCPClientIDFilter.ipv4HeaderChecksum(offer[14..<34]) == UInt16(offer[24]) << 8 | UInt16(offer[25]))
        let options = Self.options(offer)
        #expect(Set(options.keys) == Set([1, 6, 15, 51, 53, 54, 58, 59]))
        #expect(options[3] == nil, "no router")
        #expect(options[6] == [192, 168, 233, 1], "the server is the DNS")
        #expect(options[15] == Array("hanalima".utf8))
        #expect(options[54] == [192, 168, 233, 1])
        #expect(options[1] == [255, 255, 255, 248])
        #expect(options[51] == [0, 0, 0, 80])
        #expect(options[58] == [0, 0, 0, 40])
        #expect(options[59] == [0, 0, 0, 70])
        let again = try #require(handle(server, Self.request(1)))
        #expect(Self.yiaddr(again) == ip)
        #expect(server.leases.isEmpty, "only offered")
        let ack = try #require(handle(server, Self.request(3, requested: ip, extra: [54, 4, 192, 168, 233, 1])))
        #expect(Self.options(ack)[53] == [5])
        #expect(Self.yiaddr(ack) == ip)
        let renewal = try #require(handle(server, Self.request(3, ciaddr: ip)))
        #expect(Self.yiaddr(renewal) == ip)
        #expect(server.leases.first?.name == "lima-foo")
        let second = try #require(handle(server, Self.request(1, mac: Self.second)))
        #expect(Self.yiaddr(second) != ip)
    }

    @Test func routerIsHandedOutAndNeverLeased() throws {
        let clock = Clock()
        let router = IPv4("192.168.233.2")!
        let server = GuestOnlyDHCP(subnet: Self.subnet, serverIP: Self.serverIP, serverMAC: Self.serverMAC,
                                   reservations: [], router: router, leaseTime: 80, now: { clock.read() })
        let offer = try #require(handle(server, Self.request(1)))
        #expect(Self.yiaddr(offer) == [192, 168, 233, 3], "the router's address is skipped")
        let options = Self.options(offer)
        #expect(options[3] == [192, 168, 233, 2], "the router is the default route")
        #expect(options[6] == [192, 168, 233, 1, 192, 168, 233, 2], "netd first, then the router, for DNS")
        // Asking for the router's address gets a NAK, which carries no route or DNS.
        let nak = try #require(handle(server, Self.request(3, mac: Self.second, requested: [192, 168, 233, 2],
                                                           extra: [54, 4, 192, 168, 233, 1])))
        #expect(Self.options(nak)[53] == [6])
        #expect(Self.options(nak)[3] == nil && Self.options(nak)[6] == nil)
        // The router itself (identified by a reservation) gets its address and the same options.
        let routed = GuestOnlyDHCP(subnet: Self.subnet, serverIP: Self.serverIP, serverMAC: Self.serverMAC,
                                   reservations: [.init(mac: "52:55:55:a:b:c", ip: "192.168.233.2")], router: router,
                                   leaseTime: 80, now: { clock.read() })
        let own = try #require(handle(routed, Self.request(1, mac: Self.reserved)))
        #expect(Self.yiaddr(own) == [192, 168, 233, 2])
    }

    @Test func reservationsBroadcastAndLeaseFile() throws {
        let clock = Clock()
        let server = server(clock: clock)
        #expect(server.leaseFileText().isEmpty)
        let offer = try #require(handle(server, Self.request(1, mac: Self.reserved, broadcast: true,
                                                           hostname: "lima-reserved", extra: [61, 3, 7, 8, 9])))
        #expect(Self.yiaddr(offer) == Self.fixedIP)
        #expect(Array(offer[0..<6]) == [UInt8](repeating: 255, count: 6))
        #expect(Array(offer[30..<34]) == [255, 255, 255, 255])
        #expect(offer[52] == 0x80)
        let ack = try #require(handle(server, Self.request(3, mac: Self.reserved, requested: Self.fixedIP)))
        #expect(Self.options(ack)[53] == [5])
        let parsed = DHCPLeases.parse(server.leaseFileText())
        #expect(parsed == server.leases)
        #expect(parsed.first?.ip == "192.168.233.6")
        #expect(parsed.first?.name == "lima-reserved")
        #expect(parsed.first?.hwAddress == "1,52:55:55:a:b:c")
        #expect(parsed.first?.expires == clock.read().addingTimeInterval(80))
        #expect(server.leaseFileText().contains("identifier=1,52:55:55:a:b:c"))
    }

    @Test func nakReleaseAndAssignableRequest() throws {
        let server = server()
        let ip: [UInt8] = [192, 168, 233, 2]
        try lease(server, mac: Self.first, name: "a")
        try lease(server, mac: Self.second, name: "b")
        let nak = try #require(handle(server, Self.request(3, requested: [192, 168, 233, 5])))
        #expect(Self.options(nak)[53] == [6])
        #expect(Self.yiaddr(nak) == [0, 0, 0, 0])
        #expect(handle(server, Self.request(7, ciaddr: ip)) == nil)
        #expect(server.leases.map(\.name) == ["b"])
        let next = try #require(handle(server, Self.request(1, mac: Self.third)))
        #expect(Self.yiaddr(next) == ip)
        let fresh = self.server()
        let ack = try #require(handle(fresh, Self.request(3, requested: [192, 168, 233, 4])))
        #expect(Self.options(ack)[53] == [5])
        #expect(Self.yiaddr(ack) == [192, 168, 233, 4])
        let occupied = try #require(handle(fresh, Self.request(3, mac: Self.second, requested: [192, 168, 233, 4])))
        #expect(Self.options(occupied)[53] == [6])
        let reserved = try #require(handle(fresh, Self.request(3, mac: Self.second, requested: Self.fixedIP)))
        #expect(Self.options(reserved)[53] == [6])
    }

    /// A /29 with the range .3–.4: the reservation (.6) stays outside, everyone else gets the range.
    private func ranged(clock: Clock = Clock()) -> GuestOnlyDHCP {
        GuestOnlyDHCP(subnet: Self.subnet, serverIP: Self.serverIP, serverMAC: Self.serverMAC,
                      reservations: [.init(mac: "52:55:55:A:B:C", ip: "192.168.233.6")],
                      pool: IPv4("192.168.233.3")!...IPv4("192.168.233.4")!, leaseTime: 80, now: { clock.read() })
    }

    @Test func leasesOnlyFromTheRange() throws {
        let server = ranged()
        #expect(Self.yiaddr(try #require(handle(server, Self.request(3, requested: [192, 168, 233, 3])))) == [192, 168, 233, 3])
        #expect(Self.yiaddr(try #require(handle(server, Self.request(1, mac: Self.second)))) == [192, 168, 233, 4])
        #expect(handle(server, Self.request(1, mac: Self.third)) == nil, "the range is used up")
        // The reservation is outside the range and still handed out.
        #expect(Self.yiaddr(try #require(handle(server, Self.request(1, mac: Self.reserved)))) == Self.fixedIP)
        // An address outside the range is refused, asked for by option 50 or by ciaddr (a renewal).
        let fresh = ranged()
        for request in [Self.request(3, mac: Self.third, requested: [192, 168, 233, 2]),
                        Self.request(3, mac: Self.third, ciaddr: [192, 168, 233, 5])] {
            #expect(Self.options(try #require(handle(fresh, request)))[53] == [6])
        }
    }

    @Test func restoreDropsLeasesOutsideANewRange() throws {
        let clock = Clock()
        let old = server(clock: clock)
        _ = try #require(handle(old, Self.request(3, requested: [192, 168, 233, 2], hostname: "lima-out")))
        _ = try #require(handle(old, Self.request(3, mac: Self.second, requested: [192, 168, 233, 3], hostname: "lima-in")))
        _ = try #require(handle(old, Self.request(3, mac: Self.reserved, requested: Self.fixedIP)))
        let new = ranged(clock: clock)
        new.restore(DHCPLeases.parse(old.leaseFileText()))
        #expect(new.leases.map(\.ip) == ["192.168.233.3", "192.168.233.6"])
        #expect(!new.leaseFileText().contains("lima-out"))
        // The guest that lost its address is told so, and gets one from the range next.
        #expect(Self.options(try #require(handle(new, Self.request(3, ciaddr: [192, 168, 233, 2]))))[53] == [6])
        #expect(Self.yiaddr(try #require(handle(new, Self.request(1)))) == [192, 168, 233, 4])
    }

    @Test func expiryDeclineAndInform() throws {
        let clock = Clock()
        let server = server(clock: clock)
        let ip: [UInt8] = [192, 168, 233, 2]
        try lease(server, mac: Self.first, name: "a")
        #expect(server.leases.map(\.ip) == ["192.168.233.2"])
        #expect(handle(server, Self.request(4, requested: ip)) == nil)
        #expect(server.leases.isEmpty)
        try lease(server, mac: Self.second, name: "x")
        #expect(server.leases.map(\.ip) == ["192.168.233.3"], "not the declined one")
        clock.advance(79)
        #expect(server.leases.count == 1)
        clock.advance(1)
        #expect(server.leases.isEmpty)
        #expect(server.leaseFileText().isEmpty)
        clock.advance(GuestOnlyDHCP.declineTime)
        let reused = try #require(handle(server, Self.request(1, mac: Self.third)))
        #expect(Self.yiaddr(reused) == ip)
        let inform = try #require(handle(server, Self.request(8, ciaddr: [192, 168, 233, 5])))
        #expect(Self.options(inform)[53] == [5])
        #expect(Self.yiaddr(inform) == [0, 0, 0, 0])
        #expect(Array(inform[30..<34]) == [192, 168, 233, 5])
        #expect(Self.options(inform)[3] == nil && Self.options(inform)[6] == [192, 168, 233, 1])
        #expect(server.leases.isEmpty)
    }

    /// A DNS query from `mac`/`source` to the server (or `to` another address), one question.
    private static func dnsQuery(_ name: String, type: UInt16 = 1, mac: [UInt8] = first, source: [UInt8] = [192, 168, 233, 2],
                                 to destination: [UInt8] = [192, 168, 233, 1], port: UInt16 = 53, id: [UInt8] = [0xab, 0xcd]) -> [UInt8] {
        var message = id + [1, 0, 0, 1, 0, 0, 0, 0, 0, 0]
        for label in name.split(separator: ".") { message += [UInt8(label.utf8.count)] + Array(label.utf8) }
        message += [0, UInt8(type >> 8), UInt8(type & 255), 0, 1]
        let udpLength = message.count + 8
        let total = udpLength + 20
        let ip: [UInt8] = [0x45, 0, UInt8(total >> 8), UInt8(total & 255), 0, 0, 0, 0, 64, 17, 0, 0] + source + destination
        return serverMAC + mac + [8, 0] + ip + [0xc3, 0x50, UInt8(port >> 8), UInt8(port & 255), UInt8(udpLength >> 8), UInt8(udpLength & 255), 0, 0] + message
    }

    /// The A records of a DNS reply, in order (each answer: name pointer, type, class, TTL, length, address).
    private static func aRecords(_ reply: [UInt8], question name: String) -> [[UInt8]] {
        let message = Array(reply[42...])
        let count = Int(message[6]) << 8 | Int(message[7])
        var at = 12 + name.split(separator: ".").reduce(1) { $0 + 1 + $1.utf8.count } + 4
        var out: [[UInt8]] = []
        for _ in 0..<count {
            out.append(Array(message[(at + 12)..<(at + 16)]))
            at += 16
        }
        return out
    }

    /// DISCOVER, then REQUEST for the offered address.
    private func lease(_ server: GuestOnlyDHCP, mac: [UInt8], name: String, port: Int = 0) throws {
        let offer = try #require(handle(server, Self.request(1, mac: mac, hostname: name), port: port))
        _ = try #require(handle(server, Self.request(3, mac: mac, requested: Self.yiaddr(offer), hostname: name), port: port))
    }

    private func addresses(_ server: GuestOnlyDHCP, _ name: String) throws -> [UInt8]? {
        let reply = try #require(handle(server, Self.dnsQuery(name)))
        return reply[42 + 3] & 15 == 5 ? nil : Self.aRecords(reply, question: name).map { $0[3] }
    }

    @Test func aNameAnswersForOneVM() throws {
        let clock = Clock()
        let server = server(clock: clock)
        server.connect(1, process: 100); server.connect(2, process: 200); server.connect(3, process: 100)
        try lease(server, mac: Self.first, name: "lima-db", port: 1)
        try lease(server, mac: Self.second, name: "LIMA-db", port: 2)  // another VM claims it
        #expect(try addresses(server, "lima-db") == [2])
        try lease(server, mac: Self.third, name: "lima-db", port: 3)  // the first VM's other NIC
        #expect(try addresses(server, "lima-db") == [2, 4])
        // Renewing doesn't put the other one first, nor does a restart of the helper.
        try lease(server, mac: Self.second, name: "lima-db", port: 2)
        let again = self.server(clock: clock)
        again.restore(DHCPLeases.parse(server.leaseFileText()))
        #expect(try addresses(server, "lima-db") == [2, 4] && addresses(again, "lima-db") == [2, 4])
        // After the restart, a VM that is there comes before one that isn't, and one NIC of a VM
        // speaks for its other one.
        again.connect(7, process: 200); again.connect(8, process: 100)
        try lease(again, mac: Self.second, name: "lima-db", port: 7)
        #expect(try addresses(again, "lima-db") == [3])
        let gratuitousARP = [UInt8](repeating: 255, count: 6) + Self.first + [8, 6, 0, 1, 8, 0, 6, 4, 0, 1] + Self.first
            + [192, 168, 233, 2] + [UInt8](repeating: 0, count: 6) + [192, 168, 233, 2]
        #expect(outcome(again, gratuitousARP, port: 8) == .other)
        #expect(try addresses(again, "lima-db") == [2, 4])
        // Resumed on another connection, without DHCP; and the same name in other letters.
        again.disconnect(8); again.connect(9, process: 300)
        #expect(try addresses(again, "lima-db") == [3])
        #expect(outcome(again, gratuitousARP, port: 9) == .other)
        #expect(try addresses(again, "lima-db") == [2, 4])
        _ = try #require(handle(again, Self.request(3, requested: [192, 168, 233, 2], hostname: "LIMA-DB"), port: 9))
        #expect(try addresses(again, "lima-db") == [2, 4])
        // Gone, as when it was deleted and made again: the name goes on to who is there.
        server.disconnect(1); server.disconnect(3)
        #expect(try addresses(server, "lima-db") == [3])
    }

    @Test func aVMsFirstNICCountsForItsPlaceInTheOrder() throws {
        let clock = Clock()
        let old = server(clock: clock), new = server(clock: clock)
        old.connect(1, process: 100); old.connect(2, process: 200); old.connect(3, process: 100)
        for (mac, port) in [(Self.first, 1), (Self.second, 2), (Self.third, 3)] { try lease(old, mac: mac, name: "db", port: port) }
        #expect(try addresses(old, "db") == [2, 4])
        new.restore(DHCPLeases.parse(old.leaseFileText()))
        new.connect(1, process: 200); new.connect(2, process: 100)
        try lease(new, mac: Self.second, name: "db", port: 1)
        try lease(new, mac: Self.third, name: "db", port: 2)
        #expect(try addresses(new, "db") == [2, 4])
        // Another VM gets the number of the process that ended.
        old.disconnect(1); old.disconnect(2); old.disconnect(3)
        old.connect(4, process: 100)
        try lease(old, mac: [2, 0, 0, 0, 0, 9], name: "db", port: 4)
        #expect(try addresses(old, "db") == [5])
    }

    @Test func anOfferOutlivesTheLeaseItIsFor() throws {
        let clock = Clock()
        let server = server(clock: clock)
        try lease(server, mac: Self.first, name: "a")
        clock.advance(79)
        #expect(handle(server, Self.request(1)).map(Self.yiaddr) == [192, 168, 233, 2])
        clock.advance(2)
        #expect(handle(server, Self.request(1, mac: Self.second)).map(Self.yiaddr) == [192, 168, 233, 3])
        let ack = try #require(handle(server, Self.request(3, requested: [192, 168, 233, 2])))
        #expect(Self.options(ack)[53] == [5])
    }

    @Test func aNewNameInTheDiscoverAloneCounts() throws {
        let server = server()
        try lease(server, mac: Self.first, name: "old")
        _ = try #require(handle(server, Self.request(1, hostname: "new")))
        #expect(try addresses(server, "old") == [2])
        _ = try #require(handle(server, Self.request(3, requested: [192, 168, 233, 2])))
        #expect(try addresses(server, "new") == [2] && addresses(server, "old") == nil)
    }

    /// Two clients that one VM bridged, each behind another VM after the restart.
    @Test func bridgedClientsPartWithTheirVM() throws {
        let clock = Clock()
        let old = server(clock: clock), new = server(clock: clock)
        old.connect(1, process: 100)
        for mac in [Self.first, Self.second] { try lease(old, mac: mac, name: "sensor", port: 1) }
        #expect(try addresses(old, "sensor") == [2, 3])
        new.restore(DHCPLeases.parse(old.leaseFileText()))
        new.connect(1, process: 100); new.connect(2, process: 200)
        try lease(new, mac: Self.first, name: "sensor", port: 1)
        try lease(new, mac: Self.second, name: "sensor", port: 2)
        #expect(try addresses(new, "sensor") == [2])
    }

    @Test func onlyOneLabelOfAHostNameCounts() throws {
        let server = server()
        try lease(server, mac: Self.first, name: "deb.debian.org")
        #expect(try addresses(server, "deb.debian.org") == nil && addresses(server, "deb") == [2])
        for name in ["wpad", "LocalHost", "-a", "a b", ".x", "x\u{85}ip_address=192.168.233.4", String(repeating: "a", count: 64)] {
            #expect(GuestOnlyDHCP.dnsLabel(name) == "", "\(name)")
        }
        #expect(GuestOnlyDHCP.dnsLabel("ESP_12ab") == "ESP_12ab")
        // As a file of an earlier version may have it.
        let forged = "{\n\tname=x\u{85}ip_address=192.168.233.4\u{2028}hw_address=1,2:0:0:0:0:9\u{2028}}\n\tip_address=192.168.233.3\n\thw_address=1,2:0:0:0:0:8\n\tlease=0xffffffffff\n}\n"
        let leases = DHCPLeases.parse(forged)
        #expect(leases.map(\.ip) == ["192.168.233.3"])
        let clock = Clock(), other = self.server(clock: clock)
        other.restore(leases)
        #expect(other.leases.map(\.name) == [""] && other.leases[0].expires == clock.read().addingTimeInterval(80))
        #expect(DHCPLeases.parse("{\n\tip_address=elsewhere\n}\n").isEmpty)
    }

    @Test func aClientSpeaksOnlyForItself() throws {
        let server = server()
        try lease(server, mac: Self.first, name: "lima-db", port: 1)
        for type: UInt8 in [1, 3, 4, 7, 8] {
            var frame = Self.request(type, requested: [192, 168, 233, 2], hostname: "lima-x")
            #expect(outcome(server, frame, port: 2, isForeign: true) == .ignored)
            frame.replaceSubrange(6..<12, with: Self.second)
            #expect(outcome(server, frame, port: 2) == .ignored)
        }
        #expect(try addresses(server, "lima-db") == [2])
        // INFORM doesn't rename.
        _ = try #require(handle(server, Self.request(8, hostname: "lima-x")))
        #expect(try addresses(server, "lima-db") == [2])
    }

    @Test func offersEndAndOnePortCannotTakeAll() throws {
        let clock = Clock()
        let small = server(clock: clock)
        for i in 1...4 { _ = try #require(handle(small, Self.request(1, mac: [2, 0, 0, 0, 1, UInt8(i)]), port: 1)) }
        #expect(outcome(small, Self.request(1, mac: Self.second), port: 2) == .ignored, "taken; no other VM may answer")
        #expect(small.leases.isEmpty && small.leaseFileText().isEmpty)
        clock.advance(GuestOnlyDHCP.offerTime + 1)
        #expect(handle(small, Self.request(1, mac: Self.second), port: 2) != nil)
        small.disconnect(2)
        #expect(handle(small, Self.request(1, mac: Self.third), port: 3).map(Self.yiaddr) == [192, 168, 233, 2])

        let wide = GuestOnlyDHCP(subnet: IPv4Subnet(cidr: "192.168.233.0/24")!, serverIP: Self.serverIP, serverMAC: Self.serverMAC, reservations: [])
        var got = 0
        for i in 0..<200 {
            let mac: [UInt8] = [2, 0, 0, 0, 2, UInt8(i)]
            guard let offer = handle(wide, Self.request(1, mac: mac), port: 1) else { continue }
            _ = handle(wide, Self.request(3, mac: mac, requested: Self.yiaddr(offer)), port: 1)
            // Declining doesn't make room for more.
            if i % 2 == 0 { _ = handle(wide, Self.request(4, mac: mac, requested: Self.yiaddr(offer)), port: 1) }
            got += 1
        }
        #expect(got == GuestOnlyDHCP.portLimit)
        #expect(handle(wide, Self.request(1, mac: Self.second), port: 2) != nil)
    }

    @Test func aNameWithSeveralLeasesAnswersEveryAddressLowestFirst() throws {
        let clock = Clock()
        let server = server(clock: clock)
        // Two NICs of one VM, both leasing under its name (.2 for `second`, .3 for `first`).
        try lease(server, mac: Self.second, name: "lima-vm")
        try lease(server, mac: Self.first, name: "lima-vm")
        let both = try #require(handle(server, Self.dnsQuery("lima-vm")))
        #expect(Self.aRecords(both, question: "lima-vm") == [[192, 168, 233, 2], [192, 168, 233, 3]])

        // Restored from the lease file, the same answer.
        let restored = self.server(clock: clock)
        restored.restore(DHCPLeases.parse(server.leaseFileText()))
        let again = try #require(handle(restored, Self.dnsQuery("lima-vm")))
        #expect(Self.aRecords(again, question: "lima-vm") == [[192, 168, 233, 2], [192, 168, 233, 3]])

        // One released: one record.
        _ = handle(server, Self.request(7, ciaddr: [192, 168, 233, 3]))
        let one = try #require(handle(server, Self.dnsQuery("lima-vm")))
        #expect(Self.aRecords(one, question: "lima-vm") == [[192, 168, 233, 2]])
    }

    @Test func hugeQueriesAreDropped() throws {
        let clock = Clock()
        let server = server(clock: clock)
        let label = String(repeating: "a", count: 63)
        // A jumbo frame's worth: the reply's length wouldn't fit in 16 bits.
        for labels in [8, 1000, 1023] {
            #expect(handle(server, Self.dnsQuery(Array(repeating: label, count: labels).joined(separator: "."))) == nil)
        }
        #expect(handle(server, Self.dnsQuery(Array(repeating: label, count: 3).joined(separator: "."))) != nil)
        // The question's length counts, not the query's: EDNS padding comes after it.
        var padded = Self.dnsQuery("nobody")
        let padding = 1000, udp = Int(padded[38]) << 8 | Int(padded[39])
        padded += [UInt8](repeating: 0, count: padding)
        (padded[38], padded[39]) = (UInt8((udp + padding) >> 8), UInt8((udp + padding) & 255))
        (padded[16], padded[17]) = (UInt8((udp + padding + 20) >> 8), UInt8((udp + padding + 20) & 255))
        #expect(handle(server, padded) != nil)
    }

    @Test func answersAreCapped() throws {
        let wide = GuestOnlyDHCP(subnet: IPv4Subnet(cidr: "192.168.233.0/24")!, serverIP: Self.serverIP, serverMAC: Self.serverMAC,
                                 reservations: [], leaseTime: 80)
        for i in 0..<(GuestOnlyDHCP.maxAnswers + 3) { try lease(wide, mac: [0x52, 0x55, 0x55, 9, 9, UInt8(i)], name: "lima-many") }
        let reply = try #require(handle(wide, Self.dnsQuery("lima-many")))
        let records = Self.aRecords(reply, question: "lima-many")
        #expect(records == (2..<(2 + GuestOnlyDHCP.maxAnswers)).map { [192, 168, 233, UInt8($0)] }, "the lowest eight, in order")
    }

    @Test func restoresTheLeasesOfTheLastRun() throws {
        let clock = Clock()
        let old = server(clock: clock)
        _ = try #require(handle(old, Self.request(1, hostname: "lima-foo")))
        _ = try #require(handle(old, Self.request(3, requested: [192, 168, 233, 2])))
        let file = old.leaseFileText()

        // A new run of the helper reads the file: the guest's name answers without it asking again.
        let new = server(clock: clock)
        new.restore(DHCPLeases.parse(file))
        #expect(new.leases.map(\.ip) == ["192.168.233.2"])
        #expect(try #require(handle(new, Self.dnsQuery("lima-foo")))[42 + 3] == 0)
        // The address stays the guest's: another MAC is offered a different one.
        let offer = try #require(handle(new, Self.request(1, mac: Self.second)))
        #expect(Self.yiaddr(offer) != [192, 168, 233, 2])

        // What this network wouldn't grant is skipped.
        let lease = { (ip: String, mac: String, expires: TimeInterval) in
            DHCPLease(name: "x", ip: ip, hwAddress: "1,\(mac)", expires: clock.read().addingTimeInterval(expires))
        }
        let other = server(clock: clock)
        other.restore([
            lease("192.168.233.3", "52:55:55:1:2:3", -1),  // expired
            lease("10.0.0.3", "52:55:55:1:2:3", 60),  // outside the subnet
            lease("192.168.233.1", "52:55:55:1:2:3", 60),  // the server
            lease("192.168.233.6", "52:55:55:1:2:4", 60),  // someone else's reservation
            lease("192.168.233.4", "52:55:55:a:b:c", 60),  // not the MAC's reservation
        ])
        #expect(other.leases.isEmpty)
    }

    @Test func dnsAnswersLeasedNamesOnly() throws {
        let server = server()
        _ = try #require(handle(server, Self.request(1, hostname: "lima-foo")))
        _ = try #require(handle(server, Self.request(3, requested: [192, 168, 233, 2])))
        let reply = try #require(handle(server, Self.dnsQuery("lima-foo")))
        // Ethernet and IP back to the asker, from the server; UDP 53 → 50000.
        #expect(Array(reply[0..<6]) == Self.first && Array(reply[6..<12]) == Self.serverMAC)
        #expect(Array(reply[26..<30]) == [192, 168, 233, 1] && Array(reply[30..<34]) == [192, 168, 233, 2])
        #expect(Array(reply[34..<38]) == [0, 53, 0xc3, 0x50])
        #expect(DHCPClientIDFilter.ipv4HeaderChecksum(reply[14..<34]) == UInt16(reply[24]) << 8 | UInt16(reply[25]))
        let message = Array(reply[42...])
        #expect(Array(message[0..<2]) == [0xab, 0xcd])
        #expect(message[2] == 0x85 && message[3] == 0, "QR, AA, RD; NOERROR")
        #expect(Array(message[4..<12]) == [0, 1, 0, 1, 0, 0, 0, 0])
        let question: [UInt8] = [8] + Array("lima-foo".utf8) + [0, 0, 1, 0, 1]
        #expect(Array(message[12..<(12 + question.count)]) == question)
        #expect(Array(message[(12 + question.count)...]) == [0xc0, 12, 0, 1, 0, 1, 0, 0, 0, 30, 0, 4, 192, 168, 233, 2])
        // Case, a trailing dot and the search domain are accepted; AAAA has no answer; unknown names are REFUSED.
        #expect(try #require(handle(server, Self.dnsQuery("LIMA-FOO.hanalima.")))[42 + 3] == 0)
        let aaaa = try #require(handle(server, Self.dnsQuery("lima-foo", type: 28)))
        #expect(aaaa[42 + 3] == 0 && aaaa[42 + 7] == 0, "NOERROR, no answers")
        let refused = try #require(handle(server, Self.dnsQuery("example.com")))
        #expect(refused[42 + 2] == 0x81 && refused[42 + 3] == 5, "REFUSED keeps a resolver moving to its next server")
        #expect(refused[42 + 7] == 0)
        #expect(handle(server, Self.dnsQuery("lima-foo", to: [192, 168, 233, 3])) == nil, "not for the server: switched")
        #expect(handle(server, Self.dnsQuery("lima-foo", port: 5353)) == nil)
        #expect(handle(server, Array(Self.dnsQuery("lima-foo").prefix(50))) == nil, "truncated")
        // A released name is gone.
        _ = handle(server, Self.request(7, ciaddr: [192, 168, 233, 2]))
        #expect(try #require(handle(server, Self.dnsQuery("lima-foo")))[42 + 3] == 5)
    }

    @Test func dnsAliasesFollowTheirMACsLease() throws {
        let clock = Clock()
        let server = GuestOnlyDHCP(subnet: Self.subnet, serverIP: Self.serverIP, serverMAC: Self.serverMAC, reservations: [],
                                   aliases: ["api.example.test": "52:55:55:01:02:03", "lima-bar": "52:55:55:01:02:04"],
                                   leaseTime: 80, now: { clock.read() })
        let rcode = { (reply: [UInt8]) in reply[42 + 3] & 15 }

        // No lease yet: the name is netd's, with no address (not REFUSED, which would send the
        // client on to a server that may know the name), authoritative.
        let none = try #require(handle(server, Self.dnsQuery("api.example.test")))
        #expect(none[42 + 2] == 0x85 && rcode(none) == 0 && none[42 + 7] == 0)

        // The MAC leases: its address, under the name as asked, with `.hanalima` and in any case.
        try lease(server, mac: Self.first, name: "mock")
        for name in ["api.example.test", "API.Example.Test.", "api.example.test.hanalima"] {
            let reply = try #require(handle(server, Self.dnsQuery(name)))
            #expect(rcode(reply) == 0 && Self.aRecords(reply, question: name) == [[192, 168, 233, 2]], "\(name)")
        }
        // The search domain comes off once: twice is another name.
        #expect(rcode(try #require(handle(server, Self.dnsQuery("api.example.test.hanalima.hanalima")))) == 5)
        let aaaa = try #require(handle(server, Self.dnsQuery("api.example.test", type: 28)))
        #expect(rcode(aaaa) == 0 && aaaa[42 + 7] == 0)
        // An alias wins over a hostname a client sent: `lima-bar` follows its MAC, not whoever names itself so.
        try lease(server, mac: Self.third, name: "lima-bar")
        let bar = try #require(handle(server, Self.dnsQuery("lima-bar")))
        #expect(rcode(bar) == 0 && bar[42 + 7] == 0)
        // The leased name of the aliased MAC still answers too; other names are still REFUSED.
        #expect(Self.aRecords(try #require(handle(server, Self.dnsQuery("mock"))), question: "mock") == [[192, 168, 233, 2]])
        #expect(rcode(try #require(handle(server, Self.dnsQuery("www.example.test")))) == 5)

        // Retargeted: the other MAC's address from the next query.
        server.setAliases(["api.example.test": "52:55:55:01:02:05"])
        #expect(Self.aRecords(try #require(handle(server, Self.dnsQuery("api.example.test"))), question: "api.example.test") == [[192, 168, 233, 3]])
        #expect(Self.aRecords(try #require(handle(server, Self.dnsQuery("lima-bar"))), question: "lima-bar") == [[192, 168, 233, 3]],
                "no longer an alias: the leased name again")
        // The lease expires: no address again.
        clock.advance(81)
        let expired = try #require(handle(server, Self.dnsQuery("api.example.test")))
        #expect(rcode(expired) == 0 && expired[42 + 7] == 0)
    }

    /// A VM whose clock is slow (docs/36) renews long after the lease has run out here.
    @Test func aConnectedVMKeepsItsLeaseButNotTheClientsBehindIt() throws {
        let clock = Clock()
        let server = server(clock: clock)
        server.connect(1, process: 100)
        server.connect(2, process: 200)
        let behind: [UInt8] = [0x02, 0, 0, 0, 0, 9]
        try lease(server, mac: Self.first, name: "slow", port: 1)
        try lease(server, mac: behind, name: "phone", port: 1)
        try lease(server, mac: Self.second, name: "gone", port: 2)
        server.disconnect(2)
        let written = server.stateVersion
        clock.advance(81)
        #expect(server.stateVersion != written, "the helper writes the file again")
        #expect(server.leases.map(\.name) == ["slow"])
        #expect(server.leases.first?.expires == clock.read().addingTimeInterval(80))
        server.disconnect(1)
        clock.advance(81)
        #expect(server.leases.isEmpty)
    }

    private static func arp(target: [UInt8] = [192, 168, 233, 1]) -> [UInt8] {
        [UInt8](repeating: 255, count: 6) + first + [8, 6, 0, 1, 8, 0, 6, 4, 0, 1]
            + first + [192, 168, 233, 2] + [UInt8](repeating: 0, count: 6) + target
    }

    @Test func arpResponder() throws {
        let server = server()
        let out = try #require(handle(server, Self.arp()))
        #expect(Array(out[0..<6]) == Self.first)
        #expect(Array(out[6..<12]) == Self.serverMAC)
        #expect(Array(out[12..<22]) == [8, 6, 0, 1, 8, 0, 6, 4, 0, 2])
        #expect(Array(out[22..<28]) == Self.serverMAC)
        #expect(Array(out[28..<32]) == [192, 168, 233, 1])
        #expect(Array(out[32..<38]) == Self.first)
        #expect(Array(out[38..<42]) == [192, 168, 233, 2])
        #expect(handle(server, out) == nil)
        #expect(handle(server, Self.arp(target: [192, 168, 233, 2])) == nil)
        #expect(server.leases.isEmpty)
    }

    @Test func ignoresOtherTrafficAndMalformedFrames() {
        let server = server()
        #expect(handle(server, [UInt8](repeating: 0, count: 60)) == nil)
        for frame in [Self.request(1), Self.arp()] {
            for length in 0..<frame.count { #expect(handle(server, Array(frame.prefix(length))) == nil) }
        }
        let original = Self.request(1)
        for (offset, value): (Int, UInt8) in [(12, 0x86), (14, 0x44), (14, 0x4f), (23, 6), (20, 0x20),
                                           (21, 1), (35, 67), (37, 68), (38, 0xff), (39, 8), (42, 2),
                                           (43, 2), (44, 7), (278, 0)] {
            var malformed = original
            malformed[offset] = value
            #expect(handle(server, malformed) == nil)
        }
        #expect(handle(server, Self.request(1, extra: [12, 200, 1])) == nil)
        #expect(handle(server, Self.request(1, extra: [50, 1, 1])) == nil)
        #expect(handle(server, Self.request(1, extra: [54, 4, 192, 168, 233, 99])) == nil)
        #expect(handle(server, Self.request(2)) == nil)
        #expect(server.leases.isEmpty)
    }

    @Test func exhaustedAndTinyPools() throws {
        let server = server()
        for byte in UInt8(1)...4 {
            let offer = try #require(handle(server, Self.request(1, mac: [2, 0, 0, 0, 0, byte])))
            #expect(Self.yiaddr(offer).last == byte + 1)
        }
        #expect(handle(server, Self.request(1)) == nil)
        let fixed = try #require(handle(server, Self.request(1, mac: Self.reserved)))
        #expect(Self.yiaddr(fixed) == Self.fixedIP)
        for prefix in [31, 32] {
            let tiny = GuestOnlyDHCP(subnet: IPv4Subnet(containing: Self.serverIP, prefixLength: prefix),
                                     serverIP: Self.serverIP, serverMAC: Self.serverMAC, reservations: [])
            #expect(handle(tiny, Self.request(1)) == nil)
        }
    }

    @Test func concurrentAllocation() {
        let server = server()
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            let mac: [UInt8] = [2, 0, 0, 0, 0, UInt8(index)]
            if let offer = handle(server, Self.request(1, mac: mac)) { _ = handle(server, Self.request(3, mac: mac, requested: Self.yiaddr(offer))) }
            _ = server.leases
            _ = server.leaseFileText()
        }
        #expect(server.leases.count == 4)
        #expect(Set(server.leases.map(\.ip)).count == 4)
    }

    // MARK: History (docs/17)

    @Test func historyTellsAnOfferFromAnAck() throws {
        let clock = Clock()
        let server = server(clock: clock)
        _ = try #require(handle(server, Self.request(1)))
        #expect(server.leases.isEmpty)
        var first = try #require(server.history.first)
        #expect(first.mac == "52:55:55:01:02:03")
        #expect(first.exchanges.map(\.message) == [.discover] && first.exchanges[0].reply == .offer)
        #expect(first.exchanges[0].address == "192.168.233.2" && first.exchanges[0].xid == 0x1234_5678)
        clock.advance(1)
        _ = try #require(handle(server, Self.request(3, requested: [192, 168, 233, 2])))
        first = try #require(server.history.first)
        #expect(first.exchanges.last == DHCPExchange(sequence: 2, at: clock.read(), xid: 0x1234_5678, message: .request,
                                                    requested: "192.168.233.2", reply: .ack, address: "192.168.233.2"))
    }

    @Test func historyKeepsRefusalsAndSilence() throws {
        let server = server()
        // A NAK names no address, even though one was asked for.
        _ = try #require(handle(server, Self.request(3, requested: [10, 0, 0, 9])))
        _ = handle(server, Self.request(7, ciaddr: [192, 168, 233, 2]))
        _ = try #require(handle(server, Self.request(8, ciaddr: [192, 168, 233, 2])))
        let exchanges = try #require(server.history.first?.exchanges)
        #expect(exchanges.map(\.message) == [.request, .release, .inform])
        #expect(exchanges.map(\.reply) == [.nak, nil, .ack])
        #expect(exchanges[0].requested == "10.0.0.9" && exchanges[0].address == nil)
        // A DISCOVER with no address left is recorded, unanswered.
        for byte in UInt8(10)..<14 { _ = handle(server, Self.request(1, mac: [2, 0, 0, 0, 0, byte])) }
        _ = handle(server, Self.request(1, mac: Self.third))
        let third = try #require(server.history.first)
        #expect(third.mac == "52:55:55:01:02:05" && third.exchanges.map(\.reply) == [nil])
        // A client's ACK means nothing to netd, nor does another server's REQUEST.
        _ = handle(server, Self.request(5, mac: Self.second))
        _ = handle(server, Self.request(3, mac: Self.second, requested: [192, 168, 233, 3], extra: [54, 4, 10, 0, 0, 1]))
        #expect(!server.history.contains { $0.mac == "52:55:55:01:02:04" })
    }

    @Test func historyIsBounded() {
        var history = DHCPHistory()
        let now = Date()
        for i in 0..<(DHCPHistory.perClient + 3) {
            history.record(mac: "a", at: now, xid: UInt32(i), message: .discover, requested: nil, reply: .offer, address: nil)
        }
        #expect(history.snapshot.first?.exchanges.map(\.xid) == Array(3..<UInt32(DHCPHistory.perClient + 3)))
        for i in 1..<DHCPHistory.maxClients {
            history.record(mac: "m\(i)", at: now, xid: 0, message: .discover, requested: nil, reply: nil, address: nil)
        }
        // "a" came first but is heard from again: "m1" is now the stalest and makes room.
        history.record(mac: "a", at: now, xid: 99, message: .request, requested: nil, reply: .ack, address: nil)
        history.record(mac: "new", at: now, xid: 0, message: .discover, requested: nil, reply: nil, address: nil)
        let snapshot = history.snapshot
        #expect(snapshot.count == DHCPHistory.maxClients && !snapshot.contains { $0.mac == "m1" })
        #expect(snapshot.map(\.mac).prefix(2) == ["new", "a"])
    }

    @Test func restoredLeasesBringNoHistory() {
        let server = server()
        server.restore([DHCPLease(name: "x", ip: "192.168.233.3", hwAddress: "1,52:55:55:1:2:3", expires: .distantFuture)])
        #expect(server.leases.count == 1 && server.history.isEmpty)
    }
}
