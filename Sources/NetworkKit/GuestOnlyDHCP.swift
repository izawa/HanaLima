import Foundation

/// DHCP, ARP and a small DNS for a guest-only switch; the host needs no interface on the subnet.
///
/// DHCP hands out a router (option 3) only when the network names one: a VM that routes for
/// the others, which then also comes second in the DNS list. It names the server as the DNS
/// server (option 6) with the search
/// domain `hanalima` (option 15), and the DNS answers only the names the leases know: the
/// hostnames the VMs sent (Lima's `lima-<name>`), bare or under `.hanalima`. Anything else is
/// REFUSED, which resolvers take as "ask the next server" (NXDOMAIN would be final), so a VM
/// that also has Lima's usernet keeps resolving the internet there. The search domain lets
/// systemd-resolved, which won't send single-label names to DNS, find `lima-<name>` too.
/// DNS aliases (`VirtualNetwork.dnsAliases`) come first: such a name answers with the address
/// its MAC leases now, and with no address (never REFUSED) while it leases none, so a client
/// doesn't go on to a server that knows the name elsewhere.
///
/// Guests may be hostile. A client speaks only for the MAC it sends from; a hostname counts as one
/// DNS label; and a name that several clients lease under answers for one VM, the first of them.
public final class GuestOnlyDHCP: @unchecked Sendable {
    private struct Lease {
        var ip: IPv4
        var name = ""
        var expires: Date
        /// Asked for after the offer. Until then only the address counts.
        var isBound = false
        /// The connection it was asked for on; nil when restored.
        var port: Int?
        /// The name in the last DISCOVER: not every client repeats it when it asks.
        var offeredName: String?
        /// Its VM: the same for all of its NICs.
        var holder = 0
        /// The order in which the clients took their names.
        var named = 0
    }

    private let subnet: IPv4Subnet
    private let serverIP: IPv4
    private let serverMAC: [UInt8]
    private let router: IPv4?
    private let reservations: [String: IPv4]
    private let reservedIPs: Set<IPv4>
    /// The addresses for VMs without a reservation; nil: the whole subnet.
    private let pool: ClosedRange<IPv4>?
    private let leaseSeconds: UInt32
    public static let searchDomain = "hanalima"
    static let dnsTTL: UInt32 = 30
    private let now: @Sendable () -> Date
    // Allocation and snapshots share a lock so concurrent relay threads cannot double-allocate.
    private let lock = NSLock()
    private var active: [String: Lease] = [:]
    private var declined: [IPv4: (until: Date, port: Int)] = [:]
    /// The connections there are, with the process at the other end (one for each VM) and the VM's
    /// number. That one is never used again, unlike a process's.
    private var connections: [Int: (process: Int32?, holder: Int)] = [:]
    private var lastHolder = 0
    private var lastNamed = 0
    private var exchanges = DHCPHistory()
    /// DNS alias lookup key (`DNSAlias.key`) to MAC; replaced as a whole by `setAliases`.
    private var aliases: [String: String]
    /// Bumped on every change to the leases (grant, release, decline, expiry), so the caller
    /// knows when the lease file needs rewriting; ARP and ignored frames don't touch it.
    public var stateVersion: Int {
        lock.withLock {
            expire(at: now())
            return changes
        }
    }
    private var changes = 0

    static let offerTime: TimeInterval = 60
    static let declineTime: TimeInterval = 600
    /// Addresses that the clients behind one connection may take without a reservation, so that no
    /// VM takes them all. A VM may bridge many clients (an access point, a USB Ethernet adapter).
    static let portLimit = 64

    public init(subnet: IPv4Subnet, serverIP: IPv4, serverMAC: [UInt8], reservations: [DHCPReservation],
                router: IPv4? = nil, pool: ClosedRange<IPv4>? = nil, aliases: [String: String] = [:],
                leaseTime: TimeInterval = 86400, now: @escaping @Sendable () -> Date = { Date() }) {
        self.subnet = subnet
        self.aliases = aliases
        self.pool = pool
        self.serverIP = serverIP
        self.router = router
        self.serverMAC = Array((serverMAC + [UInt8](repeating: 0, count: 6)).prefix(6))
        self.now = now
        leaseSeconds = leaseTime.isFinite ? UInt32(max(1, min(Double(UInt32.max), leaseTime))) : 86400
        var fixed: [String: IPv4] = [:]
        for reservation in reservations {
            if let mac = DHCPReservation.normalizedMAC(reservation.mac), let ip = IPv4(reservation.ip) {
                fixed[mac] = ip
            }
        }
        self.reservations = fixed
        // The router's address is never leased to another VM, reservation or not.
        reservedIPs = Set(reservations.compactMap { IPv4($0.ip) } + [router].compactMap { $0 })
    }

