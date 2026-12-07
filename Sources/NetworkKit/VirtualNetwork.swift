import Foundation

/// A HanaLima virtual network, served by `hanalima-netd` on top of vmnet.
/// Lima instances attach with `networks: - socket: <socketPath>`.
public struct VirtualNetwork: Codable, Hashable, Sendable, Identifiable {
    public enum Mode: String, Codable, Sendable, CaseIterable, Identifiable {
        /// NAT to the outside world, reachable from the host and other VMs.
        case shared
        /// Host and VMs only, no outside access.
        case host
        /// VMs join the LAN of `bridgedInterface`; addresses come from the LAN's DHCP server.
        /// Uses the legacy vmnet bridged mode, which needs no root when the helper is signed
        /// with com.apple.security.virtualization.
        case bridged
        /// VMs only: a userspace switch inside hanalima-netd, no vmnet and no host interface, so
        /// the Mac is not on the segment. netd's own DHCP hands out addresses, itself as the DNS
        /// and, when `router` is set, that VM as the default route; `gateway` is just the DHCP
        /// server's address.
        case guestOnly
        /// Guest-only, switching only: netd answers no DHCP, DNS or ARP, so whatever is on the
        /// segment (a VM's DHCP server, hardware bridged in through a VM) owns the addressing.
        /// A mode of its own rather than a flag, so a helper of an older build fails to start on
        /// this entry instead of ignoring the flag and answering DHCP on that segment.
        case guestOnlyL2

        public var id: String { rawValue }
    }

    public var id: String { name }

    public var name: String
    public var mode: Mode
    /// Host-side address of the network, e.g. "192.168.200.1". vmnet reserves it for the host
    /// and hands out the rest of the subnet by DHCP. Unused in bridged mode.
    public var gateway: String
    public var prefixLength: Int
    public var comment: String
    /// Fixed addresses handed out by vmnet's DHCP server, keyed by the guest NIC's MAC address.
    /// Unused in bridged mode.
    public var reservations: [DHCPReservation]
    /// Host interface to bridge to in bridged mode, e.g. "en0".
    public var bridgedInterface: String
    /// Guest-only mode: the address of a VM on this network that routes for the others. netd's
    /// DHCP hands it out as the default route (option 3) and as a second DNS server after
    /// itself, and never leases it to anyone else. Empty: no route.
    public var router: String
    /// Guest-only mode: the first and last address netd's DHCP hands to a VM without a
    /// reservation (reservations may lie outside). Both empty: the whole subnet.
    public var dhcpStart: String
    public var dhcpEnd: String

    public init(name: String, mode: Mode = .shared, gateway: String = "192.168.200.1",
                prefixLength: Int = 24, comment: String = "", reservations: [DHCPReservation] = [],
                bridgedInterface: String = "en0", router: String = "", dhcpStart: String = "", dhcpEnd: String = "") {
        self.name = name
        self.mode = mode
        self.gateway = gateway
        self.prefixLength = prefixLength
        self.comment = comment
        self.reservations = reservations
        self.bridgedInterface = bridgedInterface
        self.router = router
        self.dhcpStart = dhcpStart
        self.dhcpEnd = dhcpEnd
    }

    enum CodingKeys: String, CodingKey { case name, mode, gateway, prefixLength, comment, reservations, bridgedInterface, router, dhcpStart, dhcpEnd }

