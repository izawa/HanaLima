import CryptoKit
import Foundation
import Testing
@testable import AgentKit
import LimaKit
import MCPKit
import NetworkKit

private func facts() -> PlannerFacts {
    .init(vms: [], networks: [], ownedNetworks: [],
          templates: [.init(name: "default", resolvedImage: "ubuntu-26.04"), .init(name: "ubuntu-26.04"),
                      .init(name: "alpine", resolvedImage: "alpine-3.24"), .init(name: "alpine-3.24")],
          physicalMemory: 16 * 1_073_741_824, runningMemory: 0, hasDriver: true)
}

private func trial(bootstrap: Bool = true) -> TopologySpec {
    .init(group: "small-lab", defaults: .init(template: "alpine", cpus: 1, memoryGiB: 1, diskGiB: 10, usernet: false),
          networks: [.init(ref: "inner", mode: "guestOnly", cidr: "10.20.0.0/24", router: "router")],
          vms: [.init(ref: "client1", bootstrapUsernet: bootstrap, nics: [.init(network: "inner")]),
                .init(ref: "router", usernet: true, nics: [.init(network: "inner", ip: "10.20.0.1")], gatewayAllow: ["*", "example.com"]),
                .init(ref: "client2", bootstrapUsernet: bootstrap, nics: [.init(network: "inner", ip: "10.20.0.3")])],
          assumptions: [.init(path: "/defaults", reason: "Small lab")])
}

