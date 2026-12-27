import Foundation
import LimaKit
@testable import NetworkKit
import Testing
import WirelessKit
@testable import hanalima_wireless

struct WirelessCommandTests {
    private let network = UUID(), a = UUID(), b = UUID()

    private func vm(_ name: String, _ nic: UUID?, status: InstanceStatus = .stopped, in other: UUID? = nil) throws -> LimaInstance {
        let radio = nic.map { #""wireless":{"network":"\#(other ?? network)","nic":"\#($0)","mac":"02:00:00:00:00:10"}"# } ?? ""
        let json = #"{"name":"\#(name)","status":"\#(status.rawValue)","dir":"/nonexistent/\#(name)","vmType":"hanalima","config":{"vmOpts":{"hanalima":{\#(radio)}}}}"#
        return try LimaInstance.decodeList(Data(json.utf8))[0]
    }

    @Test func readsCommands() throws {
        #expect(try Command([]) == .help)
        #expect(try Command(["show", "--help"]) == .help)
        #expect(try Command(["create", "cafe"]) == .create(name: "cafe"))
        #expect(try Command(["loss", "cafe", "ap", "phone", "85.5"]) == .loss(network: "cafe", from: "ap", to: "phone", dB: 85.5, oneWay: false))
        #expect(try Command(["loss", "--one-way", "cafe", "ap", "phone", "default"]) == .loss(network: "cafe", from: "ap", to: "phone", dB: nil, oneWay: true))
        for wrong in [["fly"], ["create"], ["list", "x"], ["loss", "cafe", "ap", "phone", "far"], ["show", "cafe", "--one-way"], ["list", "--json"]] {
            #expect(throws: UsageError.self) { try Command(wrong) }
        }
    }

    @Test func changesBothWaysOrOne() throws {
        let radios = Radios(of: network, among: [try vm("ap", a), try vm("phone", b), try vm("wired", nil), try vm("elsewhere", UUID(), in: UUID())])
        let there = LossTable.Direction(from: a, to: b)
        #expect(radios.radios.map(\.vm.name) == ["ap", "phone"])
        #expect(try radios.changes(from: "ap", to: "phone", dB: 90, oneWay: false) == [.init(there, dB: 90), .init(there.reversed, dB: 90)])
        #expect(try radios.changes(from: "ap", to: "phone", dB: nil, oneWay: true) == [.init(there, dB: nil)])
        for (from, to, dB) in [("ap", "ap", 90.0), ("ap", "wired", 90), ("elsewhere", "ap", 90), ("ap", "phone", 201), ("ap", "phone", -1), ("ap", "phone", .nan)] {
            #expect(throws: WirelessRefusal.self) { try radios.changes(from: from, to: to, dB: dB, oneWay: false) }
        }
    }

    @Test func doesNotGuessBetweenAVMAndItsCopy() throws {
        let radios = Radios(of: network, among: [try vm("ap", a), try vm("phone", b), try vm("phone-copy", b)])
        #expect(throws: WirelessRefusal.sameNIC("phone", "phone-copy")) { try radios.changes(from: "ap", to: "phone", dB: 90, oneWay: false) }
        let board = try WirelessBoard(WirelessNetwork(id: network, name: "cafe"), radios, now: nil)
        #expect(board.copies == ["phone", "phone-copy"])
        #expect(board.vms.count == 3 && board.links.isEmpty)
    }

    @Test func savesOnlyLossesOfAttachedVMs() throws {
        let radios = Radios(of: network, among: [try vm("ap", a), try vm("phone", b)])
        let kept = LossTable.Change(.init(from: a, to: b), dB: 80)
        #expect(radios.current([.init(.init(from: a, to: UUID()), dB: 70), kept]) == [kept])
    }

    @Test func deletesOnlyWhenSurelyUnused() throws {
        try Radios.checkUnused(network, among: [try vm("wired", nil), try vm("elsewhere", a, in: UUID())])
        #expect(throws: WirelessRefusal.inUse(["ap"])) { try Radios.checkUnused(network, among: [try vm("ap", a)]) }
        var broken = try vm("broken", nil, status: .broken)
        broken.config = nil
        #expect(throws: WirelessRefusal.self) { try Radios.checkUnused(network, among: [broken]) }
    }

    @Test func editsOnlyStoppedVMsOfTheDriver() throws {
        try vm("ap", nil).checkWirelessEditable()
        #expect(throws: WirelessRefusal.self) { try vm("ap", nil, status: .running).checkWirelessEditable() }
        var vz = try vm("ap", nil)
        vz.vmType = "vz"
        #expect(throws: WirelessRefusal.wrongDriver("ap")) { try vz.checkCanHaveRadio() }
        // It may come back to HanaLima's driver, so its setting counts, and can be taken away.
        vz = try vm("ap", a)
        vz.vmType = "vz"
        #expect(throws: WirelessRefusal.inUse(["ap"])) { try Radios.checkUnused(network, among: [vz]) }
        try vz.checkWirelessEditable()
    }

    /// Lima replaces the whole table of `_config/default.yaml` by the instance's own, so a VM that is
    /// isolated by the default must keep that when it gets a radio.
    @Test func keepsWhatTheDefaultsSay() throws {
        let effective = JSONValue.object(["vmOpts": .object(["hanalima": .object(["usernet": .bool(false)])])])
        let config = InstanceConfig(raw: .object([:]), effective: effective)
        var changed = config
        changed.wireless = RadioSetting.new(in: network)
        let expressions = changed.setExpressions(comparedTo: config)
        #expect(expressions.count == 2)
        #expect(expressions[0].contains("usernet"))
        #expect(expressions[1].hasPrefix(".vmOpts.hanalima.wireless = {"))
        #expect(RadioSetting(changed.wireless)?.network == network)

        let written = InstanceConfig(raw: .object(["vmOpts": .object(["hanalima": .object(["wireless": changed.wireless!])])]), effective: nil)
        var without = written
        without.wireless = nil
        #expect(without.setExpressions(comparedTo: written) == ["del(.vmOpts.hanalima.wireless)"])
    }

    @Test func linesUpNamesOfAnyKind() {
        #expect(Report.table([["NAME", "X"], ["📶📶📶📶📶📶", "1"]]) == "NAME    X\n📶📶📶📶📶📶  1\n")
    }

    @Test func aCopyGetsANICOfItsOwn() throws {
        let source = "vmOpts:\n  hanalima:\n    wireless: {network: \(network), nic: \(a), mac: \"02:00:00:00:00:10\"}\n"
        let expressions = RadioSetting.cloneExpressions(sourceConfig: source)
        #expect(expressions.count == 1)
        #expect(expressions[0].contains(network.uuidString.lowercased()) && !expressions[0].contains(a.uuidString.lowercased()))
        #expect(RadioSetting.cloneExpressions(sourceConfig: "vmOpts:\n  hanalima:\n    usernet: false\n").isEmpty)
    }

    @Test func addressesLeaveRoomForMoreRadios() {
        for _ in 0..<200 {
            let mac = MACBytes.randomRadio()
            #expect(mac.bytes[0] & 3 == 2 && mac.bytes[5] & 15 == 0)
        }
    }

    @Test func reportsWhoIsConnected() throws {
        let profile = try JSONDecoder().decode(PHYProfile.self, from: Data(#"{"standard":"802.11ax","width":80}"#.utf8))
        var response = WirelessControl.Response(Air(seed: 1), now: 0)
        response.connected = [.init(id: a, addresses: ["02:00:00:00:00:10"]), .init(id: b, addresses: ["02:00:00:00:00:20"])]
        response.accessPoints = [.init(nic: a, address: "02:00:00:00:00:10", frequency: 5180, profile: profile), .init(nic: a, address: "02:00:00:00:00:11", frequency: 2412, profile: profile)]
        response.stations = [.init(nic: b, address: "02:00:00:00:00:20", state: .connected, accessPoint: "02:00:00:00:00:10", frequency: 5180, profile: profile),
                             .init(nic: b, address: "02:00:00:00:00:21", state: .connected, accessPoint: "02:00:00:00:00:11", frequency: 2412, profile: nil)]
        let radios = Radios(of: network, among: [try vm("ap", a, status: .running), try vm("phone", b, status: .running)])
        let report = Report.text("cafe", network, try WirelessBoard(WirelessNetwork(id: network, name: "cafe"), radios, now: response))
        #expect(report.contains("ap     access point  -             5180  802.11ax  80\n"))
        #expect(report.contains("phone  connected     ap            5180  802.11ax  80\n"))
        #expect(report.contains("phone  connected     ap            2412  unknown   -\n"))
        // Each access point has its own stations; a VM sees those whose signal reaches it.
        response.stations[1].state = .disconnected
        response.losses = [.init(.init(from: a, to: b), dB: 113)]
        let third = UUID(), board = try WirelessBoard(WirelessNetwork(id: network, name: "cafe"), Radios(of: network, among: radios.radios.map(\.vm) + [try vm("tablet", third)]), now: response)
        #expect(board.accessPoints.map { board.clients(of: $0).map(\.name) } == [[], ["phone"]])
        #expect(board.idle.map(\.name) == ["tablet"])
        #expect(board.receptions(of: b).map(\.accessPoint.channel.frequency) == [2412])
        #expect(board.receptions(of: third).count == 2 && board.receptions(of: a).isEmpty)
        // The access point is the VM that runs, not a copy of it.
        let copied = Radios(of: network, among: [try vm("a-copy", a)] + radios.radios.map(\.vm))
        let beside = try WirelessBoard(WirelessNetwork(id: network, name: "cafe"), copied, now: response)
        #expect(beside.accessPoints.map(\.name) == ["ap", "ap"] && beside.receptions(of: b).count == 1)
    }

    @Test func reportsWhatIsNotSavedAndWhoIsMissing() throws {
        let air = Air(losses: try LossTable(defaultLoss: 50), seed: 1)
        try air.connectAndChange(a, .init(.init(from: a, to: b), dB: 90)) { response in
            let radios = Radios(of: network, among: [try vm("ap", a, status: .running), try vm("phone", b, status: .running)])
            let board = try WirelessBoard(WirelessNetwork(id: network, name: "cafe"), radios, now: response)
            let report = Report.text("cafe", network, board)
            #expect(report.contains("ap     connected"))
            #expect(report.contains("phone  no radio"))
            #expect(report.contains("90*"))
            // What the app's slider is about: both ways between a VM and the access point.
            let stations = board.stations(of: a)
            #expect(stations.map(\.name) == ["phone"])
            #expect(stations.first?.up.loss == 50 && stations.first?.down.loss == 90 && stations.first?.down.signal(at: 2412) == -70)
            #expect(!board.isSaved && board.stations(of: nil).isEmpty)
        }
    }
}

private extension Air {
    func connectAndChange(_ nic: UUID, _ change: LossTable.Change, _ body: (WirelessControl.Response) throws -> Void) throws {
        var air = self
        _ = air.connect(1, nic: nic)
        try air.change([change])
        try body(.init(air, now: 0))
    }
}
