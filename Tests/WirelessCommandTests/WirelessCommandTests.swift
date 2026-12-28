import Foundation
import LimaKit
@testable import NetworkKit
import Testing
@testable import WirelessKit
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

    @Test func readsScenarios() throws {
        #expect(try Command(["run", "cafe", "walk.yaml"]) == .run(network: "cafe", file: "walk.yaml"))
        #expect(try Command(["stop", "cafe"]) == .stop(network: "cafe"))
        #expect(try Command(["record", "cafe"]) == .record(network: "cafe", number: 1, csv: false))
        #expect(try Command(["record", "cafe", "2", "--csv"]) == .record(network: "cafe", number: 2, csv: true))
        for bad in [["record", "cafe", "0"], ["record", "cafe", "x"], ["show", "cafe", "--csv"]] { #expect(throws: UsageError.self) { try Command(bad) } }
        // What the help shows.
        let example = try #require(Command.usage.range(of: "  tracks:")).lowerBound
        let draft = try ScenarioDraft(yaml: String(Command.usage[example...]))
        let radios = Radios(of: network, among: [try vm("ap", a), try vm("phone", b)])
        let there = LossTable.Direction(from: a, to: b), scenario = try draft.resolved(radios)
        #expect(scenario.duration == 60 && scenario.tracks.map(\.directions) == [[there, there.reversed]])
        #expect(scenario.tracks[0].points == [(0, 50.0), (300, 110), (400, 110), (400, 60), (600, 50)].map { .init(tenths: $0.0, dB: $0.1) })
        #expect(scenario.tracks[0].variation == 3 && scenario.tracks[0].interval == 5 && scenario.seed == 1)
        let oneWay = try ScenarioDraft(yaml: "tracks:\n  - from: phone  # 歩く\n    to: ap\n    loss:\n      - [0, 50.5]\n      - [0.3, 60]\n").resolved(radios)
        #expect(oneWay.seed == 0 && oneWay.tracks == [.init([there.reversed], [.init(tenths: 0, dB: 50.5), .init(tenths: 3, dB: 60)])])
        #expect(throws: WirelessRefusal.self) { try ScenarioDraft(yaml: "tracks: [{between: [ap, tablet], loss: [[0, 1], [1, 1]]}]").resolved(radios) }
    }

    @Test(arguments: ["", "tracks", "tracks: 5", "track: []", "tracks: []\nseeds: 1", "seed: 1", "tracks: []\nseed: -1", "tracks: []\nseed: 4294967296", "tracks: []\nseed: 1.5", "tracks: []\nseed: [1]",
                      "tracks: [{between: [ap, b], loss: [[0, 1]], variation: 21}]", "tracks: [{between: [ap, b], loss: [[0, 1]], variation: -1}]", "tracks: [{between: [ap, b], loss: [[0, 1]], interval: 1}]",
                      "tracks: [{between: [ap, b], loss: [[0, 1]], variation: 1, interval: 0}]", "tracks: [{between: [ap, b], loss: [[0, 1]], variation: 1, interval: 60.1}]", "tracks: [", "tracks: []\ntracks: []", "tracks: []\n---\ntracks: []",
                      "tracks: [{loss: [[0, 1]]}]", "tracks: [{between: [ap], loss: [[0, 1]]}]", "tracks: [{between: [ap, b], from: ap, loss: [[0, 1]]}]",
                      "tracks: [{from: ap, loss: [[0, 1]]}]", "tracks: [{between: [ap, b]}]", "tracks: [{between: [ap, b], loss: [[0]]}]",
                      "tracks: [{between: [ap, b], loss: [0, 1]}]", "tracks: [{between: [ap, b], loss: [[0.25, 1]]}]", "tracks: [{between: [ap, b], loss: [[010, 1]]}]",
                      "tracks: [{between: [ap, b], loss: [[1:30, 1]]}]", "tracks: [{between: [ap, b], loss: [[-1, 1]]}]", "tracks: [{between: [ap, b], loss: [[0, 1e2]]}]",
                      "tracks: [{between: [ap, b], loss: [[0, .inf]]}]", "tracks: [{between: [ap, b], loss: &x [[0, 1]]}]", "? [a, b]\n: 1\n",
                      String(repeating: "[", count: 200_000)])
    func refusesScenariosThatItCannotRead(yaml: String) {
        #expect(throws: ScenarioDraft.Problem.self) { try ScenarioDraft(yaml: yaml) }
    }

    @Test func readsAnHourForFive() throws {
        let track = "  - between: [ap, phone]\n    loss:\n" + (0..<4000).map { "      - [\($0).5, 110.125]\n" }.joined()
        let clock = ContinuousClock(), begin = clock.now
        #expect(try ScenarioDraft(yaml: "tracks:\n" + String(repeating: track, count: 5)).tracks.count == 5)
        print("read 20000 points in \(clock.now - begin)")
    }

    @Test func drawsHowFarALossMayStray() throws {
        let curve = try #require(ScenarioCurve.all(of: try ScenarioDraft(yaml: "seed: 9\ntracks: [{between: [ap, a], loss: [[0, 1], [60, 100]], variation: 2.5, interval: 60}]")).first)
        #expect(curve.bands.map(\.range) == [0...3.5, 0...5, 97.5...102.5] && curve.bands.map(\.seconds)[1] == 1.5 / 99 * 60)
        // Down across both limits, then a jump, which stays one.
        let wild = try #require(ScenarioCurve.all(of: try ScenarioDraft(yaml: "tracks: [{between: [ap, a], loss: [[0, 200], [10, 0], [10, 50]], variation: 20}]")).first)
        #expect(wild.bands == [(0, 180...200), (1, 160...200), (9, 0...40), (10, 0...20), (10, 0...40), (10, 30...70)].map { .init(seconds: $0.0, range: $0.1) })
    }

    @Test func followsAScenarioAlongItsDrawing() throws {
        let curves = ScenarioCurve.all(of: try ScenarioDraft(yaml: "tracks: [{between: [ap, a], loss: [[0, 50], [10, 90], [10, 60], [20, 60]]}, {from: ap, to: b, loss: [[0, 60], [5, 70]]}]"))
        #expect([-1, 0, 2.5, 9.99, 10, 15, 20, 30].map { curves[0].loss(at: $0)?.rounded() } == [50, 50, 60, 90, 60, 60, 60, 60])
        // A short track stays at its last loss.
        #expect([2.5, 5, 20].map { curves[1].loss(at: $0) } == [65, 70, 70])
        // A part reaches over its ends, and starts after a jump.
        func times(_ range: ClosedRange<Double>) -> [Int] { curves[0].part(in: range).points.map(\.tenths) }
        #expect(times(2...8) == [0, 100, 100] && times(2...10) == [0, 100, 100] && times(2...12) == [0, 100, 100, 200] && times(10...20) == [100, 200])
        #expect(curves[0].part(in: 10...20).points.first?.dB == 60 && curves[0].part(in: 2...10).loss(at: 10) == 60)
    }

    @Test func showsAStretchOfALongScenario() {
        #expect([0, 40].map { ScenarioCurve.window(at: $0, of: 40) } == [0...40, 0...40])
        #expect([0, 45, 46, 1800, 3585, 3600].map { ScenarioCurve.window(at: $0, of: 3600) } == [0...60, 0...60, 1...61, 1755...1815, 3540...3600, 3540...3600])
        #expect(ScenarioCurve.window(at: 50, of: 61) == 1...61)
    }

    @Test func drawsLongScenariosWithFewPoints() throws {
        // An hour with one break of a second, and a short track.
        let long = (0...3600).map { "[\($0), \($0 == 1801 ? 130 : 50 + $0 % 7)]" }.joined(separator: ", ")
        let curves = ScenarioCurve.all(of: try ScenarioDraft(yaml: "tracks: [{between: [ap, a], loss: [\(long)]}, {from: ap, to: b, loss: [[0, 60], [5, 70]]}]"))
        #expect(curves.map(\.name) == ["ap ↔ a", "ap → b"])
        let points = curves[0].overview.points
        #expect(curves[0].points.count == 3601)
        #expect(points.count <= 800 && points.count > 400 && points.first?.tenths == 0 && points.last?.tenths == 36000)
        #expect(points.contains(.init(tenths: 18010, dB: 130)) && zip(points, points.dropFirst()).allSatisfy { $0.tenths < $1.tenths })
        // A long wait before a jump stays level, however many points follow.
        let jump = [(0, 50.0), (10, 50), (1000, 50), (1000, 130)] + (1001...1400).map { ($0, 130.0) }
        let few = ScenarioCurve.thinned(jump.map { .init(tenths: $0.0, dB: $0.1) })
        #expect(few.contains(.init(tenths: 1000, dB: 50)) && few.contains(.init(tenths: 1000, dB: 130)) && few.count < jump.count)
        #expect(curves[1].points == [.init(tenths: 0, dB: 60), .init(tenths: 50, dB: 70), .init(tenths: 36000, dB: 70)])
    }

    @Test func writesARecordAsText() throws {
        let ap = UUID(), phone = UUID(), gone = UUID()
        let scenario = try LossScenario(tracks: [.init([.init(from: ap, to: phone)], [.init(tenths: 0, dB: 50), .init(tenths: 300, dB: 110)])])
        let start = ScenarioRecord.Start(date: Date(timeIntervalSince1970: 0), scenario: scenario, names: [ap.uuidString: "ap", phone.uuidString: "phone"])
        func line(_ time: Double, _ isConnected: Bool, _ station: UUID) -> ScenarioRecord.Line {
            .init(connection: .init(time: time, isConnected: isConnected, station: station, stationAddress: "02:00:00:00:00:01", accessPoint: ap,
                                    accessPointAddress: "02:00:00:00:00:02", frequency: 5180, signal: -83.2))
        }
        let lines: [ScenarioRecord.Line] = [.init(start: start), line(0, true, phone), line(27.348, false, phone), line(28, true, gone),
                                             .init(handover: .init(time: 28.5, isUp: false, station: phone, stationAddress: "02:00:00:00:00:01", from: .init(nic: ap, address: "02:00:00:00:00:02", frequency: 5180),
                                                                   to: .init(nic: gone, address: "02:00:00:00:00:03", frequency: 2412), gap: 1.152)), .init(end: .init(time: 30, wasStopped: false))]
        let record = try #require(ScenarioRecord(try lines.map { try JSONEncoder().encode($0) + [10] }.reduce(Data(), +)))
        #expect(record.csv == """
            seconds,vm,address,event,access_point,access_point_address,mhz,signal_dbm,from_access_point,from_access_point_address,from_mhz,gap_ms
            0.0,phone,02:00:00:00:00:01,connected,ap,02:00:00:00:00:02,5180,-83.2,,,,
            27.348,phone,02:00:00:00:00:01,disconnected,ap,02:00:00:00:00:02,5180,-83.2,,,,
            28.0,\(gone.uuidString.lowercased()),02:00:00:00:00:01,connected,ap,02:00:00:00:00:02,5180,-83.2,,,,
            28.5,phone,02:00:00:00:00:01,handover down,\(gone.uuidString.lowercased()),02:00:00:00:00:03,2412,,ap,02:00:00:00:00:02,5180,1152
            30.0,,,completed,,,,,,,,

            """)
        let text = Report.text(record, number: 1, of: 3)
        #expect(text.hasPrefix("run 1 of 3, started 1970-01-01T00:00:00Z, completed after 30 s\n") && text.contains("27.3     phone") && text.contains("was connected") && text.contains("handover down") && text.contains("-           1152\n"), "\(text)")
    }

    @Test func saysWhichMovesHadNoData() throws {
        let ap = UUID(), other = UUID(), phone = UUID()
        let scenario = try LossScenario(tracks: [.init([.init(from: ap, to: phone)], [.init(tenths: 0, dB: 50), .init(tenths: 300, dB: 110)])])
        let start = ScenarioRecord.Line(start: .init(date: .now, scenario: scenario, names: [:]))
        func point(_ nic: UUID) -> ScenarioRecord.AccessPoint { .init(nic: nic, address: nic == ap ? "a" : "b", frequency: 2412) }
        func change(_ time: Double, _ isConnected: Bool, _ nic: UUID) -> ScenarioRecord.Line {
            .init(connection: .init(time: time, isConnected: isConnected, station: phone, stationAddress: "p", accessPoint: nic, accessPointAddress: point(nic).address, frequency: 2412, signal: -60))
        }
        func gaps(_ lines: [ScenarioRecord.Line]) throws -> [String] {
            try #require(ScenarioRecord(try ([start] + lines).map { try JSONEncoder().encode($0) + [10] }.reduce(Data(), +))).events.compactMap {
                if case .handover(let h) = $0 { "\(h.time) \(h.isUp ? "up" : "down") \(h.to.address) \(h.gap.map { "\($0)" } ?? "none")" } else { nil }
            }
        }
        // Again to the same one isn't a move.
        let first = [change(0, true, ap), change(3, false, ap), change(4, true, ap), change(5, false, ap), change(6, true, other),
                     .init(handover: .init(time: 6.5, isUp: true, station: phone, stationAddress: "p", from: point(ap), to: point(other), gap: 1.5))]
        // More may come while the station stays, and may have been left out.
        #expect(try gaps(first) == ["6.5 up b 1.5"])
        #expect(try gaps(first + [.init(end: .init(time: 9, wasStopped: false, omitted: 1))]) == ["6.5 up b 1.5"])
        #expect(try gaps(first + [.init(end: .init(time: 9, wasStopped: false))]) == ["6.0 down b none", "6.5 up b 1.5"])
        #expect(try gaps(first + [change(8, false, other), change(9, true, ap)]) == ["6.0 down b none", "6.5 up b 1.5"])
    }

    @Test func showsTheLossesOfTheMoment() throws {
        let radios = Radios(of: network, among: [try vm("ap", a), try vm("phone", b)]), there = LossTable.Direction(from: a, to: b)
        var air = Air(seed: 1)
        try air.run(LossScenario(tracks: [.init([there], [.init(tenths: 0, dB: 60), .init(tenths: 100, dB: 80)])]), at: 0)
        let cafe = WirelessNetwork(id: network, name: "cafe")
        let board = try WirelessBoard(cafe, radios, now: .init(air, now: 5e6))
        #expect(board.links.first { $0.direction == there }?.loss == 70 && board.isSaved)
        #expect(Report.text("cafe", network, board).contains("scenario running: 5 of 10 s"))
        #expect(try WirelessBoard(cafe, radios, now: .init(air, now: 11e6)).links.allSatisfy { $0.loss == 50 })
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
        // A slider is for a station, not for another access point.
        #expect(try WirelessBoard(WirelessNetwork(id: network, name: "cafe"), radios, now: response).stations(of: a).map(\.name) == ["phone"])
        var second = response
        second.accessPoints.append(.init(nic: b, address: "02:00:00:00:00:20", frequency: 2412, profile: profile))
        #expect(try WirelessBoard(WirelessNetwork(id: network, name: "cafe"), radios, now: second).stations(of: a).isEmpty)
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

    @Test func printsNothingATerminalObeys() {
        #expect(Report.printable("a\u{1B}]52;c;eA==\u{7}\r\u{9B}2K\u{202E}b\n無線 LAN") == "a\u{FFFD}]52;c;eA==\u{FFFD}\u{FFFD}\u{FFFD}2K\u{FFFD}b\n無線 LAN")
    }
}

private extension Air {
    func connectAndChange(_ nic: UUID, _ change: LossTable.Change, _ body: (WirelessControl.Response) throws -> Void) throws {
        var air = self
        _ = air.connect(1, nic: nic)
        try air.change([change], at: 0)
        try body(.init(air, now: 0))
    }
}