    /// A VM's NIC connected. `process` is the one at the other end, which a VM's NICs share.
    public func connect(_ port: Int, process: Int32?) {
        lock.withLock {
            let sibling = connections.values.first { process != nil && $0.process == process }
            connections[port] = (process, sibling?.holder ?? newHolder())
        }
    }

    private func newHolder() -> Int {
        lastHolder += 1
        return lastHolder
    }

    public func disconnect(_ port: Int) {
        lock.withLock {
            connections[port] = nil
            active = active.filter { $0.value.isBound || $0.value.port != port }
        }
    }

    public enum Outcome: Equatable, Sendable {
        /// For the VM that sent the frame.
        case reply([UInt8])
        /// Meant for a DHCP server, and this one has no answer: no other VM may give one.
        case ignored
        /// To be switched like any other.
        case other
    }

    /// `port`: the connection it came from. `isForeign`: its source is another VM's own MAC.
    public func handle(_ frame: UnsafeRawBufferPointer, from port: Int = 0, isForeign: Bool = false) -> Outcome {
        guard frame.count >= 14 else { return .other }
        let bytes = Array(frame)
        if Self.word(bytes, 12) == 0x0806 {
            if !isForeign { lock.withLock { claim(Self.text(bytes[6..<12]), port: port) } }
            return arpReply(bytes).map(Outcome.reply) ?? .other
        }
        guard Self.word(bytes, 12) == 0x0800, bytes.count >= 34,
              bytes[14] >> 4 == 4, bytes[23] == 17,
              bytes[20] & 0x3f == 0, bytes[21] == 0 else { return .other }
        let headerLength = Int(bytes[14] & 15) * 4
        let total = Int(Self.word(bytes, 16))
        guard headerLength >= 20, total >= headerLength + 8,
              total <= bytes.count - 14 else { return .other }
        let udp = 14 + headerLength
        let length = Int(Self.word(bytes, udp + 4))
        guard length >= 8, length <= total - headerLength else { return .other }
        if Self.word(bytes, udp + 2) == 53 {
            guard Self.address(bytes, 30) == serverIP.value else { return .other }
            return dnsReply(bytes, udp: udp, length: length).map(Outcome.reply) ?? .other
        }
        guard Self.word(bytes, udp) == 68, Self.word(bytes, udp + 2) == 67 else { return .other }
        guard !isForeign, length >= 248 else { return .ignored }
        let bootp = Array(bytes[(udp + 8)..<(udp + length)])
        guard Array(bootp[28..<34]) == Array(bytes[6..<12]) else { return .ignored }
        return dhcpReply(bootp, port: port).map(Outcome.reply) ?? .ignored
    }

    private func dhcpReply(_ bootp: [UInt8], port: Int) -> [UInt8]? {
        guard bootp[0] == 1, bootp[1] == 1, bootp[2] == 6,
              Array(bootp[236..<240]) == [99, 130, 83, 99] else { return nil }
        var options: [UInt8: [UInt8]] = [:]
        var i = 240
        var ended = false
        while i < bootp.count {
            let code = bootp[i]
            if code == 255 { ended = true; break }
            if code == 0 { i += 1; continue }
            guard i + 1 < bootp.count else { return nil }
            let count = Int(bootp[i + 1])
            guard count <= bootp.count - i - 2 else { return nil }
            options[code] = Array(bootp[(i + 2)..<(i + 2 + count)])
            i += 2 + count
        }
        guard ended, let type = options[53], type.count == 1,
              options[50].map({ $0.count == 4 }) ?? true,
              options[54].map({ $0 == Self.octets(serverIP.value) }) ?? true else { return nil }
        let macBytes = Array(bootp[28..<34])
        let mac = Self.text(macBytes)
        let ciaddr = IPv4(Self.address(bootp, 12))
        let requested = options[50].map { IPv4(Self.address($0, 0)) } ?? (ciaddr.value == 0 ? nil : ciaddr)
        let hostname = options[12].map { Self.dnsLabel(String(decoding: $0, as: UTF8.self)) }
        let time = now()
        lock.lock()
        defer { lock.unlock() }
        expire(at: time)
        let (replyType, address) = decide(type[0], mac: mac, requested: requested, hostname: hostname, port: port, at: time)
        if let message = DHCPExchange.Message(code: type[0]), message.isFromClient {
            let xid = bootp[4..<8].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            exchanges.record(mac: mac, at: time, xid: xid, message: message, requested: requested?.description,
                             reply: replyType.flatMap(DHCPExchange.Message.init(code:)), address: address?.description)
        }
        return replyType.map { reply(bootp, type: $0, address: address) }
    }

