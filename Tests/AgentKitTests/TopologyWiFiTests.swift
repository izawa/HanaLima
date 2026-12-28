import Foundation
import LimaKit
import MCPKit
import NetworkKit
import Testing
@testable import WirelessKit
@testable import AgentKit

@Suite struct TopologyWiFiTests {
    private let ubuntu = "ubuntu-26.04"
    private func facts(_ change: (inout PlannerFacts) -> Void = { _ in }) -> PlannerFacts {
        var facts = PlannerFacts(vms: [], networks: [], ownedNetworks: [], templates: [.init(name: ubuntu), .init(name: "alpine-3.24")],
                                 physicalMemory: 16 << 30, runningMemory: 0, hasDriver: true, canUseCustomDevices: true)
        change(&facts)
        return facts
    }

    private func declaration(ap: String = "", station: String = "", vm: String = "", more: String = "") -> String {
        """
        {"defaults":{"template":"ubuntu-26.04","cpus":2,"memoryGiB":2,"diskGiB":10},"wireless":[{"ref":"air","ssid":"Lab.1","passphrase":"made-up_4.tests"}],
         "vms":[{"ref":"phone","wifi":{"network":"air","role":"station"\(station)}\(vm)},{"ref":"ap1","wifi":{"network":"air","role":"ap"\(ap)}}\(more)]}
        """
    }
    private func decode(_ json: String) throws -> (spec: TopologySpec?, problems: [PlanProblem]) { TopologySpec.decode(try MCPKit.JSONValue.parse(json)) }
    private func plan(_ json: String, _ facts: PlannerFacts? = nil) throws -> TopologyPlan {
        let decoded = try decode(json)
        return TopologyPlanner.plan(try #require(decoded.spec, "\(decoded.problems)"), facts: facts ?? self.facts())
    }
    private func paths(_ problems: [PlanProblem]) -> [String] { problems.map { "\($0.code) \($0.path)" } }

    @Test func plansTheAccessPointFirstAndHidesThePassphrase() throws {
        let plan = try plan(declaration(ap: #","band5":"off","channel24":6"#, station: #","bands":"2.4","roaming":false"#, vm: #","usernet":false,"bootstrapUsernet":true"#))
        #expect(plan.problems.isEmpty && otherApprovals(plan).isEmpty)
        #expect(plan.vms.map(\.name) == ["ap1", "phone"])
        #expect(plan.wireless == [.init(action: .create, name: "air", ssid: "Lab.1", id: nil)])
        let text = plan.text(planID: "p", expires: .now)
        #expect(text.contains("create\tair\twireless ssid=Lab.1 addresses=10.77.0.0/24") && text.contains(" wifi=air:ap:band5=off:channel24=6")
            && text.contains(" wifi=air:station:bands=2.4:roaming=off"))
        #expect(!text.contains("made-up"))
        // The examples' files with the declared settings; what wasn't declared stays.
        let files = DeclaredWiFi.entries(try #require(plan.vms[0].wifi), in: .init(ref: "air", ssid: "Lab.1", passphrase: "made-up_4.tests"))[0].content.components(separatedBy: "\n")
        for line in ["SSID=\"Lab.1\"", "PASSWORD=\"made-up_4.tests\"", "BAND5=\"off\"", "CHANNEL24=\"6\"", "BAND24=ax", "FAST_ROAMING=off"] { #expect(files.contains(line), "\(line)") }
        #expect(TopologyVerification.scripts(for: plan)["phone"]?.script.contains("-I wlan0 10.77.0.1") == true)
        #expect(TopologyVerification.scripts(for: plan)["ap1"] == nil)
    }

    /// Every key names a variable that the example has.
    @Test func settingsAreTheExamples() {
        for setting in TopologySpec.WiFi.Setting.all {
            let file = ProvisionExamples.example(setting.role == .ap ? .wifiAccessPoint : .wifiStation).entries[0].content
            #expect(file.contains("\n\(setting.variable)="), "\(setting.key)")
        }
        #expect(DeclaredWiFi.subnet.description == "10.77.0.0/24")
        #expect(ProvisionExamples.example(.wifiAccessPoint).entries[0].content.contains("\nADDRESS=\(DeclaredWiFi.accessPointAddress)\n"))
    }

    @Test func refusesWhatCannotBeDeclared() throws {
        func refused(_ json: String) throws -> [String] { paths(try decode(json).problems) }
        #expect(try refused(declaration(ap: #","band24":"ac""#)) == ["INVALID /vms/1/wifi/band24"])
        #expect(try refused(declaration(ap: #","bands":"5""#)) == ["INVALID /vms/1/wifi/bands"])
        #expect(try refused(declaration(ap: #","channel24":14"#)) == ["INVALID /vms/1/wifi/channel24"])
        #expect(try refused(declaration(ap: #","band24":"off","band5":"off""#)) == ["INVALID /vms/1/wifi"])
        #expect(try refused(declaration(ap: #","band5":"off""#, station: #","bands":"5""#)) == ["INVALID /vms/0/wifi/bands"])
        #expect(try refused(declaration(station: #","scanInterval":0"#)) == ["INVALID /vms/0/wifi/scanInterval"])
        #expect(try refused(declaration(station: #","uplink":"x""#)) == ["INVALID /vms/0/wifi/uplink"])
        #expect(try refused(declaration(more: #",{"ref":"ap2","wifi":{"network":"air","role":"ap"}}"#)) == ["INVALID /wireless/0"])
        #expect(try refused(declaration(more: #",{"ref":"x","wifi":{"network":"sea","role":"station"}}"#)) == ["INVALID /vms/2/wifi/network"])
        #expect(try refused(declaration().replacingOccurrences(of: "\"role\":\"ap\"", with: "\"role\":\"station\"")) == ["INVALID /wireless/0"])
        for wrong in ["short", "has space in", "quote\\\"inside", "$(reboot)x"] {
            let problems = try decode(declaration().replacingOccurrences(of: "made-up_4.tests", with: wrong)).problems
            #expect(paths(problems) == ["INVALID /wireless/0/passphrase"] && !problems[0].message.contains(wrong))
        }
    }

    @Test func refusesWhatThisMacCannotDo() throws {
        #expect(paths(try plan(declaration(), facts { $0.canUseCustomDevices = false }).problems) == ["UNSUPPORTED /vms/0/wifi", "UNSUPPORTED /vms/1/wifi"])
        #expect(paths(try plan(declaration(vm: #","template":"alpine-3.24""#)).problems) == ["UNSUPPORTED /vms/0/template"])
        #expect(paths(try plan(declaration(vm: #","usernet":false"#)).problems) == ["UNSUPPORTED /vms/0/bootstrapUsernet"])
        #expect(try plan(declaration(vm: #","provision":["wifiStation"]"#)).problems.map(\.alternative) == ["use the wifi field with an entry in wireless (help spec)"])
        #expect(paths(try plan(declaration(), facts { $0.wireless = [.init(id: UUID(), name: "air", ownedByMCP: false, vms: [])] }).problems) == ["CONFLICT /wireless/0/ref"])
        let wired = declaration(vm: #","nics":[{"network":"lan"}]"#).replacingOccurrences(of: #""wireless":"#, with: #""networks":[{"ref":"lan","mode":"guestOnly","cidr":"10.77.0.0/16"}],"wireless":"#)
        #expect(paths(try plan(wired).problems) == ["CONFLICT /vms/0/nics"])
    }

    @Test func reusesOnlyWhatItMadeInTheSameNetwork() throws {
        let first = try plan(declaration()), id = UUID()
        func again(_ json: String, wireless: UUID?, vms: [String] = ["ap1", "phone"], owned: Bool = true) throws -> TopologyPlan {
            try plan(json, facts { facts in
                facts.vms = first.vms.map { .init(name: $0.name, id: UUID(), ownedByMCP: true, made: .init(fingerprint: $0.fingerprint, madeSettings: "s", settings: "s", usernet: true, group: nil, bootstrapPending: true, wireless: wireless)) }
                if owned { facts.wireless = [.init(id: id, name: "air", ownedByMCP: true, vms: vms)] }
            })
        }
        let same = try again(declaration(), wireless: id)
        #expect(same.problems.isEmpty && same.wireless[0].action == .unchanged && same.wireless[0].id == id && same.vms.allSatisfy { $0.action == .unchanged })
        #expect(same.fingerprint != first.fingerprint)
        #expect(paths(try again(declaration(), wireless: UUID()).problems) == ["CONFLICT /vms/0/wifi", "CONFLICT /vms/1/wifi"])
        #expect(paths(try again(declaration(), wireless: id, owned: false).problems) == ["CONFLICT /vms/0/wifi", "CONFLICT /vms/1/wifi"])
        #expect(paths(try again(declaration(), wireless: id, vms: ["ap1", "phone", "tv"]).problems) == ["CONFLICT /wireless/0/ref"])
        let other = try again(declaration().replacingOccurrences(of: "made-up_4", with: "made-up_5"), wireless: id)
        #expect(paths(other.problems) == ["CONFLICT /vms/0", "CONFLICT /vms/1"])
    }

    @Test func aNewReasonToApproveStopsAnApprovedPlan() throws {
        let before = try plan(declaration())
        let crowded = try plan(declaration(), facts { $0.runningMemory = 15 << 30 })
        #expect(crowded.fingerprint == before.fingerprint && !otherApprovals(crowded).isEmpty)
        #expect(before.isStill(before) && before.isStill(crowded) && !crowded.isStill(before))
    }

    /// On the air is what the helper heard, in the declared bands and at the declared access point.
    @Test func waitsForEveryBandAndTheRightAccessPoint() throws {
        let plan = try plan(declaration(ap: #","band24":"off""#)), id = UUID(), nics = ["ap1": UUID(), "phone": UUID()]
        let network = WirelessNetwork(id: id, name: "air")
        let vms = try nics.map { name, nic in
            try #require(try LimaInstance.decodeList(Data(#"{"name":"\#(name)","status":"Running","dir":"/tmp/\#(name)","vmType":"hanalima","config":{"vmOpts":{"hanalima":{"wireless":{"network":"\#(id)","nic":"\#(nic)","mac":"02:00:00:00:00:01"}}}}}"#.utf8)).first)
        }
        let board = try WirelessBoard(network, Radios(of: id, among: vms), now: nil)
        #expect(DeclaredWiFi.waiting(plan.vms, for: ["ap1"], on: board) == ["ap1": "access point on the air in 0 of 1 bands", "phone": "not connected to a declared access point"])
        func heard(_ frequency: UInt32, by accessPoint: String, name: String) -> WirelessBoard {
            var board = board
            let channel = WirelessBoard.Channel(frequency: frequency, profile: nil)
            board.accessPoints = [.init(address: accessPoint, nic: nics["ap1"]!, name: name, channel: channel)]
            board.clients = [.init(address: "c", nic: nics["phone"]!, name: "phone", state: .connected, accessPoint: accessPoint, channel: channel)]
            return board
        }
        #expect(DeclaredWiFi.waiting(plan.vms, for: ["ap1"], on: heard(5180, by: "a", name: "ap1")).isEmpty)
        #expect(Set(DeclaredWiFi.waiting(plan.vms, for: ["ap1"], on: heard(2412, by: "a", name: "ap1")).keys) == ["ap1"])
        #expect(Set(DeclaredWiFi.waiting(plan.vms, for: ["ap1", "other"], on: heard(5180, by: "a", name: "other")).keys) == ["ap1"])
        #expect(Set(DeclaredWiFi.waiting(plan.vms, for: ["ap1"], on: heard(5180, by: "a", name: "other")).keys) == ["ap1", "phone"])
    }

    private func roaming(ap2: String = #""uplink":"back","channel24":11"#, ap2NIC: String = "", phone: String = "", peerIP: String = #","ip":"192.168.77.10""#, network: String = #""mode":"guestOnly","cidr":"192.168.77.0/24""#) -> String {
        """
        {"defaults":{"template":"ubuntu-26.04","memoryGiB":2},"networks":[{"ref":"back",\(network)}],
         "wireless":[{"ref":"air","ssid":"Lab","passphrase":"made-up-one","fastRoaming":true}],
         "vms":[{"ref":"phone","wifi":{"network":"air","role":"station"}\(phone)},
                {"ref":"ap1","nics":[{"network":"back"}],"wifi":{"network":"air","role":"ap","uplink":"back"}},
                {"ref":"ap2","nics":[{"network":"back"\(ap2NIC)}],"wifi":{"network":"air","role":"ap",\(ap2)}},
                {"ref":"peer","nics":[{"network":"back"\(peerIP)}]}]}
        """
    }

    @Test func joinsSeveralAccessPointsByAWire() throws {
        let plan = try plan(roaming())
        #expect(plan.problems.isEmpty, "\(plan.problems)")
        #expect(plan.vms.map(\.name) == ["ap1", "ap2", "phone", "peer"])
        let text = plan.text(planID: "p", expires: .now)
        #expect(text.contains("wireless ssid=Lab fastRoaming=on addresses=from back's DHCP") && text.contains(" wifi=air:ap:channel24=11:uplink=back"))
        for vm in plan.vms {
            let set = vm.options.setExpressions.joined()
            #expect(set.contains("uplink0") == (vm.wifi?.role == .ap), "\(vm.name)")
        }
        let air = TopologySpec.Wireless(ref: "air", ssid: "Lab", passphrase: "made-up-one", fastRoaming: true)
        let ap = DeclaredWiFi.entries(try #require(plan.vms[1].wifi), in: air)[0].content
        #expect(ap.contains("\nUPLINK=\"uplink0\"\n") && ap.contains("\nFAST_ROAMING=\"on\"\n") && ap.contains("\nCHANNEL24=\"11\"\n"))
        #expect(DeclaredWiFi.entries(try #require(plan.vms[2].wifi), in: air)[0].content.contains("\nFAST_ROAMING=\"on\"\n"))
        // An access point's port has no address: nobody pings it, and it checks nothing.
        let scripts = TopologyVerification.scripts(for: plan)
        #expect(Set(scripts.keys) == ["phone"] && scripts["phone"]?.script.contains("-I wlan0 192.168.77.10") == true)
        let unknown = TopologyVerification.scripts(for: try self.plan(roaming(peerIP: "")))
        #expect(unknown["phone"]?.checks.map(\.description) == ["phone → an address from back's DHCP"])
        #expect(unknown["phone"]?.script.contains("show dev wlan0 scope global to 192.168.77.0/24 ") == true)
    }

    /// They are on the uplink too: for its addresses, and for the person whose network it is.
    @Test func countsTheStationsOnTheUplink() throws {
        let narrow = #""mode":"guestOnly","cidr":"192.168.77.0/24","dhcpStart":"192.168.77.100","dhcpEnd":"192.168.77.100""#
        #expect(try plan(roaming(network: narrow)).problems.isEmpty)
        #expect(paths(try plan(roaming(peerIP: "", network: narrow)).problems) == ["INVALID /networks/0/dhcpStart"])
        #expect(try plan(roaming(peerIP: "", network: #""mode":"guestOnly","cidr":"10.77.0.0/24""#)).problems.isEmpty)
        let lab = VirtualNetwork(name: "lab", mode: .guestOnly, gateway: "192.168.77.254", prefixLength: 24)
        let joined = try plan(roaming(peerIP: "", network: #""existing":"lab""#), facts { $0.networks = [lab] })
        #expect(joined.problems.isEmpty && otherApprovals(joined) == ["connect ap1, ap2, peer, phone to lab, the user's guest-only network"], "\(joined.problems) \(joined.approvals)")
        #expect(joined.vms[0].wifi?.uplink == "lab" && joined.text(planID: "p", expires: .now).contains("nics=lab:uplink "))
        var full = lab
        full.dhcpStart = "192.168.77.100"
        full.dhcpEnd = "192.168.77.100"
        #expect(paths(try plan(roaming(peerIP: "", network: #""existing":"lab""#), facts { $0.networks = [full] }).problems) == ["CONFLICT /networks/0/existing"])
    }

    @Test func refusesUplinksThatCannotWork() throws {
        #expect(paths(try decode(roaming(ap2: #""channel24":11"#)).problems) == ["INVALID /wireless/0"])
        #expect(paths(try decode(roaming(ap2NIC: #","ip":"192.168.77.9""#)).problems) == ["INVALID /vms/2/nics/0/ip"])
        #expect(paths(try decode(roaming(phone: #","nics":[{"network":"back"}]"#)).problems) == ["INVALID /vms/0/nics/0"])
        #expect(paths(try decode(roaming(ap2: #""uplink":"else""#)).problems) == ["INVALID /wireless/0", "INVALID /vms/2/wifi/uplink"])
        #expect(paths(try plan(roaming(peerIP: "", network: #""mode":"guestOnlyL2""#)).problems) == ["UNSUPPORTED /vms/1/wifi/uplink", "UNSUPPORTED /vms/2/wifi/uplink"])
        let alias = #""mode":"guestOnly","cidr":"192.168.77.0/24","dnsAliases":[{"name":"x.test","vm":"ap2"}]"#
        #expect(paths(try plan(roaming(network: alias)).problems) == ["INVALID /networks/0/dnsAliases/0/vm"])
    }

    /// Ledgers from before stay valid: without Wi-Fi, nothing new is hashed.
    @Test func otherVMsKeepTheirFingerprint() throws {
        let plain = try plan(#"{"vms":[{"ref":"a","template":"ubuntu-26.04","cpus":1}]}"#).vms[0]
        #expect(plain.fingerprint == TopologyPlanner.fingerprint(plain.options, expressions: [], bootstrapUsernet: false, faultDiskGiB: nil))
    }
}
