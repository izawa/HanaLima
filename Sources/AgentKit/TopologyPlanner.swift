import CryptoKit
import Foundation
import LimaKit
import NetworkKit

public enum TopologyPlanner {
    public static func plan(_ spec: TopologySpec, facts: PlannerFacts) -> TopologyPlan {
        var result = TopologyPlan(networks: [], vms: [], group: spec.group, verifyOutside: spec.verifyOutside,
                                  filled: ["driver=hanalima", "shares=none"], assumptions: spec.assumptions,
                                  problems: declarationProblems(spec), approvals: [])
        func problem(_ code: String = "INVALID", _ path: String, _ message: String, _ alternative: String? = nil) {
            result.problems.append(.init(code: code, path: path, message: message, alternative: alternative))
        }
        if let group = spec.group, !validName(group, limit: 40) {
            problem("INVALID", "/group", "Group must start with a lowercase letter and contain 1–40 lowercase letters, digits or hyphens, with no trailing hyphen")
        }
        for (i, declared) in spec.wireless.enumerated() {
            let path = "/wireless/\(i)/ref"
            if !validName(declared.ref, limit: 24) {
                problem("INVALID", path, "Wireless name must start with a lowercase letter and contain 1–24 lowercase letters, digits or hyphens, with no trailing hyphen")
            }
            let existing = facts.wireless.first { $0.name == declared.ref }
            if let existing, !existing.ownedByMCP {
                problem("CONFLICT", path, "name taken", freeName(declared.ref, avoiding: Set(facts.wireless.map(\.name) + spec.wireless.map(\.ref)), limit: 24))
            }
            // Another VM in it might be a second access point.
            let others = existing.map { $0.vms.filter { name in !spec.vms.contains { $0.ref == name && $0.wifi?.network == declared.ref } } } ?? []
            if existing?.ownedByMCP == true, !others.isEmpty {
                problem("CONFLICT", path, "\(declared.ref) exists with other VMs (\(others.joined(separator: ", "))); MCP doesn't change existing networks", "another ref")
            }
            result.wireless.append(.init(action: existing == nil ? .create : .unchanged, name: declared.ref, ssid: declared.ssid, fastRoaming: declared.fastRoaming, id: existing?.id))
        }
        var vmNames = Set<String>(), networkNames = Set<String>()
        for (i, network) in spec.networks.enumerated() {
            if !validName(network.ref, limit: 24) {
                problem("INVALID", "/networks/\(i)/ref", "Network name must start with a lowercase letter and contain 1–24 lowercase letters, digits or hyphens, with no trailing hyphen")
            }
            if !networkNames.insert(network.ref).inserted { problem("INVALID", "/networks/\(i)/ref", "Duplicate network ref") }
            if spec.networks.prefix(i).contains(where: { $0.name == network.name }) {
                problem("INVALID", "/networks/\(i)", "\(network.name) is declared twice")
            }
        }
        // A NIC names a network by its ref; the planned NIC, its MAC and socket use the real name.
        let realName = Dictionary(spec.networks.map { ($0.ref, $0.name) }, uniquingKeysWith: { first, _ in first })
        for (i, vm) in spec.vms.enumerated() {
            let path = "/vms/\(i)"
            if !validName(vm.ref, limit: 76) || !CreateOptions.isValidName(vm.ref) {
                problem("INVALID", path + "/ref", "VM name must start with a lowercase letter and contain lowercase letters, digits and single hyphens, up to 76 characters")
            }
            if !vmNames.insert(vm.ref).inserted { problem("INVALID", path + "/ref", "Duplicate VM ref") }
            let existing = facts.vms.first { $0.name == vm.ref }
            if let existing, !existing.ownedByMCP {
                let taken = Set(facts.vms.map(\.name)).union(spec.vms.map(\.ref))
                problem("CONFLICT", path + "/ref", "name taken", freeName(vm.ref, avoiding: taken, limit: 76))
            }
            let action: TopologyPlan.Action = existing?.ownedByMCP == true ? .unchanged : .create
            let given = vm.template ?? spec.defaults.template ?? "default"
            var pinned = given
            if let template = facts.templates.first(where: { $0.name == given }) {
                if let image = template.resolvedImage, facts.templates.contains(where: { $0.name == image }) { pinned = image }
            } else if action == .create {
                let names = facts.templates.map(\.name).sorted {
                    let a = distance(given, $0), b = distance(given, $1)
                    return a == b ? $0 < $1 : a < b
                }
                problem("INVALID", path + "/template", "Unknown template: \(given)", names.prefix(5).joined(separator: ", "))
            }
            result.filled.append("template[\(vm.ref)]=\(pinned)")
            let usernet = vm.usernet ?? spec.defaults.usernet ?? true
            // An existing VM's too: the driver would refuse to start it.
            if vm.faultDiskGiB != nil && !facts.canUseCustomDevices {
                problem("UNSUPPORTED", path + "/faultDiskGiB", "Fault disks need macOS 27 and the HanaLima driver", "leave faultDiskGiB out")
            }
            if action == .create {
                if !usernet && !facts.hasDriver {
                    problem("UNSUPPORTED", path + "/usernet", "Removing NIC 0 requires the HanaLima driver", "install the HanaLima driver or set usernet: true")
                }
                if !usernet && (given.lowercased().contains("alpine") || pinned.lowercased().contains("alpine")) && !vm.bootstrapUsernet {
                    problem("UNSUPPORTED", path + "/bootstrapUsernet",
                            "Alpine installs socat for vsock SSH over the network on its first boot",
                            "set bootstrapUsernet: true (first boot with NIC 0, then removed) or use ubuntu-26.04 (systemd 256+, no first boot needed)")
                }
                if vm.gatewayAllow != nil && !usernet {
                    problem("UNSUPPORTED", path + "/gateway", "A gateway requires usernet for its way out in stage 2", "set usernet: true")
                }
            }
            if vm.wifi != nil && !facts.canUseCustomDevices {
                problem("UNSUPPORTED", path + "/wifi", "Simulated Wi-Fi needs macOS 27 and the HanaLima driver", "leave wifi out")
            }
            if vm.wifi != nil && pinned != DeclaredWiFi.template {
                problem("UNSUPPORTED", path + "/template", "wifi is set up by examples written for \(DeclaredWiFi.template), not \(pinned)", DeclaredWiFi.template)
            }
            if usernet && vm.bootstrapUsernet { problem("INVALID", path + "/bootstrapUsernet", "bootstrapUsernet requires usernet: false") }
            var attached = Set<String>()
            let nics: [TopologyPlan.PlannedNIC] = vm.nics.enumerated().map { j, nic in
                let p = path + "/nics/\(j)"
                if !networkNames.contains(nic.network) { problem("INVALID", p + "/network", "Unknown network ref: \(nic.network)") }
                if !attached.insert(nic.network).inserted { problem("INVALID", p + "/network", "Duplicate NIC on the same network") }
                if let ip = nic.ip, IPv4(ip) == nil { problem("INVALID", p + "/ip", "Invalid IPv4 address") }
                let network = realName[nic.network] ?? nic.network
                return .init(network: network, mac: mac(vm: vm.ref, network: network),
                             ip: nic.ip.map { IPv4($0)?.description ?? $0 })
            }
            var expressions: [String] = []
            if !nics.isEmpty {
                let uplink = vm.wifi?.uplink.map { realName[$0] ?? $0 }
                let entries = nics.map {
                    NetworkConfig(kind: .socket(VirtualNetwork(name: $0.network).socketPath), macAddress: $0.mac,
                                  interface: $0.network == uplink ? DeclaredWiFi.uplinkInterface : "").json
                }
                expressions.append(".networks += " + LimaKit.JSONValue.array(entries).yqText)
            }
            if !usernet && !vm.bootstrapUsernet { expressions.append(".vmOpts.hanalima.usernet = false") }
            let distribution = TemplateCatalog.distribution(of: pinned)
            // A router whose gateway lets everything out is a way out without NIC 0 (it starts first).
            let routedOut = vm.nics.contains { nic in
                nic.network != vm.wifi?.uplink && spec.networks.contains { net in
                    net.ref == nic.network && net.router.map { r in spec.vms.contains { $0.ref == r && $0.ref != vm.ref && $0.gatewayAllow?.contains("*") == true } } == true
                }
            }
            for (j, id) in vm.provision.enumerated() {
                let p = path + "/provision/\(j)"
                let example = ProvisionExamples.example(id)
                if let reason = DeclaredProvisioning.refusal(id) {
                    problem("UNSUPPORTED", p, "\(id.rawValue) can't be declared", reason)
                } else if !(distribution.map(example.distributions.contains) ?? false) {
                    problem("UNSUPPORTED", p, "\(id.rawValue) is written for \(example.distributions.joined(separator: ", ")), not \(pinned)",
                            "choose a template of those, or leave \(id.rawValue) out")
                } else if action == .create, !usernet, !vm.bootstrapUsernet, !routedOut,
                          DeclaredProvisioning.needsNetwork(id, distribution: distribution) {
                    problem("UNSUPPORTED", p, "\(id.rawValue) downloads on the first boot, and this VM has no NIC 0 or gateway router",
                            "set bootstrapUsernet: true (first boot with NIC 0, then removed)")
                }
                if action == .create, let approval = DeclaredProvisioning.approval(id) {
                    result.approvals.append("\(id.rawValue) on \(vm.ref): \(approval)")
                }
            }
            if vm.wifi != nil, action == .create, !usernet, !vm.bootstrapUsernet, !routedOut {
                problem("UNSUPPORTED", path + "/bootstrapUsernet", "wifi downloads packages on the first boot, and this VM has no NIC 0 or gateway router",
                        "set bootstrapUsernet: true (first boot with NIC 0, then removed)")
            }
            // Before the template's rules and Lima's automatic ones: the first rule that matches applies.
            if !vm.portForwards.isEmpty {
                let rules = vm.portForwards.map {
                    PortForwardConfig(guestPort: $0.guestPort, hostPort: $0.hostPort, proto: "tcp", hostIP: "127.0.0.1").json
                }
                expressions.append(".portForwards = " + LimaKit.JSONValue.array(rules).yqText + " + (.portForwards // [])")
            }
            for (j, forward) in vm.portForwards.enumerated() {
                if let other = facts.vms.first(where: { $0.name != vm.ref && $0.hostPorts.contains { $0.contains(forward.hostPort) } }) {
                    problem("CONFLICT", path + "/portForwards/\(j)/hostPort", "Host port \(forward.hostPort) is forwarded for \(other.name) already")
                }
            }
            let air = vm.wifi.flatMap { wifi in spec.wireless.first { $0.ref == wifi.network } }
            let wifiEntries = vm.wifi.flatMap { wifi in air.map { DeclaredWiFi.entries(wifi, in: $0) } } ?? []
            let entries = DeclaredProvisioning.entries(vm.provision, gatewayAllow: vm.gatewayAllow, wifi: wifiEntries, bootScript: vm.bootScript)
            // The fingerprint hashes the JSON text, as it did before yqText, so ledgers stay valid;
            // not for text yq altered then, whose VM must not pass for the one declared now.
            var hashed = expressions
            if !entries.isEmpty {
                let provision = LimaKit.JSONValue.array(entries.map(\.json))
                expressions.append(".provision += " + provision.yqText)
                let altered = ((vm.gatewayAllow ?? []) + [vm.bootScript].compactMap { $0 }).contains(where: Self.wasAlteredByYq)
                hashed.append(".provision += " + (altered ? provision.yqText : provision.jsonText))
            }
            // Only when there is one, so the hashes in ledgers from before stay valid.
            if let air { hashed.append("wireless=\(air.ref)") }
            let memory = vm.memoryGiB ?? spec.defaults.memoryGiB
            let bytes = (memory ?? 4) * 1_073_741_824
            let memoryBytes = bytes.isFinite && bytes >= 0 && bytes < Double(Int64.max) ? Int64(bytes) : 0
            let options = CreateOptions(name: vm.ref, template: pinned, cpus: vm.cpus ?? spec.defaults.cpus,
                                        memoryGiB: memory, diskGiB: vm.diskGiB ?? spec.defaults.diskGiB,
                                        vmType: .hanalima, mountNone: true, setExpressions: expressions)
            let fingerprint = Self.fingerprint(options, expressions: hashed, bootstrapUsernet: vm.bootstrapUsernet, faultDiskGiB: vm.faultDiskGiB)
            // An existing VM MCP made is reused only if this declaration still describes it.
            if let existing, existing.ownedByMCP,
               let difference = difference(existing.made, fingerprint: fingerprint, usernet: usernet,
                                           bootstrapUsernet: vm.bootstrapUsernet, group: spec.group) {
                // An unresolved alias would hash differently from the version it was made with.
                let unresolved = !facts.templates.contains { $0.name == given }
                problem("CONFLICT", path, unresolved && difference.contains("different declaration")
                        ? "\(vm.ref) exists (made through MCP); its template \(given) can't be resolved now (is the template list loaded?)"
                        : "\(vm.ref) exists (made through MCP) but \(difference); MCP doesn't change existing VMs",
                        "delete \(vm.ref) with the delete tool and plan again, or declare it as it was made")
            }
            // The same settings, but its network was deleted by hand, say.
            else if let existing, existing.ownedByMCP, let air, existing.made?.wireless != facts.wireless.first(where: { $0.name == air.ref && $0.ownedByMCP })?.id {
                problem("CONFLICT", path + "/wifi", "\(vm.ref) exists, but its radio isn't in \(air.ref) (deleted, renamed or made again?)", "delete \(vm.ref) with the delete tool and plan again")
            }
            var wifi = vm.wifi
            wifi?.uplink = vm.wifi?.uplink.map { realName[$0] ?? $0 }
            result.vms.append(.init(action: action, name: vm.ref, options: options, template: pinned,
                                    bootstrapUsernet: vm.bootstrapUsernet, nics: nics, memoryBytes: memoryBytes,
                                    gatewayAllow: vm.gatewayAllow, provision: vm.provision, bootScript: vm.bootScript,
                                    portForwards: vm.portForwards, faultDiskGiB: vm.faultDiskGiB, wifi: wifi, fingerprint: fingerprint))
        }
        let declaredSubnets = spec.networks.compactMap { IPv4Subnet(cidr: $0.cidr) }
        for (i, declaration) in spec.networks.enumerated() {
            let path = "/networks/\(i)"
            if let target = declaration.existing {
                attach(declaration, at: i, target: target, facts: facts, spec: spec, result: &result)
                continue
            }
            let existing = facts.networks.first { $0.name == declaration.ref }
            let owned = existing != nil && facts.ownedNetworks.contains(declaration.ref)
            if existing != nil && !owned {
                let taken = Set(facts.networks.map(\.name)).union(spec.networks.map(\.ref))
                problem("CONFLICT", path + "/ref", "name taken", freeName(declaration.ref, avoiding: taken, limit: 24))
            }
            // L2: netd only switches frames, so there is no subnet, server or address to plan.
            if declaration.isL2 {
                if owned, let existing, existing.mode != .guestOnlyL2 {
                    problem("CONFLICT", path + "/mode", "\(declaration.ref) exists as a \(existing.mode.rawValue) network; MCP doesn't change existing networks")
                }
                let network = owned ? existing! : VirtualNetwork(name: declaration.ref, mode: .guestOnlyL2)
                for error in network.validate(against: facts.networks.filter { !(owned && $0.name == declaration.ref) }) {
                    problem("INVALID", path, validationMessage(error))
                }
                result.networks.append(.init(action: owned ? .unchanged : .create, network: network))
                continue
            }
            guard let requestedSubnet = IPv4Subnet(cidr: declaration.cidr) else {
                problem("INVALID", path + "/cidr", "Invalid IPv4 CIDR")
                continue
            }
            guard VirtualNetwork.prefixLengths.contains(requestedSubnet.prefixLength) else {
                let address = declaration.cidr.split(separator: "/").first.flatMap { IPv4(String($0)) } ?? requestedSubnet.network
                let prefix = address.value & 0xffff != 0 || requestedSubnet.prefixLength >= 24 ? 24 : 16
                problem("UNSUPPORTED", path + "/cidr", "Prefix length must be /16 through /28",
                        IPv4Subnet(containing: address, prefixLength: prefix).description)
                continue
            }
            let subnet = requestedSubnet
            if owned, let existing {
                if existing.mode != .guestOnly { problem("CONFLICT", path + "/mode", "\(declaration.ref) exists as a \(existing.mode.rawValue) network; MCP doesn't change existing networks") }
                if existing.subnet != requestedSubnet {
                    problem("CONFLICT", path + "/cidr", "\(declaration.ref) exists with subnet \(existing.subnet?.description ?? "-"); MCP doesn't change existing networks",
                            existing.subnet?.description)
                }
            }
            if !requestedSubnet.isPrivate { problem("INVALID", path + "/cidr", "Subnet must be private (RFC 1918)") }
            let others = facts.networks.filter { !(owned && $0.name == declaration.ref) }
            let overlaps = others.compactMap(\.subnet).contains { subnet.overlaps($0) }
                || VirtualNetwork.reservedSubnets.contains { subnet.overlaps($0.subnet) }
                || spec.networks.enumerated().contains { j, other in
                    j != i && IPv4Subnet(cidr: other.cidr).map { subnet.overlaps($0) } == true
                }
            if overlaps {
                problem("CONFLICT", path + "/cidr", "Subnet overlaps an existing, planned or reserved network",
                        freeSubnet(avoiding: facts.networks.compactMap(\.subnet) + declaredSubnets))
            }
            let nics = result.vms.flatMap { vm in vm.nics.filter { $0.network == declaration.ref }.map { (vm.name, $0) } }
            // The server takes the highest free address, outside the declared range if one is left there.
            let pool = declaration.dhcpStart.flatMap(IPv4.init).flatMap { start in
                declaration.dhcpEnd.flatMap(IPv4.init).flatMap { start <= $0 ? start...$0 : nil }
            }
            let used = Set(nics.compactMap { $0.1.ip.flatMap(IPv4.init) })
            let hosts = subnet.network.value + 1..<subnet.broadcast.value
            let avoidPool = pool.map { pool in hosts.contains { !used.contains(IPv4($0)) && !pool.contains(IPv4($0)) } } ?? false
            var serverValue = subnet.broadcast.value - 1
            while serverValue > subnet.network.value,
                  used.contains(IPv4(serverValue)) || (avoidPool && pool?.contains(IPv4(serverValue)) == true) { serverValue -= 1 }
            guard serverValue > subnet.network.value else {
                problem("INVALID", path + "/cidr", "No usable address remains for the DHCP server")
                continue
            }
            let server = owned ? existing!.gateway : IPv4(serverValue).description
            result.filled.append("dhcpServer[\(declaration.ref)]=\(server)")
            var ips = Set<IPv4>()
            for (vi, vm) in spec.vms.enumerated() {
                for (ni, nic) in vm.nics.enumerated() where nic.network == declaration.ref {
                    guard let text = nic.ip, let ip = IPv4(text) else { continue }
                    let p = "/vms/\(vi)/nics/\(ni)/ip"
                    if !subnet.contains(ip) || ip == subnet.network || ip == subnet.broadcast || ip.description == server {
                        problem("INVALID", p, "IP must be a usable address in \(subnet), excluding the DHCP server")
                    }
                    if !ips.insert(ip).inserted { problem("INVALID", p, "Duplicate IP on this network") }
                }
            }
            var router = ""
            if let ref = declaration.router {
                if let vm = result.vms.first(where: { $0.name == ref }), let nic = vm.nics.first(where: { $0.network == declaration.ref }) {
                    if let ip = nic.ip { router = ip }
                    else { problem("INVALID", path + "/router", "Router VM requires an IP on this network", "give it an ip") }
                } else { problem("INVALID", path + "/router", "Router must name a VM attached to this network", "attach the router VM and give it an ip") }
            }
            let reservations = nics.compactMap { name, nic in
                nic.ip.map { DHCPReservation(mac: nic.mac, ip: $0, comment: name) }
            }
            if owned, let existing, IPv4(existing.router) != IPv4(router) {
                problem("CONFLICT", path + "/router", "\(declaration.ref) exists with router \(existing.router.isEmpty ? "none" : existing.router); MCP doesn't change existing networks")
            }
            var expected = VirtualNetwork(name: declaration.ref, mode: .guestOnly, gateway: server,
                                          prefixLength: subnet.prefixLength, reservations: reservations, router: router)
            expected.dhcpStart = declaration.dhcpStart.map { IPv4($0)?.description ?? $0 } ?? ""
            expected.dhcpEnd = declaration.dhcpEnd.map { IPv4($0)?.description ?? $0 } ?? ""
            // An alias names a declared VM; its MAC on this network is known before the VM exists.
            for (j, alias) in declaration.dnsAliases.enumerated() {
                let p = path + "/dnsAliases/\(j)"
                guard let nic = result.vms.first(where: { $0.name == alias.vm })?.nics.first(where: { $0.network == declaration.ref }) else {
                    problem("INVALID", p + "/vm", "Must name a declared VM with a NIC on \(declaration.ref)")
                    continue
                }
                if spec.vms.contains(where: { $0.ref == alias.vm && $0.wifi?.uplink == declaration.ref }) {
                    problem("INVALID", p + "/vm", "\(alias.vm)'s NIC there is an uplink and has no address", "another VM")
                }
                // netd answers an alias before a leased name: the build's checks reach peers by lima-<vm>.
                if let key = DNSAlias.key(alias.name), spec.vms.contains(where: { "lima-" + $0.ref == key }) {
                    problem("INVALID", p + "/name", "\(alias.name) would hide a VM's own name", "another name")
                }
                expected.dnsAliases.append(DNSAlias(name: alias.name, mac: nic.mac))
            }
            if owned, let existing {
                if existing.dhcpRange != expected.dhcpRange {
                    problem("CONFLICT", path + "/dhcpStart", "\(declaration.ref) exists with another DHCP range; MCP doesn't change existing networks",
                            existing.dhcpRange.map { "\($0.lowerBound)-\($0.upperBound)" } ?? "none")
                }
                if existing.dnsAliasTable != expected.dnsAliasTable {
                    problem("CONFLICT", path + "/dnsAliases", "\(declaration.ref) exists with other DNS aliases; MCP doesn't change existing networks")
                }
            }
            let network = owned ? existing! : expected
            if owned {
                for reservation in reservations where !network.reservations.contains(where: {
                    DHCPReservation.normalizedMAC($0.mac) == reservation.mac && IPv4($0.ip) == IPv4(reservation.ip)
                }) {
                    problem("CONFLICT", path + "/reservations", "Owned network is missing reservation \(reservation.mac)=\(reservation.ip)")
                }
                // A NIC declared without an address must not have one reserved (made for another declaration).
                for (name, nic) in nics where nic.ip == nil {
                    if let r = network.reservations.first(where: { DHCPReservation.normalizedMAC($0.mac) == nic.mac }),
                       let vi = spec.vms.firstIndex(where: { $0.ref == name }),
                       let ni = spec.vms[vi].nics.firstIndex(where: { $0.network == declaration.ref }) {
                        problem("CONFLICT", "/vms/\(vi)/nics/\(ni)/ip", "\(declaration.ref) reserves \(r.ip) for \(name), declared without an ip", r.ip)
                    }
                }
            }
            // An overlap was already reported above, with a free subnet as the alternative.
            // The declared range and aliases are checked as declared, also against an owned network.
            var errors = expected.validate(against: others)
            if owned { errors += network.validate(against: others).filter { !errors.contains($0) } }
            for error in errors {
                switch error {
                case .overlaps where overlaps: continue
                case .invalidDHCPRange: problem("INVALID", path + "/dhcpStart", validationMessage(error))
                case .invalidDNSAlias: problem("INVALID", path + "/dnsAliases", validationMessage(error))
                default: problem("INVALID", path, validationMessage(error))
                }
            }
            // Counted on the network that will be used: an owned one keeps its other reservations.
            if errors.isEmpty, let shortage = result.leaseShortage(on: network) {
                problem("INVALID", path + (network.hasDHCPRange ? "/dhcpStart" : "/cidr"), shortage, "a wider range, or fixed ips")
            }
            result.networks.append(.init(action: owned ? .unchanged : .create, network: network))
        }
        for (i, vm) in spec.vms.enumerated() where vm.wifi != nil {
            let nics = Set(result.vms[i].nics.map(\.network))
            if let uplink = result.vms[i].wifi?.uplink, let net = result.networks.first(where: { $0.network.name == uplink }), net.network.mode != .guestOnly {
                problem("UNSUPPORTED", "/vms/\(i)/wifi/uplink", "\(uplink) hands out no addresses, which the stations need", "a guestOnly network")
            }
            if let air = vm.wifi?.network, result.uplink(of: air) == nil, let net = result.networks.first(where: { nics.contains($0.network.name) && $0.network.subnet?.overlaps(DeclaredWiFi.subnet) == true }) {
                problem("CONFLICT", "/vms/\(i)/nics", "\(net.network.name) overlaps \(DeclaredWiFi.subnet), which the access point hands out", "a network with another cidr")
            }
        }
        // verifyOutside answered by an alias (declared, or on a network attached to) on a network
        // of a VM that checks it would reach a VM and pass without ever leaving.
        let routed = Set(result.networks.filter { $0.network.routerAddress != nil }.map(\.network.name))
        let probing = Set(result.vms.filter { vm in vm.nics.contains { routed.contains($0.network) && !TopologyPlan.isUplink($0.network, of: vm) } }.flatMap { $0.nics.map(\.network) })
        if let outside = spec.verifyOutside.flatMap(DNSAlias.key),
           let net = result.networks.first(where: { probing.contains($0.network.name) && $0.network.dnsAliasTable[outside] != nil }) {
            problem("INVALID", "/verifyOutside", "\(spec.verifyOutside!) is a DNS alias on \(net.network.name): the outside check would reach a VM",
                    "a host outside")
        }
        let routers = Set(spec.networks.compactMap(\.router))
        let order = { (vm: TopologyPlan.PlannedVM) in routers.contains(vm.name) ? 0 : vm.wifi?.role == .ap ? 1 : 2 }
        result.vms = (0...2).flatMap { place in result.vms.filter { order($0) == place } }
        let memory = result.vms.filter { $0.action == .create }.reduce(Double(facts.runningMemory)) { $0 + Double($1.memoryBytes) }
        // The user's decision of 2026-12-28: one approval per build, none for what is done with the VMs afterwards.
        let reaching = result.vms.filter { $0.action == .create && $0.startsWithUsernet }.map(\.name)
        if !reaching.isEmpty {
            result.approvals.append("NIC 0 on \(reaching.joined(separator: ", ")): reaches the Mac's 127.0.0.1 services, the LAN and the internet")
        }
        if memory > Double(facts.physicalMemory) {
            result.approvals.append("memory: \(memory / 1_073_741_824) GiB exceeds the Mac's \(Double(facts.physicalMemory) / 1_073_741_824) GiB")
        }
        return result
    }