    /// How a guest-only network with a DHCP range is written in `networks.json`: a mode of its
    /// own rather than the range alone, so a helper of an older build fails to start on the
    /// entry instead of ignoring the range and leasing addresses kept for something else.
    static let rangedGuestOnly = "guestOnlyRanged"

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        let wireMode = try c.decode(String.self, forKey: .mode)
        if wireMode == Self.rangedGuestOnly {
            mode = .guestOnly
            dhcpStart = try c.decode(String.self, forKey: .dhcpStart)
            dhcpEnd = try c.decode(String.self, forKey: .dhcpEnd)
            // Empty ends would read as the whole subnet: refuse the entry instead.
            if dhcpStart.isEmpty || dhcpEnd.isEmpty {
                throw DecodingError.dataCorruptedError(forKey: .dhcpStart, in: c, debugDescription: "\(Self.rangedGuestOnly) needs both ends")
            }
        } else {
            guard let known = Mode(rawValue: wireMode) else {
                throw DecodingError.dataCorruptedError(forKey: .mode, in: c, debugDescription: "unknown mode \(wireMode)")
            }
            // A range left on another mode would be ignored (and leased past): refuse it.
            if c.contains(.dhcpStart) || c.contains(.dhcpEnd) {
                throw DecodingError.dataCorruptedError(forKey: .dhcpStart, in: c, debugDescription: "a DHCP range needs mode \(Self.rangedGuestOnly)")
            }
            mode = known
            dhcpStart = ""
            dhcpEnd = ""
        }
        gateway = try c.decode(String.self, forKey: .gateway)
        prefixLength = try c.decode(Int.self, forKey: .prefixLength)
        comment = try c.decodeIfPresent(String.self, forKey: .comment) ?? ""
        reservations = try c.decodeIfPresent([DHCPReservation].self, forKey: .reservations) ?? []
        bridgedInterface = try c.decodeIfPresent(String.self, forKey: .bridgedInterface) ?? "en0"
        router = try c.decodeIfPresent(String.self, forKey: .router) ?? ""
    }

    /// Writes `router` only when set, so helpers of older builds read the file unchanged, and a
    /// DHCP range only on a guest-only network, under its own mode.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(hasDHCPRange ? Self.rangedGuestOnly : mode.rawValue, forKey: .mode)
        try c.encode(gateway, forKey: .gateway)
        try c.encode(prefixLength, forKey: .prefixLength)
        try c.encode(comment, forKey: .comment)
        try c.encode(reservations, forKey: .reservations)
        try c.encode(bridgedInterface, forKey: .bridgedInterface)
        if !router.isEmpty { try c.encode(router, forKey: .router) }
        if hasDHCPRange {
            try c.encode(dhcpStart, forKey: .dhcpStart)
            try c.encode(dhcpEnd, forKey: .dhcpEnd)
        }
    }

    public var isBridged: Bool { mode == .bridged }
    /// netd is the switch (guest-only, with or without its DHCP and DNS).
    public var isGuestOnly: Bool { mode == .guestOnly || mode == .guestOnlyL2 }
    /// netd answers DHCP, DNS and ARP for its server address (guest-only, not L2).
    public var servesGuestDHCP: Bool { mode == .guestOnly }
    /// HanaLima decides the addresses (subnet, gateway, reservations): not a bridge, where the
    /// LAN does, nor an L2 guest-only network, where the segment does. Otherwise those fields
    /// are left as they were and unused.
    public var hasOwnAddressing: Bool { mode != .bridged && mode != .guestOnlyL2 }
    /// Whether netd serves this network through vmnet (shared and host modes). Bridged uses the
    /// legacy per-VM interface; guest-only uses no vmnet at all.
    public var usesVmnetNetwork: Bool { mode == .shared || mode == .host }
    /// nil when the addressing isn't HanaLima's (bridged, L2).
    public var gatewayAddress: IPv4? { hasOwnAddressing ? IPv4(gateway) : nil }
    /// The reservations in force: none when the addressing isn't HanaLima's.
    public var activeReservations: [DHCPReservation] { hasOwnAddressing ? reservations : [] }
    /// The routing VM's address on a guest-only network, if one is set.
    public var routerAddress: IPv4? { servesGuestDHCP && !router.isEmpty ? IPv4(router) : nil }
    /// A DHCP range is set (guest-only only; left unused in the other modes).
    public var hasDHCPRange: Bool { servesGuestDHCP && !(dhcpStart.isEmpty && dhcpEnd.isEmpty) }
    /// The addresses netd's DHCP hands to VMs without a reservation: nil for the whole subnet.
    /// Meaningful once `dhcpRangeErrors()` is empty.
    public var dhcpRange: ClosedRange<IPv4>? {
        guard hasDHCPRange, let start = IPv4(dhcpStart), let end = IPv4(dhcpEnd), start <= end else { return nil }
        return start...end
    }
    public var subnet: IPv4Subnet? { gatewayAddress.map { IPv4Subnet(containing: $0, prefixLength: prefixLength) } }
    public var netmask: String { IPv4.mask(prefixLength: prefixLength).description }

    /// "NAT", "ホストオンリー" or "ブリッジ".
    public var kindLabel: String {
        switch mode {
        case .shared: "NAT"
        case .host: String(localized: "ホストオンリー")
        case .bridged: String(localized: "ブリッジ")
        case .guestOnly: String(localized: "ゲスト専用")
        case .guestOnlyL2: String(localized: "ゲスト専用（L2）")
        }
    }

    /// One-line description for menus, e.g. "dev（NAT 192.168.200.0/24）" or "lan（ブリッジ en0）".
    public var menuDescription: String {
        switch mode {
        case .bridged: String(localized: "\(name)（ブリッジ \(bridgedInterface)）")
        case .guestOnlyL2: String(localized: "\(name)（\(kindLabel)）")
        default: String(localized: "\(name)（\(kindLabel) \(subnet?.description ?? "")）")
        }
    }

    public var socketPath: String { NetworkPaths.socket(for: name).path }
    public var launchLabel: String { NetworkPaths.launchLabel(for: name) }

    /// Usable prefix lengths. vmnet needs room for the gateway plus at least a few guests.
    public static let prefixLengths = 16...28

    public enum ValidationError: Error, Equatable, LocalizedError {
        case invalidName
        case duplicateName
        case invalidGateway
        case gatewayIsNetworkOrBroadcast
        case invalidPrefixLength
        case notPrivate
        case overlaps(String)
        case invalidReservation(String)
        case missingInterface
        case invalidRouter
        case invalidDHCPRange(String)

        public var errorDescription: String? {
            switch self {
            case .invalidName: String(localized: "名前は英小文字・数字・ハイフンで 1〜24 文字、先頭は英小文字にしてください。")
            case .duplicateName: String(localized: "同じ名前のネットワークが既にあります。")
            case .invalidGateway: String(localized: "ゲートウェイの IPv4 アドレスが正しくありません。")
            case .gatewayIsNetworkOrBroadcast: String(localized: "ゲートウェイにネットワークアドレスやブロードキャストアドレスは使えません（例: 192.168.200.1）。")
            case .invalidPrefixLength: String(localized: "プレフィックス長は /\(VirtualNetwork.prefixLengths.lowerBound)〜/\(VirtualNetwork.prefixLengths.upperBound) にしてください。")
            case .notPrivate: String(localized: "プライベートアドレス（10/8, 172.16/12, 192.168/16）の範囲にしてください。")
            case .overlaps(let what): String(localized: "\(what) とアドレス範囲が重なっています。")
            case .invalidReservation(let why): String(localized: "固定 IP: \(why)")
            case .missingInterface: String(localized: "ブリッジするインターフェースを選んでください。")
            case .invalidRouter: String(localized: "ルーターは、このサブネットの中で DHCP サーバー以外のアドレスにしてください（空欄なら経路を配りません）。")
            case .invalidDHCPRange(let why): String(localized: "DHCP で配る範囲: \(why)")
            }
        }
    }

    /// Subnets already used by Lima and macOS that a new network must not overlap.
    public static let reservedSubnets: [(name: String, subnet: IPv4Subnet)] = [
        (String(localized: "Lima のユーザーモードネットワーク"), IPv4Subnet(cidr: "192.168.5.0/24")!),
        (String(localized: "vzNAT（macOS の既定 NAT）"), IPv4Subnet(cidr: "192.168.64.0/24")!),
        (String(localized: "Lima の user-v2 ネットワーク"), IPv4Subnet(cidr: "192.168.104.0/24")!),
        (String(localized: "Lima の shared ネットワーク"), IPv4Subnet(cidr: "192.168.105.0/24")!),
        (String(localized: "Lima の host ネットワーク"), IPv4Subnet(cidr: "192.168.106.0/24")!),
    ]

    /// Checks this network against the rules and the other existing networks.
    public func validate(against others: [VirtualNetwork]) -> [ValidationError] {
        var errors: [ValidationError] = []
        if name.wholeMatch(of: /[a-z][a-z0-9-]{0,23}/) == nil || name.hasSuffix("-") { errors.append(.invalidName) }
        if others.contains(where: { $0.name == name }) { errors.append(.duplicateName) }
        if isBridged, bridgedInterface.wholeMatch(of: /[a-z][a-z0-9]{0,14}/) == nil { errors.append(.missingInterface) }
        guard hasOwnAddressing else { return errors }
        guard Self.prefixLengths.contains(prefixLength) else { return errors + [.invalidPrefixLength] }
        guard let gw = gatewayAddress, let subnet else { return errors + [.invalidGateway] }
        if gw == subnet.network || gw == subnet.broadcast { errors.append(.gatewayIsNetworkOrBroadcast) }
        if !subnet.isPrivate { errors.append(.notPrivate) }
        for (what, reserved) in Self.reservedSubnets where subnet.overlaps(reserved) {
            errors.append(.overlaps(what))
        }
        for other in others where other.name != name {
            if let os = other.subnet, subnet.overlaps(os) { errors.append(.overlaps(String(localized: "ネットワーク「\(other.name)」"))) }
        }
        errors += reservationErrors(gateway: gw, subnet: subnet)
        if isGuestOnly, !router.isEmpty {
            if let r = IPv4(router), subnet.contains(r), r != subnet.network, r != subnet.broadcast, r != gw {} else {
                errors.append(.invalidRouter)
            }
        }
        return errors + dhcpRangeErrors()
    }

    /// What's wrong with the DHCP range (also checked by netd before it serves one): both ends or
    /// neither, inside the subnet, in order, and at least one address left once the server, the
    /// router and the reservations are taken out.
    public func dhcpRangeErrors() -> [ValidationError] {
        guard hasDHCPRange else { return [] }
        // Without a subnet nothing can be checked, and netd mustn't fall back to serving one whole.
        guard Self.prefixLengths.contains(prefixLength), let gw = gatewayAddress, let subnet else {
            return [.invalidDHCPRange(String(localized: "DHCP サーバーのアドレスとプレフィックス長を先に正しくしてください。"))]
        }
        guard !dhcpStart.isEmpty, !dhcpEnd.isEmpty else {
            return [.invalidDHCPRange(String(localized: "開始と終了の両方を入れてください（両方とも空欄ならサブネット全体から配ります）。"))]
        }
        var errors: [ValidationError] = []
        for text in [dhcpStart, dhcpEnd] {
            if let ip = IPv4(text), subnet.contains(ip), ip != subnet.network, ip != subnet.broadcast {} else {
                errors.append(.invalidDHCPRange(String(localized: "「\(text)」は \(subnet.description) の中のアドレスにしてください。")))
            }
        }
        guard errors.isEmpty, let start = IPv4(dhcpStart), let end = IPv4(dhcpEnd) else { return errors }
        guard start <= end else { return [.invalidDHCPRange(String(localized: "開始は終了より前のアドレスにしてください。"))] }
        let taken = Set([gw] + [IPv4(router)].compactMap { $0 } + reservations.compactMap { IPv4($0.ip) })
        if UInt64(end.value - start.value) + 1 <= UInt64(taken.filter { (start...end).contains($0) }.count) {
            errors.append(.invalidDHCPRange(String(localized: "DHCP サーバー・ルーター・固定 IP のほかに、配れるアドレスがありません。")))
        }
        return errors
    }

    private func reservationErrors(gateway: IPv4, subnet: IPv4Subnet) -> [ValidationError] {
        var errors: [ValidationError] = []
        var macs = Set<String>(), ips = Set<IPv4>()
        for r in reservations {
            guard let mac = DHCPReservation.normalizedMAC(r.mac) else {
                errors.append(.invalidReservation(String(localized: "MAC アドレス「\(r.mac)」が正しくありません。")))
                continue
            }
            guard let ip = IPv4(r.ip) else {
                errors.append(.invalidReservation(String(localized: "IP アドレス「\(r.ip)」が正しくありません。")))
                continue
            }
            if !subnet.contains(ip) || ip == subnet.network || ip == subnet.broadcast || ip == gateway {
                errors.append(.invalidReservation(String(localized: "\(r.ip) は \(subnet.description) の中で、ゲートウェイ以外のアドレスにしてください。")))
            }
            if !macs.insert(mac).inserted { errors.append(.invalidReservation(String(localized: "MAC アドレス \(mac) が重複しています。"))) }
            if !ips.insert(ip).inserted { errors.append(.invalidReservation(String(localized: "IP アドレス \(r.ip) が重複しています。"))) }
        }
        return errors
    }

    /// Suggests a free /24 for a new network, starting at 192.168.200.0/24.
    public static func suggestedGateway(avoiding others: [VirtualNetwork]) -> String {
        for third in 200...254 {
            let candidate = IPv4Subnet(cidr: "192.168.\(third).0/24")!
            let taken = others.compactMap(\.subnet) + reservedSubnets.map(\.subnet)
            if !taken.contains(where: { $0.overlaps(candidate) }) { return "192.168.\(third).1" }
        }
        return "10.200.0.1"
    }
}

public struct DHCPReservation: Codable, Hashable, Sendable, Identifiable {
    public var id: String { mac }
    /// Guest NIC MAC address, e.g. "52:55:55:12:34:56".
    public var mac: String
    public var ip: String
    /// Usually the VM name.
    public var comment: String

    public init(mac: String, ip: String, comment: String = "") {
        self.mac = mac
        self.ip = ip
        self.comment = comment
    }

    /// Lowercase, zero-padded "aa:bb:cc:dd:ee:ff", or nil if not a MAC address.
    public static func normalizedMAC(_ s: String) -> String? {
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6 else { return nil }
        var out: [String] = []
        for p in parts {
            guard (1...2).contains(p.count), let v = UInt8(p, radix: 16) else { return nil }
            out.append(String(format: "%02x", v))
        }
        return out.joined(separator: ":")
    }
}
