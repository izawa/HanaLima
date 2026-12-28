import Foundation
import Testing
@testable import NetworkKit

@Suite struct IPv4Tests {
    @Test func parsesAndFormats() {
        #expect(IPv4("192.168.200.1")?.description == "192.168.200.1")
        #expect(IPv4("256.1.1.1") == nil)
        #expect(IPv4("1.2.3") == nil)
        #expect(IPv4("1.2.3.4.5") == nil)
        #expect(IPv4("a.b.c.d") == nil)
        #expect(IPv4.mask(prefixLength: 24).description == "255.255.255.0")
        #expect(IPv4.mask(prefixLength: 20).description == "255.255.240.0")
    }

    @Test func subnets() throws {
        let s = IPv4Subnet(containing: try #require(IPv4("192.168.200.1")), prefixLength: 24)
        #expect(s.description == "192.168.200.0/24")
        #expect(s.broadcast.description == "192.168.200.255")
        #expect(s.contains(IPv4("192.168.200.77")!))
        #expect(!s.contains(IPv4("192.168.201.1")!))
        #expect(s.overlaps(IPv4Subnet(cidr: "192.168.0.0/16")!))
        #expect(!s.overlaps(IPv4Subnet(cidr: "192.168.201.0/24")!))
        #expect(s.isPrivate)
        #expect(!IPv4Subnet(cidr: "8.8.8.0/24")!.isPrivate)
        #expect(IPv4Subnet(cidr: "172.20.0.0/16")!.isPrivate)
    }
}

@Suite struct VirtualNetworkTests {
    @Test func validNetworkPasses() throws {
        #expect(VirtualNetwork(name: "dev", gateway: "192.168.200.1").validate(against: []).isEmpty)
        // A guest-only router must be a host address in the subnet other than the DHCP server.
        var lab = VirtualNetwork(name: "lab", mode: .guestOnly, gateway: "10.0.0.1", prefixLength: 24, router: "10.0.0.2")
        #expect(lab.validate(against: []).isEmpty)
        #expect(lab.routerAddress == IPv4("10.0.0.2"))
        for bad in ["10.0.0.1", "10.0.0.0", "10.0.0.255", "192.168.1.1", "x"] {
            lab.router = bad
            #expect(lab.validate(against: []) == [.invalidRouter], Comment(rawValue: bad))
        }
        lab.router = ""
        #expect(lab.validate(against: []).isEmpty && lab.routerAddress == nil)
        // Not written when empty, so older helpers read the file unchanged; round-trips otherwise.
        lab.router = "10.0.0.2"
        let json = String(decoding: try JSONEncoder().encode(lab), as: UTF8.self)
        #expect(json.contains("\"router\":\"10.0.0.2\""))
        #expect(try JSONDecoder().decode(VirtualNetwork.self, from: Data(json.utf8)) == lab)
        lab.router = ""
        #expect(!String(decoding: try JSONEncoder().encode(lab), as: UTF8.self).contains("router"))
    }

    @Test func rejectsBadInput() {
        func errors(_ n: VirtualNetwork, others: [VirtualNetwork] = []) -> [VirtualNetwork.ValidationError] {
            n.validate(against: others)
        }
        #expect(errors(VirtualNetwork(name: "Dev")).contains(.invalidName))
        #expect(errors(VirtualNetwork(name: "1dev")).contains(.invalidName))
        #expect(errors(VirtualNetwork(name: "dev-")).contains(.invalidName))
        #expect(errors(VirtualNetwork(name: "dev", gateway: "192.168.200.0")).contains(.gatewayIsNetworkOrBroadcast))
        #expect(errors(VirtualNetwork(name: "dev", gateway: "192.168.200.255")).contains(.gatewayIsNetworkOrBroadcast))
        #expect(errors(VirtualNetwork(name: "dev", gateway: "nope")).contains(.invalidGateway))
        #expect(errors(VirtualNetwork(name: "dev", gateway: "8.8.8.1")).contains(.notPrivate))
        #expect(errors(VirtualNetwork(name: "dev", prefixLength: 30)).contains(.invalidPrefixLength))
        #expect(errors(VirtualNetwork(name: "dev", gateway: "192.168.5.1")).contains(.overlaps("Lima のユーザーモードネットワーク")))
        let other = VirtualNetwork(name: "lab", gateway: "192.168.200.1")
        #expect(errors(VirtualNetwork(name: "dev", gateway: "192.168.200.9"), others: [other])
            == [.overlaps("ネットワーク「lab」")])
        #expect(errors(VirtualNetwork(name: "lab", gateway: "192.168.210.1"), others: [other]).contains(.duplicateName))
    }