    /// An existing guest-only network new VMs join by DHCP, left as it is: adding a reservation
    /// would save it, which restarts its helper and cuts its VMs off. The user's asks for approval.
    private static func attach(_ declaration: TopologySpec.Network, at i: Int, target: String, facts: PlannerFacts,
                               spec: TopologySpec, result: inout TopologyPlan) {
        let path = "/networks/\(i)"
        func problem(_ code: String, _ path: String, _ message: String, _ alternative: String?) {
            result.problems.append(.init(code: code, path: path, message: message, alternative: alternative))
        }
        guard let network = facts.networks.first(where: { $0.name == target }) else {
            let names = facts.networks.filter(\.servesGuestDHCP).map(\.name)
            problem("INVALID", path + "/existing", "No network named \(target)", names.isEmpty ? nil : names.joined(separator: ", "))
            return
        }
        guard network.servesGuestDHCP else {
            problem("UNSUPPORTED", path + "/existing", "\(target) is a \(network.mode.rawValue) network; only guest-only networks with HanaLima's DHCP can be attached to for now", nil)
            return
        }
        for (vi, vm) in spec.vms.enumerated() {
            for (ni, nic) in vm.nics.enumerated() where nic.network == declaration.ref && nic.ip != nil {
                problem("UNSUPPORTED", "/vms/\(vi)/nics/\(ni)/ip",
                        "A fixed IP on an existing network needs a reservation, and saving one restarts its helper", "leave ip out (DHCP)")
            }
        }
        let joining = result.vms.filter { vm in vm.nics.contains { $0.network == target } }
        guard !joining.isEmpty else {
            problem("INVALID", path, "No VM has a NIC on \(declaration.ref)", "attach a VM to it, or leave it out")
            return
        }
        if let shortage = result.leaseShortage(on: network) { problem("CONFLICT", path + "/existing", shortage, "fewer VMs, or a new network") }
        for vm in joining {
            for nic in vm.nics where nic.network == target {
                // The MAC comes from the VM's name: another VM's NIC or a reservation may hold it.
                let holder = network.reservations.first { DHCPReservation.normalizedMAC($0.mac) == nic.mac }?.ip
                    ?? facts.vms.first { $0.name != vm.name && $0.nics.contains("\(network.socketPath) \(nic.mac)") }?.name
                if let holder {
                    problem("CONFLICT", path + "/existing", "\(vm.name)'s MAC on \(target) is taken (\(holder))", "use another VM ref")
                }
            }
        }
        let theUsers = !facts.ownedNetworks.contains(target)
        if theUsers {
            result.approvals.append("connect \((joining + result.stations(on: target)).map(\.name).joined(separator: ", ")) to \(target), the user's guest-only network")
        }
        result.filled.append("dhcpServer[\(target)]=\(network.gateway)")
        var planned = TopologyPlan.PlannedNetwork(action: .existing, network: network)
        planned.theUsers = theUsers
        result.networks.append(planned)
    }