    /// What to answer a client's message of `type` (option 53): the reply's type and address,
    /// or nil for none. Updates the leases. Called with `lock` held.
    private func decide(_ type: UInt8, mac: String, requested: IPv4?, hostname: String?, port: Int, at time: Date) -> (UInt8?, IPv4?) {
        switch type {
        case 1:
            guard let candidate = assigned(to: mac, requested: nil, port: port) else { return (nil, nil) }
            // A client that has a lease keeps it as it is until it asks for it, at least so long.
            if let lease = active[mac], lease.isBound {
                active[mac]?.expires = max(lease.expires, time.addingTimeInterval(Self.offerTime))
            } else {
                active[mac] = Lease(ip: candidate, expires: time.addingTimeInterval(Self.offerTime), port: port, offeredName: active[mac]?.offeredName)
            }
            if let hostname { active[mac]?.offeredName = hostname }
            return (2, candidate)
        case 3:
            claim(mac, port: port)
            let candidate = assigned(to: mac, requested: requested, port: port)
            guard let candidate, requested == candidate else { return (6, nil) }
            var lease = active[mac] ?? Lease(ip: candidate, expires: time)
            if let hostname = hostname ?? lease.offeredName {
                if hostname.lowercased() != lease.name.lowercased() { lease.named = 0 }
                (lease.name, lease.offeredName) = (hostname, nil)
            }
            if lease.named == 0 {
                lastNamed += 1
                lease.named = lastNamed
            }
            (lease.ip, lease.isBound, lease.port) = (candidate, true, port)
            lease.expires = time.addingTimeInterval(Double(leaseSeconds))
            lease.holder = holder(on: port)
            active[mac] = lease
            changes += 1
            return (5, candidate)
        case 4:
            if let requested, active[mac]?.ip == requested {
                // Not a reserved one: nobody else gets it, and its client must be able to come back.
                if reservations[mac] == nil { declined[requested] = (time.addingTimeInterval(Self.declineTime), port) }
                active.removeValue(forKey: mac)
                changes += 1
            }
        case 7:
            if reservations[mac] == nil, let requested, active[mac]?.ip == requested {
                active.removeValue(forKey: mac)
                changes += 1
            }
        case 8: return (5, nil)
        default: break
        }
        return (nil, nil)
    }