    @Test func suggestsFreeSubnet() {
        #expect(VirtualNetwork.suggestedGateway(avoiding: []) == "192.168.200.1")
        let taken = [VirtualNetwork(name: "a", gateway: "192.168.200.1"), VirtualNetwork(name: "b", gateway: "192.168.201.1")]
        #expect(VirtualNetwork.suggestedGateway(avoiding: taken) == "192.168.202.1")
    }

    @Test func bridgedNetworkSkipsAddressing() {
        let lan = VirtualNetwork(name: "lan", mode: .bridged, gateway: "192.168.200.1", bridgedInterface: "en0")
        #expect(lan.subnet == nil)
        #expect(lan.menuDescription == "lan（ブリッジ en0）")
        // It neither needs a subnet nor blocks other networks from using that gateway's subnet.
        #expect(lan.validate(against: []).isEmpty)
        #expect(VirtualNetwork(name: "dev", gateway: "192.168.200.1").validate(against: [lan]).isEmpty)
        #expect(VirtualNetwork(name: "lan2", mode: .bridged, bridgedInterface: "").validate(against: [])
            == [.missingInterface])
        #expect(VirtualNetwork(name: "lan2", mode: .bridged, bridgedInterface: "en0; rm").validate(against: [])
            == [.missingInterface])
    }

    @Test func l2NetworkLeavesItsAddressingAlone() throws {
        // Switched from a guest-only network: the old fields stay, unused.
        let bench = VirtualNetwork(name: "bench", mode: .guestOnlyL2, gateway: "192.168.200.254",
                                   reservations: [DHCPReservation(mac: "52:55:55:00:00:01", ip: "192.168.200.1")],
                                   router: "192.168.200.1")
        #expect(bench.isGuestOnly && !bench.servesGuestDHCP && !bench.hasOwnAddressing)
        #expect(bench.subnet == nil && bench.gatewayAddress == nil && bench.routerAddress == nil)
        #expect(bench.activeReservations.isEmpty && bench.reservations.count == 1)
        #expect(bench.menuDescription == "bench（ゲスト専用（L2））")
        // Nothing to check but the name, and its old subnet doesn't block another network.
        #expect(bench.validate(against: []).isEmpty)
        #expect(VirtualNetwork(name: "dev", gateway: "192.168.200.1").validate(against: [bench]).isEmpty)
        #expect(VirtualNetwork.suggestedGateway(avoiding: [bench]) == "192.168.200.1")
        let guestOnly = VirtualNetwork(name: "lab", mode: .guestOnly, gateway: "10.0.0.254", router: "10.0.0.1")
        #expect(guestOnly.isGuestOnly && guestOnly.servesGuestDHCP && guestOnly.routerAddress?.description == "10.0.0.1")
        // A mode of its own, so an older helper can't read it as a guest-only network with DHCP.
        let json = String(decoding: try JSONEncoder().encode(bench), as: UTF8.self)
        #expect(json.contains(#""mode":"guestOnlyL2""#))
        #expect(try JSONDecoder().decode(VirtualNetwork.self, from: Data(json.utf8)) == bench)
    }

    @Test func dhcpRangeIsCheckedAndWrittenUnderItsOwnMode() throws {
        var lab = VirtualNetwork(name: "lab", mode: .guestOnly, gateway: "10.0.0.1", prefixLength: 24,
                                 reservations: [DHCPReservation(mac: "52:55:55:00:00:01", ip: "10.0.0.50")],
                                 router: "10.0.0.50", dhcpStart: "10.0.0.100", dhcpEnd: "10.0.0.199")
        #expect(lab.validate(against: []).isEmpty, "a reservation and the router may lie outside the range")
        #expect(lab.dhcpRange == IPv4("10.0.0.100")!...IPv4("10.0.0.199")!)
        // A mode of its own, so an older helper refuses the entry instead of leasing the whole subnet.
        let json = String(decoding: try JSONEncoder().encode(lab), as: UTF8.self)
        #expect(json.contains(#""mode":"guestOnlyRanged""#) && json.contains(#""dhcpStart":"10.0.0.100""#))
        #expect(VirtualNetwork.Mode(rawValue: "guestOnlyRanged") == nil)
        #expect(try JSONDecoder().decode(VirtualNetwork.self, from: Data(json.utf8)) == lab)
        // The ranged mode needs both ends.
        var object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        object["dhcpEnd"] = nil
        let broken = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(VirtualNetwork.self, from: broken) }
        // A range on the plain mode would be ignored by this build too: refused.
        object["dhcpEnd"] = "10.0.0.199"; object["mode"] = "guestOnly"
        let plain = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(VirtualNetwork.self, from: plain) }
        object["mode"] = "guestOnlyRanged"; object["dhcpStart"] = ""; object["dhcpEnd"] = ""
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(VirtualNetwork.self, from: try JSONSerialization.data(withJSONObject: object))
        }
        // Without a usable subnet the range is an error, not "nothing to check".
        var noSubnet = lab
        noSubnet.gateway = "bad"
        #expect(noSubnet.dhcpRangeErrors().count == 1)
        noSubnet.gateway = "10.0.0.1"; noSubnet.prefixLength = 40
        #expect(noSubnet.dhcpRangeErrors().count == 1)

        for (start, end) in [("10.0.0.100", ""), ("", "10.0.0.199"), ("10.0.1.5", "10.0.0.199"), ("10.0.0.0", "10.0.0.9"),
                             ("10.0.0.10", "10.0.0.255"), ("x", "10.0.0.9"), ("10.0.0.20", "10.0.0.10")] {
            lab.dhcpStart = start; lab.dhcpEnd = end
            #expect(lab.dhcpRangeErrors().count >= 1, "\(start)-\(end)")
            #expect(lab.dhcpRange == nil || !lab.dhcpRangeErrors().isEmpty)
        }
        // One address is enough, unless the server, the router or a reservation takes it.
        lab.dhcpStart = "10.0.0.9"; lab.dhcpEnd = "10.0.0.9"
        #expect(lab.validate(against: []).isEmpty)
        for taken in ["10.0.0.1", "10.0.0.50"] {
            lab.dhcpStart = taken; lab.dhcpEnd = taken
            #expect(lab.dhcpRangeErrors().count == 1, "\(taken)")
        }
        lab.dhcpStart = "10.0.0.49"; lab.dhcpEnd = "10.0.0.50"
        #expect(lab.dhcpRangeErrors().isEmpty)

        // Both empty: the whole subnet, written as before.
        lab.dhcpStart = ""; lab.dhcpEnd = ""
        #expect(lab.dhcpRange == nil && lab.validate(against: []).isEmpty)
        #expect(String(decoding: try JSONEncoder().encode(lab), as: UTF8.self).contains(#""mode":"guestOnly""#))
        // Another mode leaves a range unused and doesn't write it.
        lab.dhcpStart = "10.0.0.100"; lab.dhcpEnd = "10.0.0.5"
        lab.mode = .host
        #expect(!lab.hasDHCPRange && lab.validate(against: []).isEmpty)
        let host = String(decoding: try JSONEncoder().encode(lab), as: UTF8.self)
        #expect(host.contains(#""mode":"host""#) && !host.contains("dhcpStart"))
    }

    @Test func dnsAliasesAreCheckedAndWrittenUnderTheirOwnMode() throws {
        var lab = VirtualNetwork(name: "lab", mode: .guestOnly, gateway: "10.0.0.1", prefixLength: 24,
                                 dnsAliases: [DNSAlias(name: "API.Example.test.", mac: "52:55:55:0:0:1"),
                                              DNSAlias(name: "sensor.hanalima", mac: "52:55:55:00:00:02")])
        #expect(lab.validate(against: []).isEmpty)
        #expect(lab.dnsAliasTable == ["api.example.test": "52:55:55:00:00:01", "sensor": "52:55:55:00:00:02"])
        // A mode of its own, so an older helper refuses the entry instead of answering REFUSED for the names.
        let json = String(decoding: try JSONEncoder().encode(lab), as: UTF8.self)
        #expect(json.contains(#""mode":"guestOnlyAliased""#) && !json.contains("dhcpStart"))
        #expect(VirtualNetwork.Mode(rawValue: "guestOnlyAliased") == nil)
        #expect(try JSONDecoder().decode(VirtualNetwork.self, from: Data(json.utf8)) == lab)
        // With a range too: still the aliased mode, which carries the range.
        var ranged = lab
        ranged.dhcpStart = "10.0.0.100"; ranged.dhcpEnd = "10.0.0.199"
        let both = String(decoding: try JSONEncoder().encode(ranged), as: UTF8.self)
        #expect(both.contains(#""mode":"guestOnlyAliased""#) && both.contains(#""dhcpStart":"10.0.0.100""#))
        #expect(try JSONDecoder().decode(VirtualNetwork.self, from: Data(both.utf8)) == ranged)

        // What would be read wrongly is refused: the aliased mode without aliases or with half a
        // range, aliases on another mode.
        let object = try #require(try JSONSerialization.jsonObject(with: Data(both.utf8)) as? [String: Any])
        for change in [["dnsAliases": [Any]()], ["dhcpEnd": ""], ["mode": "guestOnly"], ["mode": "guestOnlyRanged"], ["mode": "host"]] {
            let broken = object.merging(change) { $1 }
            #expect(throws: DecodingError.self, "\(change)") {
                try JSONDecoder().decode(VirtualNetwork.self, from: try JSONSerialization.data(withJSONObject: broken))
            }
        }
        var noAliases = object
        noAliases["dnsAliases"] = nil
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(VirtualNetwork.self, from: try JSONSerialization.data(withJSONObject: noAliases))
        }

        // Names and MACs.
        for name in ["", ".", "a..b", "-a.test", "a-.test", "a_b.test", "ä.test", "10.0.0.5", "x.123", String(repeating: "a", count: 64) + ".test", ".hanalima",
                     Array(repeating: String(repeating: "a", count: 61), count: 4).joined(separator: ".")] {
            lab.dnsAliases = [DNSAlias(name: name, mac: "52:55:55:00:00:01")]
            #expect(lab.dnsAliasErrors().count == 1, "\(name)")
        }
        for mac in ["", "52:55:55:00:00", "00:00:00:00:00:00", "ff:ff:ff:ff:ff:ff", "01:00:5e:00:00:01"] {
            lab.dnsAliases = [DNSAlias(name: "api.test", mac: mac)]
            #expect(lab.dnsAliasErrors().count == 1, "\(mac)")
        }
        lab.dnsAliases = [DNSAlias(name: "api.test", mac: "02:00:00:00:00:01"), DNSAlias(name: "x1.lab-2.test", mac: "52:55:55:00:00:01")]
        #expect(lab.dnsAliasErrors().isEmpty, "locally administered MACs and digits in labels are fine")
        // A name twice, as netd matches it.
        lab.dnsAliases = [DNSAlias(name: "api.test", mac: "52:55:55:00:00:01"), DNSAlias(name: "API.test.hanalima", mac: "52:55:55:00:00:02")]
        #expect(lab.dnsAliasErrors().count == 1)
        lab.dnsAliases = (0...VirtualNetwork.maxDNSAliases).map { DNSAlias(name: "n\($0).test", mac: "52:55:55:00:00:01") }
        #expect(lab.dnsAliasErrors().count == 1)

        // Another mode leaves aliases unused and doesn't write them.
        lab.mode = .guestOnlyL2
        #expect(!lab.hasDNSAliases && lab.dnsAliasTable.isEmpty && lab.validate(against: []).isEmpty)
        let l2 = String(decoding: try JSONEncoder().encode(lab), as: UTF8.self)
        #expect(l2.contains(#""mode":"guestOnlyL2""#) && !l2.contains("dnsAliases"))
    }

    @Test func currentLeaseOfAMAC() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let leases = [
            DHCPLease(name: "a", ip: "10.0.0.5", hwAddress: "1,52:55:55:0:0:1", expires: now + 10, network: "lab"),
            DHCPLease(name: "a", ip: "10.0.0.6", hwAddress: "1,52:55:55:0:0:1", expires: now + 20, network: "lab"),
            DHCPLease(name: "a", ip: "10.0.0.7", hwAddress: "1,52:55:55:0:0:1", expires: now + 30, network: "other"),
            DHCPLease(name: "a", ip: "10.0.0.8", hwAddress: "1,52:55:55:0:0:1", expires: now + 40),  // macOS's, same subnet
            DHCPLease(name: "b", ip: "10.0.0.9", hwAddress: "1,52:55:55:0:0:2", expires: now - 1, network: "lab"),
        ]
        #expect(DHCPLeases.current(mac: "52:55:55:00:00:01", on: "lab", leases: leases, at: now)?.ip == "10.0.0.6",
                "the newest from this network's netd only")
        #expect(DHCPLeases.current(mac: "52:55:55:00:00:02", on: "lab", leases: leases, at: now) == nil, "expired")
        #expect(DHCPLeases.current(mac: "bad", on: "lab", leases: leases, at: now) == nil)
    }

    @Test func decodesFilesWithoutBridgedInterface() throws {
        let json = #"{"name":"dev","mode":"shared","gateway":"192.168.200.1","prefixLength":24}"#
        let n = try JSONDecoder().decode(VirtualNetwork.self, from: Data(json.utf8))
        #expect(n.bridgedInterface == "en0")
        #expect(n.reservations.isEmpty)
    }

    @Test func socketPathFitsSunPath() {
        // sockaddr_un.sun_path is 104 bytes including the terminator.
        let n = VirtualNetwork(name: String(repeating: "a", count: 24))
        #expect(n.socketPath.utf8.count < 104)
    }
}