    /// Why `made` isn't what the declaration asks for, or nil when it is.
    private static func difference(_ made: PlannerFacts.Made?, fingerprint: String, usernet: Bool,
                                   bootstrapUsernet: Bool, group: String?) -> String? {
        guard let made else { return "its settings can't be read" }
        guard let recorded = made.fingerprint else { return "has no record of a declaration it was made from (a copy, or made before that was recorded)" }
        guard recorded == fingerprint else { return "was made from a different declaration (template, sizes, NICs, NIC 0, provisioning, fault disk or Wi-Fi)" }
        // The same declaration: has anyone changed the VM since?
        guard let before = made.madeSettings, let now = made.settings else { return "its settings can't be compared with how it was made" }
        if before != now { return "was changed since it was made (CPUs, memory, disks, driver, NICs, radio, shares or provisioning)" }
        guard made.hasNoShares else { return "shares Mac folders" }
        if made.group?.lowercased() != group?.lowercased() { return "is in group \(made.group ?? "none"), declared \(group ?? "none")" }
        // A bootstrap VM keeps NIC 0 until its first boot is done (apply finishes that).
        if made.usernet != usernet && !(bootstrapUsernet && made.bootstrapPending && made.usernet) {
            return made.usernet ? "NIC 0 is attached now" : "NIC 0 was removed since it was made"
        }
        return nil
    }

