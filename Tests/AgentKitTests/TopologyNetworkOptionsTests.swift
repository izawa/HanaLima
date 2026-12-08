import Foundation
import Testing
import AgentKit
import LimaKit
import MCPKit
import NetworkKit

// Declared DHCP ranges, DNS aliases and guestOnlyL2 networks.

private func facts() -> PlannerFacts {
    .init(vms: [], networks: [], ownedNetworks: [],
          templates: [.init(name: "ubuntu-26.04")],
          physicalMemory: 16 * 1_073_741_824, runningMemory: 0, hasDriver: true)
}

private func lab(start: String? = "10.30.0.100", end: String? = "10.30.0.199",
                 aliases: [TopologySpec.Network.Alias] = [.init(name: "api.example.com", vm: "api")]) -> TopologySpec {
    .init(defaults: .init(template: "ubuntu-26.04"),
          networks: [.init(ref: "lab", mode: "guestOnly", cidr: "10.30.0.0/24", dhcpStart: start, dhcpEnd: end, dnsAliases: aliases)],
          vms: [.init(ref: "api", nics: [.init(network: "lab")]),
                .init(ref: "client", nics: [.init(network: "lab", ip: "10.30.0.50")])])
}

private func bench() -> TopologySpec {
    .init(defaults: .init(template: "ubuntu-26.04"),
          networks: [.init(ref: "bench", mode: "guestOnlyL2")],
          vms: [.init(ref: "server", nics: [.init(network: "bench")]), .init(ref: "client", nics: [.init(network: "bench")])])
}