    private static func text(_ mac: some Sequence<UInt8>) -> String {
        mac.map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    private func isConnected(_ lease: Lease) -> Bool { lease.port.map { connections[$0] != nil } ?? false }

    private func holder(on port: Int) -> Int { connections[port]?.holder ?? -1 - port }

    /// The client of a restored lease, or of a connection that ended, was heard on `port`: it is
    /// there now, and so are those of its VM that weren't heard elsewhere yet.
    private func claim(_ mac: String, port: Int) {
        guard let lease = active[mac], lease.isBound, !isConnected(lease) else { return }
        active[mac]?.port = port
        let holder = holder(on: port)
        for (other, value) in active where value.holder == lease.holder && (other == mac || !isConnected(value)) {
            active[other]?.holder = holder
        }
        changes += 1
    }

    /// The first label of a hostname, if DNS may answer it; else "". Not those that clients look up
    /// by themselves and trust.
    static func dnsLabel(_ hostname: String) -> String {
        let label = String(hostname.prefix { $0 != "." })
        guard label.wholeMatch(of: /[A-Za-z0-9_](?:[A-Za-z0-9_-]{0,61}[A-Za-z0-9_])?/) != nil,
              !["localhost", "wpad", "isatap"].contains(label.lowercased()) else { return "" }
        return label
    }

    /// The recent exchanges per client, most recent first (docs/17). Not restored with the leases.
    public var history: [DHCPClientHistory] {
        lock.lock()
        defer { lock.unlock() }
        return exchanges.snapshot
    }

    /// Takes back the leases a previous run of the helper wrote (its lease file), so the VMs
    /// that still hold them keep their names in DNS and their addresses: a guest resumed from
    /// hibernation, or one that outlived a helper update, doesn't ask again until it renews.
    /// Skips what this network would no longer grant: expired, another address than the MAC's
    /// reservation, one it wouldn't lease to a VM without one (`dynamic`), taken.
    public func restore(_ leases: [DHCPLease]) {
        let time = now()
        lock.lock()
        defer { lock.unlock() }
        var holders: [String: Int] = [:]  // numbered anew: the connections' own start over
        for lease in leases {
            guard let expires = lease.expires, expires > time, let ip = IPv4(lease.ip),
                  let mac = DHCPLeases.mac(of: lease),
                  subnet.contains(ip), ip > subnet.network, ip < subnet.broadcast, ip != serverIP,
                  reservations[mac].map({ $0 == ip }) ?? dynamic(ip),
                  active[mac] == nil, !active.values.contains(where: { $0.ip == ip }) else { continue }
            lastNamed += 1
            let holder = lease.holder.flatMap { holders[$0] } ?? newHolder()
            if let old = lease.holder { holders[old] = holder }
            active[mac] = Lease(ip: ip, name: Self.dnsLabel(lease.name), expires: min(expires, time.addingTimeInterval(Double(leaseSeconds))),
                                isBound: true, holder: holder, named: lastNamed)
            changes += 1
        }
    }

    /// Reservations appear only after their VM has asked for an address.
    public var leases: [DHCPLease] {
        let time = now()
        lock.lock()
        defer { lock.unlock() }
        expire(at: time)
        return active.filter(\.value.isBound).sorted { $0.value.ip < $1.value.ip }.map(Self.lease)
    }

    private static func lease(_ mac: String, _ lease: Lease) -> DHCPLease {
        let hardware = "1," + mac.split(separator: ":").map { String(UInt8($0, radix: 16)!, radix: 16) }.joined(separator: ":")
        return DHCPLease(name: lease.name, ip: lease.ip.description, hwAddress: hardware, expires: lease.expires, holder: String(lease.holder))
    }

    /// Matches bootpd's lease format so the app can use its existing parser. In the order in which
    /// the clients took their names, which `restore` keeps.
    public func leaseFileText() -> String {
        let time = now()
        let leases = lock.withLock {
            expire(at: time)
            return active.filter(\.value.isBound).sorted { ($0.value.named, $0.value.ip) < ($1.value.named, $1.value.ip) }.map(Self.lease)
        }
        return leases.map { lease in
            let seconds = UInt64(max(0, min(Double(Int64.max / 2), lease.expires!.timeIntervalSince1970)))
            return "{\n\tname=\(lease.name)\n\tip_address=\(lease.ip)\n\thw_address=\(lease.hwAddress)\n\tidentifier=\(lease.hwAddress)\n\tlease=0x\(String(seconds, radix: 16))\n" + (lease.holder.map { "\tholder=\($0)\n" } ?? "") + "}\n"
        }.joined()
    }

    private func expire(at time: Date) {
        // A VM with a slow clock asks again long after the time is up here: while it is connected,
        // its own address stays. Not those of the clients behind it, which may have left (a NIC
        // with a MAC set by hand counts as one).
        for (mac, lease) in active where lease.isBound && lease.expires <= time && isConnected(lease) && Self.isOwnAddress(mac) {
            active[mac]?.expires = time.addingTimeInterval(Double(leaseSeconds))
            changes += 1
        }
        // An offer that ran out was in no file.
        if active.values.contains(where: { $0.isBound && $0.expires <= time }) { changes += 1 }
        active = active.filter { $0.value.expires > time }
        declined = declined.filter { $0.value.until > time }
    }

    /// Whether it has the prefix that Lima gives the NICs of its VMs.
    private static func isOwnAddress(_ mac: String) -> Bool { mac.hasPrefix("52:55:55:") }

    private func assigned(to mac: String, requested: IPv4?, port: Int) -> IPv4? {
        if let fixed = reservations[mac] { return fixed }
        if let lease = active[mac] { return lease.ip }
        guard active.count(where: { $0.value.port == port && reservations[$0.key] == nil })
                + declined.values.count(where: { $0.port == port }) < Self.portLimit else { return nil }
        let occupied = Set(active.values.map(\.ip)).union(declined.keys)
        func available(_ ip: IPv4) -> Bool { dynamic(ip) && !occupied.contains(ip) }
        if let requested { return available(requested) ? requested : nil }
        // Use a wide counter so even /0 and /32 cannot overflow at the endpoints.
        var value = pool.map { UInt64($0.lowerBound.value) } ?? UInt64(subnet.network.value) + 1
        let end = pool.map { UInt64($0.upperBound.value) + 1 } ?? UInt64(subnet.broadcast.value)
        while value < end {
            let ip = IPv4(UInt32(value))
            if available(ip) { return ip }
            value += 1
        }
        return nil
    }

    /// An address this server may lease to a VM without a reservation: a host of the subnet in
    /// the pool, not the server's, the router's or a reserved one.
    private func dynamic(_ ip: IPv4) -> Bool {
        subnet.contains(ip) && ip > subnet.network && ip < subnet.broadcast && ip != serverIP
            && !reservedIPs.contains(ip) && pool.map { $0.contains(ip) } != false
    }

    private func reply(_ request: [UInt8], type: UInt8, address: IPv4?) -> [UInt8] {
        // A NAK is always broadcast (RFC 2131 §4.3.2): the client's ciaddr is 0 or stale.
        let broadcast = request[10] & 0x80 != 0 || type == 6
        let mac = Array(request[28..<34])
        let destination = broadcast ? UInt32.max : (address?.value ?? Self.address(request, 12))
        var bootp = [UInt8](repeating: 0, count: 236)
        bootp[0] = 2; bootp[1] = 1; bootp[2] = 6
        bootp.replaceSubrange(4..<8, with: request[4..<8])
        bootp.replaceSubrange(10..<16, with: request[10..<16])
        bootp.replaceSubrange(16..<20, with: Self.octets(address?.value ?? 0))
        bootp.replaceSubrange(20..<24, with: Self.octets(serverIP.value))
        bootp.replaceSubrange(28..<44, with: request[28..<44])
        bootp += [99, 130, 83, 99, 53, 1, type]
        for (code, value): (UInt8, UInt32) in [(54, serverIP.value), (51, leaseSeconds), (1, subnet.mask.value),
                                             (58, leaseSeconds / 2), (59, UInt32(UInt64(leaseSeconds) * 7 / 8))] {
            bootp += [code, 4] + Self.octets(value)
        }
        if type != 6 {
            if let router {
                bootp += [3, 4] + Self.octets(router.value)
                bootp += [6, 8] + Self.octets(serverIP.value) + Self.octets(router.value)
            } else {
                bootp += [6, 4] + Self.octets(serverIP.value)
            }
            let domain = Array(Self.searchDomain.utf8)
            bootp += [15, UInt8(domain.count)] + domain
        }
        bootp += [255]
        bootp += [UInt8](repeating: 0, count: max(0, 300 - bootp.count))
        let udpLength = UInt16(bootp.count + 8)
        let total = udpLength + 20
        var ip: [UInt8] = [0x45, 0, UInt8(total >> 8), UInt8(total & 255), 0, 0, 0, 0, 64, 17, 0, 0]
        ip += Self.octets(serverIP.value) + Self.octets(destination)
        let checksum = DHCPClientIDFilter.ipv4HeaderChecksum(ip[...])
        ip[10] = UInt8(checksum >> 8); ip[11] = UInt8(checksum & 255)
        return (broadcast ? [UInt8](repeating: 255, count: 6) : mac) + serverMAC + [8, 0] + ip
            + [0, 67, 0, 68, UInt8(udpLength >> 8), UInt8(udpLength & 255), 0, 0] + bootp
    }

    // MARK: - DNS

    /// At most this many A records answer one name (a guest could lease many MACs under it).
    static let maxAnswers = 8

    /// Replaces the DNS aliases (lookup key to MAC) for the queries from now on.
    public func setAliases(_ table: [String: String]) {
        lock.withLock { aliases = table }
    }

    /// The addresses a name resolves to, nil if netd doesn't know it. A DNS alias answers with
    /// its MAC's lease, or none. Otherwise a hostname the leases know, bare or under the search
    /// domain: the addresses that one VM leases under that name (one with two NICs on the network
    /// has two), lowest first, so the answer is the same every time.
    private func lookup(_ name: String) -> [IPv4]? {
        // The alias key from the name as asked: `DNSAlias.key` takes the search domain off once.
        let aliasKey = DNSAlias.key(name)
        var host = name.lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasSuffix("." + Self.searchDomain) { host.removeLast(Self.searchDomain.count + 1) }
        guard !host.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        expire(at: now())
        if let aliasKey, let mac = aliases[aliasKey] {
            return active[mac].flatMap { $0.isBound ? [$0.ip] : nil } ?? []
        }
        let named = active.values.filter { $0.isBound && $0.name.lowercased() == host }
        // A lease outlives its VM, and one made anew under the same name has another MAC.
        // A restored one counts once its client was heard.
        let connected = named.filter(isConnected)
        let holders = Set((connected.isEmpty ? named : connected).map(\.holder))
        guard let first = named.filter({ holders.contains($0.holder) }).min(by: { $0.named < $1.named }) else { return nil }
        return Array(named.filter { $0.holder == first.holder }.map(\.ip).sorted().prefix(Self.maxAnswers))
    }

    /// One question, A or AAAA, answered from the aliases and leases; anything else REFUSED. The frame
    /// is addressed to the server's IP and UDP port 53 (checked by the caller).
    private func dnsReply(_ bytes: [UInt8], udp: Int, length: Int) -> [UInt8]? {
        let message = Array(bytes[(udp + 8)..<(udp + length)])
        guard message.count >= 12, message[2] & 0x80 == 0, Self.word(message, 4) == 1 else { return nil }
        // The question: labels, then type and class.
        var labels: [String] = []
        var i = 12
        while true {
            guard i < message.count else { return nil }
            let n = Int(message[i])
            if n == 0 { i += 1; break }
            // 255 is the longest name there is; the reply holds it again.
            guard n < 64, i + 1 + n <= min(message.count, 12 + 254) else { return nil }
            labels.append(String(decoding: message[(i + 1)..<(i + 1 + n)], as: UTF8.self))
            i += 1 + n
        }
        guard i + 4 <= message.count, Self.word(message, i + 2) == 1 else { return nil }
        let qtype = Self.word(message, i)
        let question = Array(message[12..<(i + 4)])
        let name = labels.joined(separator: ".")
        var reply = Array(message[0..<2])
        let rd = message[2] & 1
        var answers: [[UInt8]] = []
        if let addresses = lookup(name) {
            reply += [0x84 | rd, 0]   // QR, AA; rcode NOERROR
            if qtype == 1 {
                answers = addresses.map { [0xc0, 12, 0, 1, 0, 1] + Self.octets(Self.dnsTTL) + [0, 4] + Self.octets($0.value) }
            }
        } else {
            reply += [0x80 | rd, 5]   // QR; rcode REFUSED
        }
        reply += [0, 1, 0, UInt8(answers.count), 0, 0, 0, 0] + question + answers.flatMap { $0 }
        let udpLength = UInt16(reply.count + 8)
        let total = udpLength + 20
        var ip: [UInt8] = [0x45, 0, UInt8(total >> 8), UInt8(total & 255), 0, 0, 0, 0, 64, 17, 0, 0]
        ip += Self.octets(serverIP.value) + Array(bytes[26..<30])
        let checksum = DHCPClientIDFilter.ipv4HeaderChecksum(ip[...])
        ip[10] = UInt8(checksum >> 8); ip[11] = UInt8(checksum & 255)
        return Array(bytes[6..<12]) + serverMAC + [8, 0] + ip
            + [0, 53, bytes[udp], bytes[udp + 1], UInt8(udpLength >> 8), UInt8(udpLength & 255), 0, 0] + reply
    }

    private func arpReply(_ bytes: [UInt8]) -> [UInt8]? {
        guard bytes.count >= 42, Self.word(bytes, 14) == 1, Self.word(bytes, 16) == 0x0800,
              bytes[18] == 6, bytes[19] == 4, Self.word(bytes, 20) == 1,
              Self.address(bytes, 38) == serverIP.value else { return nil }
        let senderMAC = Array(bytes[22..<28])
        var out = senderMAC + serverMAC + [8, 6, 0, 1, 8, 0, 6, 4, 0, 2]
        out += serverMAC + Self.octets(serverIP.value) + senderMAC + bytes[28..<32]
        return out
    }

    private static func word(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }

    private static func address(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(word(bytes, offset)) << 16 | UInt32(word(bytes, offset + 2))
    }

    private static func octets(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 255), UInt8((value >> 8) & 255), UInt8(value & 255)]
    }
}