@Suite struct NetworkStoreTests {
    @Test func roundTrips() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "hanalima-\(UUID().uuidString)/networks.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(try NetworkStore.load(from: url).isEmpty)
        let nets = [VirtualNetwork(name: "zeta", mode: .host, gateway: "10.20.0.1", prefixLength: 16, comment: "x"),
                    VirtualNetwork(name: "alpha")]
        try NetworkStore.save(nets, to: url)
        #expect(try NetworkStore.load(from: url).map(\.name) == ["alpha", "zeta"])
        #expect(try NetworkStore.network(named: "zeta", in: url)?.mode == .host)
    }
}

@Suite struct HelperInstallerTests {
    @Test func installsEachVersionUnderItsOwnName() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "hanalima-helper-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let dir = root.appending(path: "bin")
        let v1 = root.appending(path: "v1"), v2 = root.appending(path: "v2")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: v1)
        try Data("two".utf8).write(to: v2)
        #expect(NetworkPaths.currentHelper(in: dir).lastPathComponent == "hanalima-netd")

        let first = try HelperInstaller.installIfNeeded(from: v1, into: dir)
        #expect(first.lastPathComponent.hasPrefix("hanalima-netd-"))
        #expect(NetworkPaths.currentHelper(in: dir) == first)
        #expect(try HelperInstaller.installIfNeeded(from: v1, into: dir) == first)

        // A new build gets a new file; the old one stays for agents registered against it.
        let second = try HelperInstaller.installIfNeeded(from: v2, into: dir)
        #expect(second != first)
        #expect(NetworkPaths.currentHelper(in: dir) == second)
        #expect(fm.fileExists(atPath: first.path))

        try Data("legacy".utf8).write(to: dir.appending(path: "hanalima-netd"))
        HelperInstaller.removeUnusedCopies(in: dir, inUse: [first.path])
        #expect(fm.fileExists(atPath: first.path))
        #expect(fm.fileExists(atPath: second.path))
        #expect(!fm.fileExists(atPath: dir.appending(path: "hanalima-netd").path))
        HelperInstaller.removeUnusedCopies(in: dir, inUse: [])
        #expect(!fm.fileExists(atPath: first.path))
        #expect(fm.fileExists(atPath: second.path))
    }
}