@Test func rangeAndAliasesAreDecoded() throws {
    let json = try MCPKit.JSONValue.parse(#"""
    {"networks":[{"ref":"lab","mode":"guestOnly","cidr":"10.30.0.0/24","dhcpStart":"10.30.0.100","dhcpEnd":"10.30.0.199",
                  "dnsAliases":[{"name":"api.example.com","vm":"api"}]},
                 {"ref":"bench","mode":"guestOnlyL2"}],
     "vms":[{"ref":"api","nics":[{"network":"lab"},{"network":"bench"}]}]}
    """#)
    let decoded = TopologySpec.decode(json)
    #expect(decoded.problems.isEmpty)
    let spec = try #require(decoded.spec)
    #expect(spec.networks[0].dnsAliases == [.init(name: "api.example.com", vm: "api")])
    #expect(spec.networks[0].dhcpEnd == "10.30.0.199")
    #expect(spec.networks[1].isL2 && spec.networks[1].cidr.isEmpty)
    #expect(TopologySpec.decode(["networks": [["ref": "n", "mode": "guestOnly", "cidr": "10.30.0.0/24",
                                               "dnsAliases": [["name": "a", "extra": 1]]]]])
        .problems.contains { $0.path == "/networks/0/dnsAliases/0/extra" })
    #expect(TopologySpec.decode(["networks": [["ref": "n", "mode": "guestOnly"]]]).problems.contains { $0.path == "/networks/0/cidr" })
}

@Test func aRangeAndAliasesArePlannedOntoTheNetwork() throws {
    let plan = TopologyPlanner.plan(lab(), facts: facts())
    #expect(plan.problems.isEmpty)
    let network = try #require(plan.networks.first?.network)
    #expect(network.dhcpRange == IPv4("10.30.0.100")!...IPv4("10.30.0.199")!)
    // The alias's MAC is the one the VM is created with.
    let apiMAC = try #require(plan.vms.first { $0.name == "api" }?.nics.first?.mac)
    #expect(network.dnsAliases == [DNSAlias(name: "api.example.com", mac: apiMAC)])
    #expect(network.reservations.map(\.ip) == ["10.30.0.50"])  // outside the range is fine
    let text = plan.text(planID: "p1", expires: .distantFuture)
    #expect(text.contains("range=10.30.0.100-10.30.0.199 aliases=api.example.com→api"))
}

@Test func rangesAndAliasesAreChecked() {
    func problems(_ spec: TopologySpec) -> [PlanProblem] { TopologyPlanner.plan(spec, facts: facts()).problems }
    #expect(problems(lab(end: nil)).contains { $0.path == "/networks/0/dhcpEnd" })
    #expect(problems(lab(start: "10.30.0.199", end: "10.30.0.100")).contains { $0.path == "/networks/0/dhcpStart" })
    #expect(problems(lab(start: "10.31.0.100", end: "10.31.0.199")).contains { $0.path == "/networks/0/dhcpStart" })
    // One address for two NICs without an ip.
    var spec = lab(start: "10.30.0.100", end: "10.30.0.100")
    spec.vms[1].nics[0].ip = nil
    #expect(problems(spec).contains { $0.path == "/networks/0/dhcpStart" && $0.message.contains("only 1 are left") })
    #expect(problems(lab(aliases: [.init(name: "x", vm: "nobody")])).contains { $0.path == "/networks/0/dnsAliases/0/vm" })
    #expect(problems(lab(aliases: [.init(name: "lima-client", vm: "api")])).contains { $0.path == "/networks/0/dnsAliases/0/name" })
    #expect(problems(lab(aliases: [.init(name: "bad_name", vm: "api")])).contains { $0.path == "/networks/0/dnsAliases" })
    #expect(problems(lab(aliases: [.init(name: "a", vm: "api"), .init(name: "A", vm: "client")]))
        .contains { $0.path == "/networks/0/dnsAliases" })
    // An existing network is used as it is.
    let attach = TopologySpec(networks: [.init(ref: "lab", existing: "lab", dhcpStart: "10.30.0.100", dhcpEnd: "10.30.0.199")],
                              vms: [.init(ref: "a", nics: [.init(network: "lab")])])
    #expect(problems(attach).contains { $0.path == "/networks/0/dhcpStart" && $0.message.contains("existing alone") })
}

@Test func anOwnedNetworkMustMatchItsRangeAndAliases() throws {
    let made = try #require(TopologyPlanner.plan(lab(), facts: facts()).networks.first?.network)
    var f = facts()
    f.networks = [made]
    f.ownedNetworks = ["lab"]
    #expect(TopologyPlanner.plan(lab(), facts: f).problems.isEmpty)
    #expect(TopologyPlanner.plan(lab(start: nil, end: nil), facts: f).problems.contains {
        $0.code == "CONFLICT" && $0.path == "/networks/0/dhcpStart" && $0.alternative == "10.30.0.100-10.30.0.199" })
    // Aliases left out of the declaration but still on the network don't match either.
    #expect(TopologyPlanner.plan(lab(aliases: []), facts: f).problems.contains { $0.code == "CONFLICT" && $0.path == "/networks/0/dnsAliases" })
    #expect(TopologyPlanner.plan(lab(aliases: [.init(name: "api.example.com", vm: "client")]), facts: f)
        .problems.contains { $0.path == "/networks/0/dnsAliases" })
}

@Test func anL2NetworkIsPlannedWithoutAddresses() throws {
    let plan = TopologyPlanner.plan(bench(), facts: facts())
    #expect(plan.problems.isEmpty)
    let network = try #require(plan.networks.first?.network)
    #expect(network.mode == .guestOnlyL2 && network.subnet == nil)
    #expect(!plan.filled.contains { $0.hasPrefix("dhcpServer") })
    let text = plan.text(planID: "p1", expires: .distantFuture)
    #expect(text.contains("guestOnlyL2 (switch only"))
    #expect(text.contains("nics=bench:l2"))
    #expect(!text.contains("dhcp=192.168.200.1"))
    #expect(TopologyVerification.scripts(for: plan).isEmpty)
    // Its unused defaults don't overlap a later network.
    var both = bench()
    both.networks.append(.init(ref: "lab", mode: "guestOnly", cidr: "192.168.200.0/24"))
    #expect(TopologyPlanner.plan(both, facts: facts()).problems.isEmpty)
    var f = facts()
    f.networks = [network]
    f.ownedNetworks = ["bench"]
    #expect(TopologyPlanner.plan(bench(), facts: f).networks.first?.action == .unchanged)
    var guestOnly = bench()
    guestOnly.networks[0] = .init(ref: "bench", mode: "guestOnly", cidr: "10.30.0.0/24")
    #expect(TopologyPlanner.plan(guestOnly, facts: f).problems.contains { $0.code == "CONFLICT" && $0.path == "/networks/0/mode" })
}

@Test func anL2NetworkRefusesAddressingAndTheGateway() {
    func problems(_ spec: TopologySpec) -> [PlanProblem] { TopologyPlanner.plan(spec, facts: facts()).problems }
    var spec = bench()
    spec.networks[0].cidr = "10.30.0.0/24"
    spec.networks[0].dnsAliases = [.init(name: "a", vm: "server")]
    #expect(Set(problems(spec).map(\.path)).isSuperset(of: ["/networks/0/cidr", "/networks/0/dnsAliases"]))
    spec = bench()
    spec.vms[0].nics[0].ip = "10.30.0.1"
    #expect(problems(spec).contains { $0.path == "/vms/0/nics/0/ip" })
    spec = bench()
    spec.vms[0].gatewayAllow = ["*"]
    #expect(problems(spec).contains { $0.code == "UNSUPPORTED" && $0.path == "/vms/0/gateway" })
    spec = bench()
    spec.verifyOutside = "example.com"
    #expect(problems(spec).contains { $0.path == "/verifyOutside" })
    // A VM on both kinds keeps the checks of the guestOnly one.
    var mixed = lab(aliases: [])
    mixed.networks.append(.init(ref: "bench", mode: "guestOnlyL2"))
    mixed.vms[0].nics.append(.init(network: "bench"))
    let plan = TopologyPlanner.plan(mixed, facts: facts())
    #expect(plan.problems.isEmpty)
    #expect(TopologyVerification.scripts(for: plan)["api"]?.checks.map(\.id) == ["peer:client"])
}

@Test func reviewedEdgesOfRangesAndAliases() throws {
    // The automatic server stays out of a range at the top of the subnet.
    var top = lab(start: "10.30.0.254", end: "10.30.0.254", aliases: [])
    top.vms[1].nics[0].ip = "10.30.0.50"
    let plan = TopologyPlanner.plan(top, facts: facts())
    #expect(plan.problems.isEmpty)
    #expect(plan.networks.first?.network.gateway == "10.30.0.253")
    // An alias may not stand in for the outside host.
    var outside = lab(aliases: [.init(name: "Example.com.", vm: "api")])
    outside.verifyOutside = "example.com"
    outside.networks[0].router = "client"
    outside.vms[1].gatewayAllow = ["*"]
    #expect(TopologyPlanner.plan(outside, facts: facts()).problems.contains {
        $0.path == "/verifyOutside" && $0.message.contains("DNS alias") })
    // An owned network is held to the declaration's own checks and capacity.
    let made = try #require(TopologyPlanner.plan(lab(start: "10.30.0.100", end: "10.30.0.100"), facts: facts()).networks.first?.network)
    var f = facts()
    f.networks = [made]
    f.ownedNetworks = ["lab"]
    var two = lab(start: "10.30.0.100", end: "10.30.0.100")
    two.vms[1].nics[0].ip = nil
    #expect(TopologyPlanner.plan(two, facts: f).problems.contains { $0.message.contains("only 1 are left") })
    let dup = lab(aliases: [.init(name: "a", vm: "api"), .init(name: "A", vm: "api")])
    let withDup = try #require(TopologyPlanner.plan(lab(aliases: [.init(name: "a", vm: "api")]), facts: facts()).networks.first?.network)
    f.networks = [withDup]
    #expect(TopologyPlanner.plan(dup, facts: f).problems.contains { $0.path == "/networks/0/dnsAliases" })
    // An L2-only plan doesn't ask for verifyOutside.
    let text = TopologyPlanner.plan(bench(), facts: facts()).text(planID: "p1", expires: .distantFuture)
    #expect(text.contains("connection (guestOnlyL2") && !text.contains("give verifyOutside"))
}

@Test func emptyRangeEndsAndUnrelatedAliasesForTheOutsideCheck() {
    #expect(TopologyPlanner.plan(lab(start: "", end: ""), facts: facts()).problems.contains { $0.path == "/networks/0/dhcpStart" })
    // An alias on a network none of the probing VMs is on doesn't stand in for the outside host.
    var spec = lab(aliases: [.init(name: "example.com", vm: "api")])
    spec.networks.append(.init(ref: "wan", mode: "guestOnly", cidr: "10.31.0.0/24", router: "gw"))
    spec.vms.append(.init(ref: "gw", nics: [.init(network: "wan", ip: "10.31.0.1")], gatewayAllow: ["*"]))
    spec.verifyOutside = "example.com"
    #expect(!TopologyPlanner.plan(spec, facts: facts()).problems.contains { $0.path == "/verifyOutside" })
}