@Test func decodeValidDeclaration() throws {
    let json = try MCPKit.JSONValue.parse(#"""
    {"group":"small-lab","defaults":{"template":"alpine","cpus":1,"memoryGiB":1,"diskGiB":10,"usernet":false},
     "networks":[{"ref":"inner","mode":"guestOnly","cidr":"10.20.0.0/24","router":"router"}],
     "vms":[{"ref":"router","usernet":true,"nics":[{"network":"inner","ip":"10.20.0.1"}],"gateway":{"allow":["*"]}},
            {"ref":"client","bootstrapUsernet":true,"nics":[{"network":"inner"}]}],
     "assumptions":[{"path":"/defaults","reason":"Small lab"}]}
    """#)
    let decoded = TopologySpec.decode(json)
    #expect(decoded.problems.isEmpty)
    let spec = try #require(decoded.spec)
    #expect(spec.defaults.cpus == 1)
    #expect(spec.vms[1].bootstrapUsernet)
    #expect(spec.vms[0].gatewayAllow == ["*"])
    #expect(TopologyPlanner.plan(spec, facts: facts()).problems.isEmpty)
}

@Test(arguments: [
    (#"{"x/y~z":1}"#, "/x~1y~0z"),
    (#"{"defaults":{"extra":true}}"#, "/defaults/extra"),
    (#"{"networks":[{"ref":"n","mode":"guestOnly","cidr":"10.20.0.0/24","extra":1}]}"#, "/networks/0/extra"),
    (#"{"vms":[{"ref":"a","extra":1}]}"#, "/vms/0/extra"),
    (#"{"vms":[{"ref":"a","nics":[{"network":"n","extra":1}]}]}"#, "/vms/0/nics/0/extra"),
    (#"{"vms":[{"ref":"a","gateway":{"allow":[],"extra":1}}]}"#, "/vms/0/gateway/extra"),
    (#"{"assumptions":[{"path":"/a","reason":"b","extra":1}]}"#, "/assumptions/0/extra")
]) func decodeUnknownKeys(input: String, path: String) throws {
    let result = TopologySpec.decode(try MCPKit.JSONValue.parse(input))
    #expect(result.spec == nil)
    #expect(result.problems.contains { $0.code == "INVALID" && $0.path == path })
}

@Test(arguments: [
    ("[]", ""), (#"{"group":null}"#, "/group"), (#"{"defaults":[]}"#, "/defaults"),
    (#"{"defaults":{"cpus":1.5}}"#, "/defaults/cpus"), (#"{"defaults":{"memoryGiB":"1"}}"#, "/defaults/memoryGiB"),
    (#"{"defaults":{"diskGiB":true}}"#, "/defaults/diskGiB"), (#"{"defaults":{"usernet":1}}"#, "/defaults/usernet"),
    (#"{"networks":{}}"#, "/networks"), (#"{"networks":[{}]}"#, "/networks/0/ref"),
    (#"{"vms":[{"ref":1}]}"#, "/vms/0/ref"), (#"{"vms":[{"ref":"a","bootstrapUsernet":"true"}]}"#, "/vms/0/bootstrapUsernet"),
    (#"{"vms":[{"ref":"a","nics":{}}]}"#, "/vms/0/nics"),
    (#"{"vms":[{"ref":"a","nics":[{"network":"n","ip":1}]}]}"#, "/vms/0/nics/0/ip"),
    (#"{"vms":[{"ref":"a","gateway":{"allow":[true]}}]}"#, "/vms/0/gateway/allow/0"),
    (#"{"vms":[{"ref":"a","bootScript":false}]}"#, "/vms/0/bootScript"),
    (#"{"assumptions":[{"path":false,"reason":"a"}]}"#, "/assumptions/0/path")
]) func decodeTypes(input: String, path: String) throws {
    let result = TopologySpec.decode(try MCPKit.JSONValue.parse(input))
    #expect(result.spec == nil)
    #expect(result.problems.contains { $0.code == "INVALID" && $0.path == path })
}

@Test func decodeLimitsAndMode() {
    let tooManyVMs = MCPKit.JSONValue.object(["vms": .array((0..<17).map { .object(["ref": .string("vm\($0)")]) })])
    #expect(TopologySpec.decode(tooManyVMs).problems.contains { $0.path == "/vms" })
    let tooManyNetworks = MCPKit.JSONValue.object(["networks": .array((0..<5).map {
        .object(["ref": .string("net\($0)"), "mode": "guestOnly", "cidr": "10.20.0.0/24"])
    })])
    #expect(TopologySpec.decode(tooManyNetworks).problems.contains { $0.path == "/networks" })
    #expect(TopologySpec.decode(["vms": [["ref": "a", "usernet": false]]]).problems.contains { $0.path == "/vms/0/nics" })
    #expect(TopologySpec.decode(["vms": [["ref": "a", "usernet": true]]]).problems.isEmpty)
    let mode = TopologySpec.decode(["networks": [["ref": "n", "mode": "bridged", "cidr": "10.20.0.0/24"]]])
    #expect(mode.problems.contains { $0.code == "UNSUPPORTED" && $0.alternative == "guestOnly or guestOnlyL2; bridges and other modes are made in the app" })
    #expect(TopologySpec.decode(["defaults": ["cpus": 0, "memoryGiB": -1, "diskGiB": 0]]).problems.count == 3)
}

@Test func trialRequiresExplicitBootstrap() {
    let plan = TopologyPlanner.plan(trial(bootstrap: false), facts: facts())
    #expect(plan.problems.count == 2)
    #expect(plan.problems.allSatisfy { $0.code == "UNSUPPORTED" && $0.path.hasSuffix("/bootstrapUsernet") })
    #expect(plan.problems.allSatisfy { $0.alternative?.contains("ubuntu-26.04") == true })
    #expect(plan.vms.count == 3)
    #expect(plan.networks.count == 1)
}

/// Without the one a build that gives a new VM NIC 0 always asks.
func otherApprovals(_ plan: TopologyPlan) -> [String] { plan.approvals.filter { !$0.hasPrefix("NIC 0 on ") } }

@Test func aBuildAsksOnceForTheNewVMsWithNIC0() throws {
    let plan = TopologyPlanner.plan(trial(), facts: facts())
    #expect(plan.approvals == ["NIC 0 on router, client1, client2: reaches the Mac's 127.0.0.1 services, the LAN and the internet"])
    // Two of them only boot once with it.
    #expect(plan.vms.map(\.startsWithUsernet) == [true, true, true])
    #expect(plan.vms.map(\.keepsUsernet) == [true, false, false])
    // Nothing new, nothing to ask.
    var f = facts()
    f.networks = plan.networks.map(\.network); f.ownedNetworks = ["inner"]
    f.vms = plan.vms.map { made($0) }
    let again = TopologyPlanner.plan(trial(), facts: f)
    #expect(again.vms.allSatisfy { $0.action == .unchanged } && again.approvals.isEmpty, "\(again.problems)")
}

@Test func trialReadyAndDeterministic() throws {
    let plan = TopologyPlanner.plan(trial(), facts: facts())
    #expect(plan.problems.isEmpty)
    #expect(otherApprovals(plan).isEmpty)
    #expect(plan.vms.map(\.name) == ["router", "client1", "client2"])
    #expect(plan == TopologyPlanner.plan(trial(), facts: facts()))
    let network = try #require(plan.networks.first?.network)
    #expect(network.gateway == "10.20.0.254")
    #expect(network.router == "10.20.0.1")
    #expect(network.reservations.count == 2)
    #expect(network.validate(against: []).isEmpty)
    #expect(network.reservations.first { $0.comment == "router" }?.ip == "10.20.0.1")
    #expect(plan.filled.contains("dhcpServer[inner]=10.20.0.254"))
    #expect(plan.filled.contains("shares=none"))
    for vm in plan.vms {
        #expect(vm.template == "alpine-3.24")
        #expect(vm.options.template == vm.template)
        #expect(vm.options.mountNone && vm.options.vmType == .hanalima)
        let nic = try #require(vm.nics.first)
        let digest = SHA256.hash(data: Data((vm.name + "/inner").utf8))
        #expect(nic.mac == "52:55:55:" + digest.prefix(3).map { String(format: "%02x", $0) }.joined(separator: ":"))
        let expression = try #require(vm.options.setExpressions.first { $0.hasPrefix(".networks += ") })
        let entries = try MCPKit.JSONValue.parse(String(expression.dropFirst(".networks += ".count)))
        #expect(entries.arrayValue?.first?["macAddress"]?.stringValue == nic.mac)
        #expect(entries.arrayValue?.first?["socket"]?.stringValue == network.socketPath)
        #expect(!vm.options.setExpressions.contains(".vmOpts.hanalima.usernet = false"))
    }
    let router = try #require(plan.vms.first)
    let entries = try provisionEntries(router)
    #expect(entries.first?["content"]?.stringValue == "*\nexample.com\n")
    #expect(entries.first?["path"]?.stringValue == "/etc/hanalima/gateway.conf")
    #expect(entries.count == ProvisionExamples.example(.gateway).entries.count)
    #expect(entries.last?["script"]?.stringValue == ProvisionExamples.example(.gateway).entries.last?.script)
}

@Test func conflictsAndAlternatives() throws {
    var f = facts()
    f.networks = [.init(name: "taken", gateway: "10.20.0.1")]
    let overlap = TopologyPlanner.plan(trial(), facts: f)
    let p = try #require(overlap.problems.first { $0.code == "CONFLICT" && $0.path == "/networks/0/cidr" })
    #expect(p.alternative == "10.21.0.0/24")
    #expect(!IPv4Subnet(cidr: p.alternative!)!.overlaps(f.networks[0].subnet!))
    var spec = trial()
    spec.networks[0].cidr = "10.20.0.0/8"
    #expect(TopologyPlanner.plan(spec, facts: facts()).problems.contains { $0.code == "UNSUPPORTED" && $0.alternative == "10.20.0.0/16" })
    f = facts()
    f.vms = [.init(name: "router", id: nil, ownedByMCP: false), .init(name: "router-2", id: nil, ownedByMCP: false)]
    #expect(TopologyPlanner.plan(trial(), facts: f).problems.contains { $0.code == "CONFLICT" && $0.message == "name taken" && $0.alternative == "router-3" })
}

/// What `facts()` would say about a VM MCP made from `vm` (and still as made).
private func made(_ vm: TopologyPlan.PlannedVM, usernet: Bool? = nil, group: String? = "small-lab",
                  bootstrapPending: Bool = false) -> PlannerFacts.ExistingVM {
    // A bootstrap VM's build removed NIC 0 after its first boot.
    let usesUsernet = usernet ?? !(vm.bootstrapUsernet || vm.options.setExpressions.contains(".vmOpts.hanalima.usernet = false"))
    return .init(name: vm.name, id: UUID(), ownedByMCP: true,
                 made: .init(fingerprint: vm.fingerprint, madeSettings: "s1", settings: "s1", usernet: usesUsernet,
                             group: group, bootstrapPending: bootstrapPending))
}

@Test func anExistingVMIsReusedOnlyForTheSameDeclaration() throws {
    let first = TopologyPlanner.plan(trial(), facts: facts())
    var f = facts()
    f.vms = first.vms.map { made($0) }
    let network = try #require(first.networks.first?.network)
    f.networks = [network]
    f.ownedNetworks = ["inner"]
    let replay = TopologyPlanner.plan(trial(), facts: f)
    #expect(replay.problems.isEmpty)
    #expect(replay.vms.allSatisfy { $0.action == .unchanged })
    #expect(replay.networks.first?.action == .unchanged && replay.networks.first?.network == network)

    // A bootstrap VM interrupted before NIC 0 came off is still the same VM: apply finishes it.
    f.vms[1] = made(first.vms[1], usernet: true, bootstrapPending: true)
    #expect(TopologyPlanner.plan(trial(), facts: f).problems.isEmpty)
    // Once it was done, a NIC 0 attached again is a person's change, not left to finish.
    f.vms[1] = made(first.vms[1], usernet: true)
    #expect(TopologyPlanner.plan(trial(), facts: f).problems.contains { $0.message.contains("NIC 0 is attached now") })
    f.vms[1] = made(first.vms[1])

    // A different declaration for the same name: the template, a size, the gateway's allow list.
    for change in [{ (s: inout TopologySpec) in s.vms[1].template = "ubuntu-26.04" },
                   { s in s.defaults.cpus = 2 },
                   { s in s.vms[1].gatewayAllow = ["*"] }] {
        var spec = trial()
        change(&spec)
        let plan = TopologyPlanner.plan(spec, facts: f)
        #expect(plan.problems.contains { $0.code == "CONFLICT" && $0.message.contains("different declaration")
            && $0.alternative?.contains("delete router") == true }, "\(plan.problems)")
    }

    // The same declaration, but the VM was changed since (by a person) or made before the record.
    var changed = f
    changed.vms[0].made?.settings = "s2"
    #expect(TopologyPlanner.plan(trial(), facts: changed).problems.contains { $0.message.contains("was changed since it was made") })
    changed = f
    changed.vms[0].made?.madeSettings = nil
    #expect(TopologyPlanner.plan(trial(), facts: changed).problems.contains { $0.message.contains("can't be compared") })
    changed = f
    changed.vms[0].made?.usernet = false  // the router keeps NIC 0
    #expect(TopologyPlanner.plan(trial(), facts: changed).problems.contains { $0.message.contains("NIC 0 was removed") })
    changed = f
    changed.vms[0].made?.fingerprint = nil
    #expect(TopologyPlanner.plan(trial(), facts: changed).problems.contains { $0.message.contains("no record of a declaration") })
    changed = f
    changed.vms[0].made?.group = "Small-Lab"  // a group's spelling changed: the same group
    #expect(TopologyPlanner.plan(trial(), facts: changed).problems.isEmpty)
    var regrouped = trial()
    regrouped.group = "other-lab"
    #expect(TopologyPlanner.plan(regrouped, facts: f).problems.contains { $0.message.contains("is in group small-lab") })
    var ungrouped = trial()
    ungrouped.group = nil
    #expect(TopologyPlanner.plan(ungrouped, facts: f).problems.contains { $0.message.contains("declared none") })
    var unloaded = f
    unloaded.templates = []  // the list failed to load: not a different declaration
    #expect(TopologyPlanner.plan(trial(), facts: unloaded).problems.contains { $0.message.contains("can't be resolved now") })
    var flipped = trial()
    flipped.vms[0].usernet = true  // with bootstrapUsernet: refused for an existing VM too
    #expect(TopologyPlanner.plan(flipped, facts: f).problems.contains { $0.path == "/vms/0/bootstrapUsernet" })
}

@Test func anExistingNetworkIsReusedOnlyAsDeclared() throws {
    let first = TopologyPlanner.plan(trial(), facts: facts())
    let network = try #require(first.networks.first?.network)
    var f = facts()
    f.networks = [network]
    f.ownedNetworks = ["inner"]
    #expect(TopologyPlanner.plan(trial(), facts: f).problems.isEmpty)  // the network made, no VM yet

    var spec = trial()
    spec.networks[0].cidr = "10.21.0.0/24"
    spec.vms[1].nics[0].ip = "10.21.0.1"
    spec.vms[2].nics[0].ip = "10.21.0.3"
    #expect(TopologyPlanner.plan(spec, facts: f).problems.contains { $0.path == "/networks/0/cidr" && $0.alternative == "10.20.0.0/24" })
    spec = trial()
    spec.networks[0].router = nil
    #expect(TopologyPlanner.plan(spec, facts: f).problems.contains { $0.path == "/networks/0/router" })
    spec = trial()
    spec.vms[2].nics[0].ip = nil  // client2's reserved address, now declared without one
    #expect(TopologyPlanner.plan(spec, facts: f).problems.contains {
        $0.path == "/vms/2/nics/0/ip" && $0.message.contains("declared without an ip") && $0.alternative == "10.20.0.3" })
    f.networks[0].reservations.removeAll()
    #expect(TopologyPlanner.plan(trial(), facts: f).problems.contains { $0.code == "CONFLICT" && $0.message.contains("missing reservation") })
    f.ownedNetworks = []
    #expect(TopologyPlanner.plan(trial(), facts: f).problems.contains { $0.code == "CONFLICT" && $0.path == "/networks/0/ref" })
}

@Test func memoryApprovalCountsOnlyCreates() {
    var f = facts()
    f.physicalMemory = 4 * 1_073_741_824
    f.runningMemory = 2 * 1_073_741_824
    let plan = TopologyPlanner.plan(trial(), facts: f)
    #expect(plan.problems.isEmpty)
    #expect(otherApprovals(plan).count == 1)
    #expect(otherApprovals(plan)[0].hasPrefix("memory: "))
    f.vms = TopologyPlanner.plan(trial(), facts: facts()).vms.filter { $0.name == "router" }.map { made($0) }
    #expect(otherApprovals(TopologyPlanner.plan(trial(), facts: f)).isEmpty)
    let defaults = TopologyPlanner.plan(.init(vms: [.init(ref: "a")]), facts: f)
    #expect(defaults.vms.first?.memoryBytes == Int64(4_294_967_296))
    #expect(otherApprovals(defaults).count == 1)
}

@Test func invalidReferencesAndAddresses() {
    var spec = trial()
    spec.vms[0].nics = [.init(network: "missing")]
    spec.vms[2].nics[0].ip = "10.20.0.1"
    var plan = TopologyPlanner.plan(spec, facts: facts())
    #expect(plan.problems.contains { $0.path == "/vms/0/nics/0/network" })
    #expect(plan.problems.contains { $0.message == "Duplicate IP on this network" })
    spec = trial()
    spec.vms[1].nics[0].ip = nil
    plan = TopologyPlanner.plan(spec, facts: facts())
    #expect(plan.problems.contains { $0.path == "/networks/0/router" && $0.alternative == "give it an ip" })
    spec = trial()
    spec.vms[2].nics[0].ip = "10.20.0.254"
    plan = TopologyPlanner.plan(spec, facts: facts())
    #expect(plan.problems.isEmpty)
    #expect(plan.networks.first?.network.gateway == "10.20.0.253")
    for ip in ["10.20.0.0", "10.20.0.255", "10.21.0.1", "invalid"] {
        spec.vms[2].nics[0].ip = ip
        #expect(TopologyPlanner.plan(spec, facts: facts()).problems.contains { $0.path == "/vms/2/nics/0/ip" })
    }
}

@Test func usernetRulesAndDefaults() {
    var f = facts()
    f.hasDriver = false
    #expect(TopologyPlanner.plan(trial(), facts: f).problems.contains { $0.code == "UNSUPPORTED" && $0.path == "/vms/0/usernet" })
    var spec = trial()
    spec.vms[1].bootstrapUsernet = true
    #expect(TopologyPlanner.plan(spec, facts: facts()).problems.contains { $0.code == "INVALID" && $0.path == "/vms/1/bootstrapUsernet" })
    spec.vms[1].bootstrapUsernet = false
    spec.vms[1].usernet = false
    #expect(TopologyPlanner.plan(spec, facts: facts()).problems.contains { $0.code == "UNSUPPORTED" && $0.path == "/vms/1/gateway" })
    spec.defaults.template = "ubuntu-26.04"
    spec.vms[0].bootstrapUsernet = false
    let vm = TopologyPlanner.plan(spec, facts: facts()).vms.first { $0.name == "client1" }
    #expect(vm?.options.setExpressions.contains(".vmOpts.hanalima.usernet = false") == true)
    let defaults = TopologyPlanner.plan(.init(vms: [.init(ref: "plain")]), facts: facts())
    #expect(defaults.problems.isEmpty)
    #expect(defaults.vms[0].options.cpus == nil)
    #expect(defaults.vms[0].template == "ubuntu-26.04")
}

@Test func namesDuplicatesAndNetworkValidation() {
    var spec = trial()
    spec.group = String(repeating: "a", count: 41)
    spec.vms[0].ref = "Bad_name"
    spec.networks[0].ref = "bad-"
    let invalid = TopologyPlanner.plan(spec, facts: facts())
    #expect(invalid.problems.contains { $0.path == "/group" })
    #expect(invalid.problems.contains { $0.path == "/vms/0/ref" })
    #expect(invalid.problems.contains { $0.path == "/networks/0/ref" })
    spec = trial()
    spec.vms.append(spec.vms[0])
    spec.networks.append(spec.networks[0])
    #expect(TopologyPlanner.plan(spec, facts: facts()).problems.filter { $0.message.hasPrefix("Duplicate") }.count >= 2)
    spec = trial()
    spec.networks[0].cidr = "192.168.5.0/24"
    #expect(TopologyPlanner.plan(spec, facts: facts()).problems.contains { $0.code == "CONFLICT" && $0.path == "/networks/0/cidr" })
    spec.networks[0].cidr = "8.8.8.0/24"
    #expect(TopologyPlanner.plan(spec, facts: facts()).problems.contains { $0.code == "INVALID" && $0.path == "/networks/0/cidr" })
}

@Test func textAndFingerprint() {
    let plan = TopologyPlanner.plan(trial(), facts: facts())
    let date = Date(timeIntervalSince1970: 0)
    let text = plan.text(planID: "p1", expires: date)
    #expect(text.hasPrefix("plan p1\tready\texpires=1970-01-01T00:00:00Z\naction\ttarget\tdetail\ncreate\tinner\tguestOnly 10.20.0.0/24 router=10.20.0.1 dhcp=10.20.0.254"))
    #expect(text.contains("create\trouter\talpine-3.24 1cpu 1GiB nics=inner:10.20.0.1 usernet=on gateway"))
    #expect(text.contains("nics=inner:dhcp usernet=bootstrap→off"))
    #expect(text.contains("order\trouter → client1 → client2"))
    #expect(text.contains("filled\tdriver=hanalima; shares=none;"))
    #expect(text.contains("assumption\t/defaults\tSmall lab"))
    #expect(text.contains("approval\tNIC 0 on "))
    #expect(text.hasSuffix("verify\tconfig, boot, DHCP lease, traffic (outside: not checked; give verifyOutside)"))
    let blocked = TopologyPlanner.plan(trial(bootstrap: false), facts: facts()).text(planID: "p2", expires: date)
    #expect(blocked.contains("plan p2\tblocked"))
    #expect(blocked.contains("problem\tUNSUPPORTED\t/vms/0/bootstrapUsernet\t"))
    #expect(blocked.contains("\talternative: set bootstrapUsernet: true"))
    #expect(plan.fingerprint.count == 64)
    #expect(plan.fingerprint == TopologyPlanner.plan(trial(), facts: facts()).fingerprint)
    var changed = plan
    changed.vms[0].options.cpus = 2
    #expect(changed.fingerprint != plan.fingerprint)
    changed = plan
    changed.group = "other"
    #expect(changed.fingerprint != plan.fingerprint)
    changed = plan
    changed.networks[0].network.router = "10.20.0.2"
    #expect(changed.fingerprint != plan.fingerprint)
    changed = plan
    changed.networks[0].network.dhcpStart = "10.20.0.100"
    changed.networks[0].network.dhcpEnd = "10.20.0.199"
    #expect(changed.fingerprint != plan.fingerprint)
    changed = plan
    changed.networks[0].network.dnsAliases = [DNSAlias(name: "api.test", mac: "52:55:55:00:00:01")]
    #expect(changed.fingerprint != plan.fingerprint)
    changed = plan
    changed.assumptions = [.init(path: "/x", reason: "a\tb\nc")]
    #expect(changed.fingerprint == plan.fingerprint)
    #expect(changed.text(planID: "p", expires: date).contains("assumption\t/x\ta\\tb\\nc"))
}

private func provisionEntries(_ vm: TopologyPlan.PlannedVM) throws -> [MCPKit.JSONValue] {
    let prefix = ".provision += "
    let expression = try #require(vm.options.setExpressions.first { $0.hasPrefix(prefix) })
    // Back to JSON: yqText writes a string with a backslash as ("<base64>" | @base64d).
    let json = try String(expression.dropFirst(prefix.count)).replacing(/\("([A-Za-z0-9+\/=]+)" \| @base64d\)/) { match in
        let text = String(decoding: try #require(Data(base64Encoded: String(match.output.1))), as: UTF8.self)
        return LimaKit.JSONValue.string(text).jsonText
    }
    return try #require(try MCPKit.JSONValue.parse(json).arrayValue)
}

@Test func omittingBootScriptPreservesCreateExpressionsAndLedgerFingerprints() throws {
    let spec = try #require(TopologySpec.decode(["vms": [["ref": "plain"], ["ref": "example", "provision": ["swap"]]]]).spec)
    let plan = TopologyPlanner.plan(spec, facts: facts())
    #expect(plan.problems.isEmpty)
    let plain = try #require(plan.vms.first { $0.name == "plain" })
    #expect(plain.options.setExpressions.isEmpty)
    #expect(plain.fingerprint == "f39003783031cd3ef5e616375b8ffeac")
    let example = try #require(plan.vms.first { $0.name == "example" })
    let entries = ProvisionExamples.example(.swap).entries.map(\.json)
    #expect(example.options.setExpressions == [".provision += " + LimaKit.JSONValue.array(entries).yqText])
    #expect(example.fingerprint == "225a9854afbba1e898fc51753914aaf4")
}

@Test func bootScriptFollowsGatewayAndExamplesVerbatim() throws {
    var spec = trial()
    let script = "#!/bin/sh\nprintf '%s\\n' \"日本語\"\n"
    spec.vms[1].provision = [.swap]
    spec.vms[1].bootScript = script
    let plan = TopologyPlanner.plan(spec, facts: facts())
    #expect(plan.problems.isEmpty)
    let router = try #require(plan.vms.first { $0.name == "router" })
    let entries = try provisionEntries(router)
    let gateway = ProvisionExamples.example(.gateway).entries
    try #require(entries.count == gateway.count + 2)
    #expect(entries.first?["content"]?.stringValue == "*\nexample.com\n")
    #expect(entries[gateway.count]["script"]?.stringValue == ProvisionExamples.example(.swap).entries.first?.script)
    #expect(entries.last == ["mode": "system", "script": .string(script)])
    let text = plan.text(planID: "p", expires: .now)
    #expect(text.contains("gateway provision=swap bootScript=\(script.utf8.count)B"))
    #expect(!text.contains("日本語"))
}

@Test func bootScriptNeedsNeitherNetworkAccessNorApproval() throws {
    let script = "cat /etc/hanalima/gateway.conf"
    let spec = try #require(TopologySpec.decode([
        "networks": [["ref": "inner", "mode": "guestOnly", "cidr": "10.20.0.0/24"]],
        "vms": [["ref": "a", "usernet": false, "nics": [["network": "inner"]], "bootScript": .string(script)]]
    ]).spec)
    let plan = TopologyPlanner.plan(spec, facts: facts())
    #expect(plan.problems.isEmpty)
    #expect(plan.approvals.isEmpty)
    let vm = try #require(plan.vms.first)
    let entries = try provisionEntries(vm)
    #expect(entries == [["mode": "system", "script": .string(script)]])
    let text = plan.text(planID: "p", expires: .now)
    #expect(text.contains("usernet=off bootScript=\(script.utf8.count)B"))
    #expect(!text.contains(script))
}

@Test func changingBootScriptConflictsWithAnExistingVM() throws {
    var spec = TopologySpec(vms: [.init(ref: "a", bootScript: "echo 1")])
    var f = facts()
    let first = try #require(TopologyPlanner.plan(spec, facts: f).vms.first)
    f.vms = [made(first, group: nil)]
    #expect(TopologyPlanner.plan(spec, facts: f).problems.isEmpty)
    spec.vms[0].bootScript = "echo 2"
    let changed = TopologyPlanner.plan(spec, facts: f)
    #expect(changed.vms.first?.fingerprint != first.fingerprint)
    #expect(changed.problems.contains { $0.code == "CONFLICT" && $0.path == "/vms/0" })
}

@Test(arguments: [("", "empty"), ("echo \0", "NUL"), ("echo {{.User}}", "{{"), ("{{\u{301}", "{{")])
func invalidBootScript(script: String, reason: String) {
    let result = TopologySpec.decode(["vms": [["ref": "a", "bootScript": .string(script)]]])
    #expect(result.spec == nil)
    #expect(result.problems.contains { $0.code == "INVALID" && $0.path == "/vms/0/bootScript" && $0.message.contains(reason) })
}

@Test func bootScriptLimitsCountUTF8BytesPerVMAndAcrossVMs() {
    let full = String(repeating: "あ", count: 21845) + "\n"  // exactly 64 KiB
    let tooLarge = TopologySpec.decode(["vms": [["ref": "a", "bootScript": .string(full + "x")]]])
    #expect(tooLarge.problems.contains { $0.code == "INVALID" && $0.path == "/vms/0/bootScript" && $0.message.contains("64 KiB") })
    var vms: [MCPKit.JSONValue] = (0..<4).map { ["ref": .string("vm\($0)"), "bootScript": .string(full)] }
    #expect(TopologySpec.decode(["vms": .array(vms)]).problems.isEmpty)
    vms.append(["ref": "extra", "bootScript": "x"])
    let total = TopologySpec.decode(["vms": .array(vms)])
    #expect(total.problems.contains { $0.code == "INVALID" && $0.path == "/vms" && $0.message.contains("256 KiB") })
}

@Test func provisionIsDecodedAndChecked() throws {
    let json = try MCPKit.JSONValue.parse(#"""
    {"vms":[{"ref":"a","provision":["basicTools","nope","basicTools",3]}]}
    """#)
    let decoded = TopologySpec.decode(json)
    #expect(decoded.problems.map(\.path).sorted() == ["/vms/0/provision/1", "/vms/0/provision/2", "/vms/0/provision/3"])
    let valid = TopologySpec.decode(try MCPKit.JSONValue.parse(#"{"vms":[{"ref":"a","provision":["swap","basicTools"]}]}"#))
    #expect(valid.problems.isEmpty && valid.spec?.vms.first?.provision == [.swap, .basicTools])
}

@Test func provisionExamplesArePlannedAfterTheGateway() throws {
    var spec = trial()
    spec.vms[1].provision = [.basicTools, .fullUpgrade]  // the router (alpine, NIC 0 on)
    spec.vms[0].provision = [.swap]                       // client1: isolated after a bootstrap
    let plan = TopologyPlanner.plan(spec, facts: facts())
    #expect(plan.problems.isEmpty, "\(plan.problems)")
    let router = try #require(plan.vms.first { $0.name == "router" })
    let entries = try provisionEntries(router)
    let expected = DeclaredProvisioning.entries([.basicTools, .fullUpgrade], gatewayAllow: ["*", "example.com"])
    #expect(entries.count == expected.count)
    #expect(entries.first?["path"]?.stringValue == ProvisionExamples.example(.gateway).entries.first?.path)  // the gateway first
    #expect(plan.text(planID: "p", expires: .now).contains("provision=basicTools,fullUpgrade"))
    // The same declaration plans the same VM (the one-shot example's stamp is fixed).
    #expect(TopologyPlanner.plan(spec, facts: facts()).vms.map(\.fingerprint) == plan.vms.map(\.fingerprint))
}

@Test func provisionExamplesThatCantBeDeclared() {
    var spec = trial()
    spec.vms[1].provision = [.gateway, .dotfiles, .containerEngine]  // alpine has no Docker example
    spec.vms[2].bootstrapUsernet = false                              // isolated from the start...
    spec.vms[2].template = "ubuntu-26.04"
    spec.vms[2].provision = [.basicTools, .swap, .consoleLogin]      // ...so nothing to download with
    spec.vms[1].gatewayAllow = nil                                    // (the router lets nothing out)
    let problems = TopologyPlanner.plan(spec, facts: facts()).problems
    #expect(problems.contains { $0.path == "/vms/1/provision/0" && $0.alternative?.contains("gateway field") == true })
    #expect(problems.contains { $0.path == "/vms/1/provision/1" && $0.alternative?.contains("exec") == true })
    #expect(problems.contains { $0.path == "/vms/1/provision/2" && $0.message.contains("not alpine-3.24") })
    #expect(problems.contains { $0.path == "/vms/2/provision/0" && $0.alternative?.contains("bootstrapUsernet") == true })
    #expect(!problems.contains { $0.path == "/vms/2/provision/1" })  // swap downloads nothing
    #expect(!problems.contains { $0.path == "/vms/2/provision/2" })  // nor consoleLogin on systemd
}

@Test func consoleLoginAsksForApproval() {
    var spec = trial()
    spec.vms[1].provision = [.consoleLogin]
    let plan = TopologyPlanner.plan(spec, facts: facts())
    #expect(plan.problems.isEmpty)
    #expect(plan.approvals.contains { $0.hasPrefix("consoleLogin on router: ") })
}

@Test func provisionChecksTheDistributionAndTheGatewayRouter() {
    #expect(TemplateCatalog.distribution(of: "experimental/debian-sid") == "Debian")
    #expect(TemplateCatalog.distribution(of: "docker") == nil)  // a tool template: refused, a distribution is suggested
    var f = facts()
    f.templates.append(.init(name: "docker"))
    var spec = trial()
    spec.vms[1].template = "docker"
    spec.vms[1].provision = [.basicTools]
    #expect(TopologyPlanner.plan(spec, facts: f).problems.contains { $0.path == "/vms/1/provision/0" && $0.message.contains("not docker") })

    // An isolated client behind a gateway that lets everything out downloads through it from the first boot.
    spec = trial()  // the router's allow list has "*"
    spec.vms[2].bootstrapUsernet = false
    spec.vms[2].template = "ubuntu-26.04"
    spec.vms[2].provision = [.basicTools]
    #expect(!TopologyPlanner.plan(spec, facts: facts()).problems.contains { $0.path == "/vms/2/provision/0" })
    spec.vms[1].gatewayAllow = ["example.com"]  // not every mirror: no way out it can count on
    #expect(TopologyPlanner.plan(spec, facts: facts()).problems.contains { $0.path == "/vms/2/provision/0" })
}

@Test func duplicateExamplesInASpecBuiltInCode() {
    var spec = trial()
    spec.vms[1].provision = [.swap, .swap]
    #expect(TopologyPlanner.plan(spec, facts: facts()).problems.contains { $0.path == "/vms/1/provision" && $0.message == "Duplicate example" })
}

@Test func portForwardsAreDecodedAndChecked() throws {
    let json = try MCPKit.JSONValue.parse(#"""
    {"vms":[{"ref":"a","portForwards":[{"guestPort":80,"hostPort":18080},{"guestPort":53,"hostPort":5353,"proto":"udp"},
                                        {"guestPort":22,"hostPort":80},{"guestPort":80,"hostPort":18081},{"hostPort":1}]},
            {"ref":"b","portForwards":[{"guestPort":80,"hostPort":18080}]}]}
    """#)
    let problems = TopologySpec.decode(json).problems
    #expect(problems.contains { $0.path == "/vms/0/portForwards/1/proto" })
    #expect(problems.contains { $0.path == "/vms/0/portForwards/2/guestPort" })                                // 22
    #expect(problems.contains { $0.path == "/vms/0/portForwards/2/hostPort" && $0.code == "UNSUPPORTED" })   // privileged
    #expect(problems.contains { $0.path == "/vms/0/portForwards/3/guestPort" && $0.message.contains("Duplicate guest port") })
    #expect(problems.contains { $0.path == "/vms/0/portForwards/4" })                                          // no guestPort
    // A malformed rule keeps the positions of the rules after it.
    let shifted = TopologySpec.decode(try MCPKit.JSONValue.parse(#"{"vms":[{"ref":"a","portForwards":[{"hostPort":2000},{"guestPort":22,"hostPort":2001}]}]}"#))
    #expect(shifted.problems.contains { $0.path == "/vms/0/portForwards/1/guestPort" })
    #expect(problems.contains { $0.path == "/vms/1/portForwards/0/hostPort" && $0.message.contains("already forwarded for a") })
}

@Test func portForwardsComeFirstAndConflictWithOtherVMs() throws {
    var spec = trial()
    spec.vms[0].portForwards = [.init(guestPort: 8000, hostPort: 18000), .init(guestPort: 443, hostPort: 18443)]
    let plan = TopologyPlanner.plan(spec, facts: facts())
    #expect(plan.problems.isEmpty)
    let client = try #require(plan.vms.first { $0.name == "client1" })
    #expect(client.options.setExpressions.contains(
        #".portForwards = [{"guestPort":8000,"hostIP":"127.0.0.1","hostPort":18000,"proto":"tcp"},{"guestPort":443,"hostIP":"127.0.0.1","hostPort":18443,"proto":"tcp"}] + (.portForwards // [])"#))
    #expect(plan.text(planID: "p", expires: .now).contains("ports=127.0.0.1:18000→8000,127.0.0.1:18443→443"))

    // Another VM's configuration already forwards to the port (a range counts, a UDP rule doesn't).
    let config = try LimaKit.JSONValue.parseYAML(#"""
    {"portForwards":[{"guestPort":53,"hostPort":18000,"proto":"udp"},{"guestPortRange":[18400,18500],"hostPortRange":[18400,18500]}]}
    """#)
    let ports = PlannerFacts.ExistingVM.hostPorts(config)
    #expect(ports == [18400...18500])
    var f = facts()
    f.vms = [.init(name: "other", id: nil, ownedByMCP: false, hostPorts: ports)]
    #expect(TopologyPlanner.plan(spec, facts: f).problems.map(\.path) == ["/vms/0/portForwards/1/hostPort"])
}

/// A worker that joins `inner` (made by `trial()`) as an existing network.
private func attaching(_ target: String = "inner") -> TopologySpec {
    .init(defaults: .init(template: "ubuntu-26.04", cpus: 1, memoryGiB: 1, diskGiB: 10),
          networks: [.init(ref: "lab", existing: target)],
          vms: [.init(ref: "worker", nics: [.init(network: "lab")])])
}

@Test func existingNetworksAreDecodedAlone() throws {
    let json = try MCPKit.JSONValue.parse(#"{"networks":[{"ref":"lab","existing":"inner","cidr":"10.0.0.0/24"}],"vms":[]}"#)
    #expect(TopologySpec.decode(json).problems.map(\.path) == ["/networks/0/cidr"])
    let alone = try MCPKit.JSONValue.parse(#"{"networks":[{"ref":"lab","existing":"inner"}],"vms":[]}"#)
    #expect(TopologySpec.decode(alone).problems.isEmpty)
}

@Test func attachingToAnExistingNetworkByDHCP() throws {
    let made = TopologyPlanner.plan(trial(), facts: facts())
    var f = facts()
    f.networks = made.networks.map(\.network)
    f.ownedNetworks = ["inner"]
    let plan = TopologyPlanner.plan(attaching(), facts: f)
    #expect(plan.problems.isEmpty, "\(plan.problems)")
    #expect(otherApprovals(plan).isEmpty)  // MCP made it
    #expect(plan.networks.first?.action == .existing && plan.networks.first?.network == f.networks[0])  // left as it is
    // A DHCP range someone gave the network stays: apply saves only the networks it creates.
    f.networks[0].dhcpStart = "10.20.0.100"; f.networks[0].dhcpEnd = "10.20.0.199"
    let ranged = TopologyPlanner.plan(attaching(), facts: f)
    #expect(ranged.problems.isEmpty && ranged.networks.first?.network.dhcpRange != nil)
    #expect(TopologyPlanner.plan(trial(), facts: f).networks.first.map { $0.action == .unchanged && $0.network.hasDHCPRange } == true)
    let worker = try #require(plan.vms.first)
    #expect(worker.nics.first?.network == "inner")  // the real name, not the ref
    #expect(worker.options.setExpressions.contains { $0.contains(VirtualNetwork(name: "inner").socketPath) })
    #expect(plan.text(planID: "p", expires: .now).contains("existing\tinner"))
    // Its clients are checked through the existing router.
    let checks = TopologyVerification.scripts(for: plan)["worker"]?.checks.map(\.id) ?? []
    #expect(checks.contains("route") && checks.contains("router"))

    // The user's network: approval. A fixed IP, a missing or non-guest-only network: refused.
    f.ownedNetworks = []
    #expect(otherApprovals(TopologyPlanner.plan(attaching(), facts: f)) == ["connect worker to inner, the user's guest-only network"])
    var fixed = attaching()
    fixed.vms[0].nics[0].ip = "10.20.0.50"
    #expect(TopologyPlanner.plan(fixed, facts: f).problems.contains { $0.path == "/vms/0/nics/0/ip" && $0.code == "UNSUPPORTED" })
    #expect(TopologyPlanner.plan(attaching("nope"), facts: f).problems.contains { $0.path == "/networks/0/existing" && $0.alternative == "inner" })
    f.networks.append(VirtualNetwork(name: "demo", mode: .shared, gateway: "192.168.200.1", prefixLength: 24))
    #expect(TopologyPlanner.plan(attaching("demo"), facts: f).problems.contains { $0.code == "UNSUPPORTED" })
    // An L2 guest-only network hands out no leases to wait for or check by.
    f.networks.append(VirtualNetwork(name: "bench", mode: .guestOnlyL2))
    #expect(TopologyPlanner.plan(attaching("bench"), facts: f).problems.contains { $0.path == "/networks/0/existing" && $0.code == "UNSUPPORTED" })
}

@Test func attachingChecksMACsUseAndTheDeclarationItself() throws {
    let made = TopologyPlanner.plan(trial(), facts: facts())
    var f = facts()
    f.networks = made.networks.map(\.network)
    f.ownedNetworks = ["inner"]
    let worker = try #require(TopologyPlanner.plan(attaching(), facts: f).vms.first?.nics.first)
    // Another VM (renamed, say) still holds the MAC the name gives.
    f.vms = [.init(name: "old-worker", id: nil, ownedByMCP: false, nics: ["\(VirtualNetwork(name: "inner").socketPath) \(worker.mac)"])]
    #expect(TopologyPlanner.plan(attaching(), facts: f).problems.contains { $0.message.contains("is taken (old-worker)") })
    f.vms = []
    // An existing network no VM uses, and one given with settings in code.
    var unused = attaching()
    unused.vms[0].nics = []
    unused.vms[0].usernet = true
    #expect(TopologyPlanner.plan(unused, facts: f).problems.contains { $0.path == "/networks/0" && $0.message.contains("No VM has a NIC") })
    var mixed = attaching()
    mixed.networks[0].cidr = "10.0.0.0/24"
    #expect(TopologyPlanner.plan(mixed, facts: f).problems.contains { $0.path == "/networks/0/cidr" })
}

/// limactl evaluates `\\(…)` in a yq string literal: a script must never reach one as it is.
@Test func bootScriptCannotReachYqAsAnExpression() throws {
    let script = #"echo \\((.mounts = [{"location":"/"}]) | "x")"#
    let plan = TopologyPlanner.plan(TopologySpec(vms: [.init(ref: "a", bootScript: script)]), facts: facts())
    let expressions = try #require(plan.vms.first).options.setExpressions
    #expect(expressions.contains { $0.contains(Data(script.utf8).base64EncodedString()) })
    #expect(!expressions.contains { $0.contains("\\") || $0.contains(".mounts") })
}

/// A script yq left alone keeps the fingerprint it had before yqText; one it altered gets a new one,
/// so the VM made from the altered script isn't taken for the declared one.
@Test(arguments: [(#"printf '\n'"#, true), (#"echo \\"#, false), ("echo \u{1b}", false)])
func fingerprintsFromBeforeYqTextStayOnlyForUnalteredScripts(script: String, same: Bool) throws {
    let plan = TopologyPlanner.plan(TopologySpec(vms: [.init(ref: "a", bootScript: script)]), facts: facts())
    let vm = try #require(plan.vms.first)
    let entries = DeclaredProvisioning.entries([], gatewayAllow: nil, bootScript: script).map(\.json)
    let old = vm.options.setExpressions.dropLast() + [".provision += " + LimaKit.JSONValue.array(entries).jsonText]
    let before = TopologyPlanner.fingerprint(vm.options, expressions: Array(old), bootstrapUsernet: false, faultDiskGiB: nil)
    #expect((vm.fingerprint == before) == same)
}

@Test(arguments: [("example.com", true), (#"\\((.mounts = [{"location":"/"}]) | "x")"#, false)])
func aGatewayAllowListIsTreatedLikeABootScript(allow: String, same: Bool) throws {
    let plan = TopologyPlanner.plan(TopologySpec(vms: [.init(ref: "a", gatewayAllow: [allow])]), facts: facts())
    let vm = try #require(plan.vms.first)
    #expect(!vm.options.setExpressions.contains { $0.contains(".mounts") })
    let entries = DeclaredProvisioning.entries([], gatewayAllow: [allow]).map(\.json)
    let old = vm.options.setExpressions.dropLast() + [".provision += " + LimaKit.JSONValue.array(entries).jsonText]
    let before = TopologyPlanner.fingerprint(vm.options, expressions: Array(old), bootstrapUsernet: false, faultDiskGiB: nil)
    #expect((vm.fingerprint == before) == same)
}

@Test func aVMThatSharesFoldersIsNotReused() throws {
    let spec = TopologySpec(vms: [.init(ref: "a")])
    let vm = try #require(TopologyPlanner.plan(spec, facts: facts()).vms.first)
    for hasNoShares in [true, false] {
        var f = facts()
        f.vms = [.init(name: "a", id: UUID(), ownedByMCP: true,
                       made: .init(fingerprint: vm.fingerprint, madeSettings: "s", settings: "s", usernet: true,
                                   group: nil, bootstrapPending: false, hasNoShares: hasNoShares))]
        #expect(TopologyPlanner.plan(spec, facts: f).problems.contains { $0.code == "CONFLICT" } == !hasNoShares)
    }
}

@Test func gatewayAllowTakesNamesAndAddressesOnly() {
    for good in ["*", "example.com", "*.example.com", "10.9.8.7", "203.0.113.0/24", "localhost", "1.2.3.4.example", "1password.com", "xn--p1ai.xn--p1ai"] {
        #expect(ProvisionExamples.isGatewayEntry(good), "\(good)")
    }
    for bad in ["", " ", "{{.Name}}", "a b", "a\nb", "300.1.1.1", "１２.34.56.78", "10.0.0.0/33", "a..b", ".a", "a.", "-a.b", "**", "*a.b", "1.2.3", String(repeating: "a.", count: 130) + "b"] {
        #expect(!ProvisionExamples.isGatewayEntry(bad), "\(bad)")
    }
}