@Suite struct LaunchAgentTests {
    @Test func plistHasSocketActivation() throws {
        let n = VirtualNetwork(name: "dev")
        let p = LaunchAgentManager().plist(for: n, helper: URL(fileURLWithPath: "/x/hanalima-netd"))
        #expect(p["Label"] as? String == "org.izawa.HanaLima.net.dev")
        #expect(p["ProgramArguments"] as? [String] == ["/x/hanalima-netd", "--network", "dev"])
        let sockets = try #require(p["Sockets"] as? [String: [String: Any]])
        #expect(sockets["Listener"]?["SockPathName"] as? String == n.socketPath)
        #expect(PropertyListSerialization.propertyList(p, isValidFor: .xml))
    }

    @Test func parsesLaunchctlPrint() {
        #expect(LaunchAgentManager.parseState("""
        gui/501/org.izawa.HanaLima.net.dev = {
            state = running
            pid = 4242
        }
        """) == .running(pid: 4242))
        #expect(LaunchAgentManager.parseState("    state = waiting\n") == .waiting)
        #expect(LaunchAgentManager.parseState("    state = waiting\n    last exit code = 1\n") == .failed(exitCode: 1))
        #expect(LaunchAgentManager.parseState("    state = waiting\n    last exit code = (never exited)\n") == .waiting)
        #expect(LaunchAgentManager.parseState("    state = waiting\n    last exit code = 0\n") == .waiting)
    }
}

@Suite struct DHCPLeasesTests {
    static let sample = """
    {
    	name=lima-dev
    	ip_address=192.168.200.3
    	hw_address=ff,55:d3:dd:1f:0:1
    	identifier=ff,55:d3:dd:1f:0:1
    	lease=0x6ac8ab5d
    }
    {
    	name=lima-dev
    	ip_address=192.168.200.2
    	hw_address=1,52:55:55:d3:dd:1f
    	identifier=1,52:55:55:d3:dd:1f
    	lease=0x6ac80000
    }
    {
    	name=other-host
    	ip_address=192.168.64.5
    	hw_address=1,aa:bb:cc:dd:ee:ff
    	lease=0x6ac8ab5d
    }
    """

    @Test func parsesLeases() {
        let leases = DHCPLeases.parse(Self.sample)
        #expect(leases.count == 3)
        #expect(leases[0].limaInstance == "dev")
        #expect(leases[2].limaInstance == nil)
        #expect(leases[0].expires == Date(timeIntervalSince1970: 0x6ac8ab5d))
    }

    @Test func picksNewestLeaseInSubnet() {
        let leases = DHCPLeases.parse(Self.sample)
        #expect(DHCPLeases.address(of: "dev", in: IPv4Subnet(cidr: "192.168.200.0/24")!, leases: leases) == "192.168.200.3")
        #expect(DHCPLeases.address(of: "dev", in: IPv4Subnet(cidr: "192.168.201.0/24")!, leases: leases) == nil)
    }

    @Test func findsEachNICOfAVMByItsMAC() {
        let subnet = IPv4Subnet(cidr: "10.0.0.0/24")!
        let soon = Date.now.addingTimeInterval(60)
        // Two NICs of one VM on one network: both leases carry the VM's name.
        let leases = [
            DHCPLease(name: "lima-vm", ip: "10.0.0.4", hwAddress: "1,52:55:55:aa:e1:6a", expires: soon),
            DHCPLease(name: "lima-vm", ip: "10.0.0.2", hwAddress: "1,52:55:55:a9:fd:f9", expires: soon.addingTimeInterval(1)),
        ]
        #expect(DHCPLeases.address(mac: "52:55:55:aa:e1:6a", instance: "vm", in: subnet, leases: leases)! == ("10.0.0.4", true))
        #expect(DHCPLeases.address(mac: "52:55:55:a9:fd:f9", instance: "vm", in: subnet, leases: leases)! == ("10.0.0.2", true))
        // A NIC without a lease of its own doesn't borrow the other NIC's by name.
        #expect(DHCPLeases.address(mac: "52:55:55:00:00:01", instance: "vm", in: subnet, leases: leases) == nil)
        // A lease by DUID (no MAC) is found by name; without a MAC, any lease by name.
        for id in ["ff,1:2:3:4:5:6:7:8:9", "ff,55:d3:dd:1f:0:1"] {  // a six-byte identifier is no MAC either
            let duid = [DHCPLease(name: "lima-vm", ip: "10.0.0.7", hwAddress: id, expires: soon)]
            #expect(DHCPLeases.address(mac: "52:55:55:00:00:01", instance: "vm", in: subnet, leases: duid)! == ("10.0.0.7", false))
        }
        // A NAT's leases are macOS's, which name no network; a guest-only one's are its netd's.
        let ours = DHCPLease(name: "x", ip: "10.0.0.9", hwAddress: "1,2:0:0:0:0:9", expires: nil, network: "lab")
        #expect(DHCPLeases.granted(by: VirtualNetwork(name: "demo", mode: .shared, gateway: "10.0.0.1"), leases + [ours]) == leases)
        #expect(DHCPLeases.granted(by: VirtualNetwork(name: "lab", mode: .guestOnly, gateway: "10.0.0.1"), leases + [ours]) == [ours])
        // Several clients under the name: it doesn't tell which is the VM.
        #expect(DHCPLeases.address(mac: nil, instance: "vm", in: subnet, leases: leases) == nil)
        #expect(DHCPLeases.address(mac: nil, instance: "vm", in: subnet, leases: [leases[0]])?.ip == "10.0.0.4")
    }

    @Test func readsSystemLeaseFile() {
        // World-readable on macOS; may be empty on a fresh machine.
        _ = DHCPLeases.load()
    }
}

@Suite struct NetworkConflictTests {
    typealias A = NetworkConflict.Attachment

    @Test func singleKindIsFine() {
        #expect(NetworkConflict.check(vm: "a", attachments: [.legacyVmnet("bridged")], running: []) == nil)
        #expect(NetworkConflict.check(vm: "a", attachments: [.virtualNetwork("demo"), .other], running: []) == nil)
        #expect(NetworkConflict.check(vm: "a", attachments: [.legacyVmnet("shared"), .legacyVmnet("bridged")],
                                      running: [("b", [.legacyVmnet("bridged")])]) == nil)
    }

    @Test func mixedOnOneVM() throws {
        let c = try #require(NetworkConflict.check(vm: "a", attachments: [.virtualNetwork("demo"), .legacyVmnet("bridged")],
                                                   running: []))
        #expect(c.legacyNetworks == ["bridged"])
        #expect(c.virtualNetworks == ["demo"])
        #expect(c.runningVMs.isEmpty)
        #expect(c.message.contains("「a」自身"))
    }

    @Test func mixedAcrossVMs() throws {
        let running: [(name: String, attachments: [A])] = [
            ("web", [.virtualNetwork("demo")]), ("db", [.other]), ("lab", [.virtualNetwork("lab")]),
        ]
        let c = try #require(NetworkConflict.check(vm: "router", attachments: [.legacyVmnet("bridged")], running: running))
        #expect(c.runningVMs == ["web", "lab"])
        #expect(c.virtualNetworks == ["demo", "lab"])

        let back = try #require(NetworkConflict.check(vm: "web", attachments: [.virtualNetwork("demo")],
                                                      running: [("router", [.legacyVmnet("bridged")])]))
        #expect(back.runningVMs == ["router"])
    }

    @Test func ignoresItselfInRunningList() {
        // Restarting a VM: it appears in the running list with its own NICs.
        #expect(NetworkConflict.check(vm: "a", attachments: [.virtualNetwork("demo")],
                                      running: [("a", [.virtualNetwork("demo")])]) == nil)
    }
}