    /// Whether a JSON-quoted `text` came out of yq different: runs of backslashes, control characters.
    private static func wasAlteredByYq(_ text: String) -> Bool {
        let bytes = text.utf8
        return bytes.contains(#"\\"#.utf8) || bytes.contains { $0 < 0x20 && !"\n\r\t".utf8.contains($0) }
    }

    /// What a planned VM is made from, as a hash: the same declaration plans the same VM.
    static func fingerprint(_ options: CreateOptions, expressions: [String], bootstrapUsernet: Bool, faultDiskGiB: Int?) -> String {
        let parts = [options.template ?? "", options.cpus.map(String.init) ?? "", options.memoryGiB.map { String($0) } ?? "",
                     options.diskGiB.map { String($0) } ?? "", options.vmType?.rawValue ?? "", "\(options.mountNone)",
                     "\(bootstrapUsernet)"] + expressions
            // Only when declared, so the hashes in ledgers from before stay valid.
            + (faultDiskGiB.map { ["faultDiskGiB=\($0)"] } ?? [])
        return SHA256.hash(data: Data(parts.joined(separator: "\u{1}").utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private static func validationMessage(_ error: VirtualNetwork.ValidationError) -> String {
        switch error {
        case .invalidName: "Invalid network name"
        case .duplicateName: "Duplicate network name"
        case .invalidGateway: "Invalid DHCP server address"
        case .gatewayIsNetworkOrBroadcast: "DHCP server cannot use the network or broadcast address"
        case .invalidPrefixLength: "Prefix length must be /16 through /28"
        case .notPrivate: "Subnet must be private (RFC 1918)"
        case .overlaps: "Subnet overlaps another network or a reserved subnet"
        case .invalidReservation: "Invalid DHCP reservation: check MAC and IP uniqueness and usable addresses"
        case .missingInterface: "Missing bridge interface"
        case .invalidRouter: "Router must be a usable address in the subnet, excluding the DHCP server"
        case .invalidDHCPRange: "Invalid DHCP range: both ends in the subnet, in order, with an address left to lease"
        case .invalidDNSAlias: "Invalid DNS alias: a host name and a unicast MAC, each name once, at most 64"
        }
    }

    /// A VM name MCP accepts: what a declaration's ref may be.
    public static func isValidVMName(_ name: String) -> Bool { validName(name, limit: 76) && CreateOptions.isValidName(name) }

    private static func validName(_ name: String, limit: Int) -> Bool {
        !name.isEmpty && name.count <= limit && name.wholeMatch(of: /[a-z][a-z0-9-]*/) != nil && !name.hasSuffix("-")
    }

    private static func mac(vm: String, network: String) -> String {
        let bytes = SHA256.hash(data: Data((vm + "/" + network).utf8)).prefix(3)
        return "52:55:55:" + bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    private static func freeName(_ name: String, avoiding taken: Set<String>, limit: Int) -> String {
        var suffix = 2
        while true {
            let tail = "-\(suffix)"
            let candidate = String(name.prefix(limit - tail.count)).trimmingCharacters(in: CharacterSet(charactersIn: "-")) + tail
            if !taken.contains(candidate) { return candidate }
            suffix += 1
        }
    }

    private static func freeSubnet(avoiding subnets: [IPv4Subnet]) -> String? {
        let taken = subnets + VirtualNetwork.reservedSubnets.map(\.subnet)
        let candidates = (20...255).map { "10.\($0).0.0/24" } + (210...254).map { "192.168.\($0).0/24" }
        return candidates.first { cidr in
            guard let candidate = IPv4Subnet(cidr: cidr) else { return false }
            return !taken.contains { candidate.overlaps($0) }
        }
    }

    private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var next = [i + 1]
            for (j, y) in b.enumerated() { next.append(min(next[j] + 1, row[j + 1] + 1, row[j] + (x == y ? 0 : 1))) }
            row = next
        }
        return row[b.count]
    }
}
