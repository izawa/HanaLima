import Foundation
import Testing
@testable import AgentKit
import LimaKit
@testable import NetworkKit
import WirelessKit

@Suite struct WirelessInspectionTests {
    private let network = WirelessNetwork(name: "cafe")
    private let ap = UUID(), phone = UUID(), off = UUID()

    private func radios() throws -> Radios {
        Radios(of: network.id, among: try [("ap", ap, "Running"), ("off", off, "Stopped"), ("phone", phone, "Running")].map { name, nic, status in
            try LimaInstance.decodeList(Data(#"{"name":"\#(name)","status":"\#(status)","dir":"/nonexistent/\#(name)","vmType":"hanalima","config":{"vmOpts":{"hanalima":{"wireless":{"network":"\#(network.id)","nic":"\#(nic)","mac":"02:00:00:00:00:10"}}}}}"#.utf8))[0]
        })
    }

    private func answer() -> WirelessControl.Response {
        let profile = PHYProfile(standard: "802.11ax", width: 80)
        var now = WirelessControl.Response(error: "")
        now.error = nil
        now.defaultLoss = 50
        now.losses = [.init(.init(from: ap, to: phone), dB: 60)]
        now.connected = [.init(id: ap, addresses: ["a5"]), .init(id: phone, addresses: ["p"])]
        now.accessPoints = [.init(nic: ap, address: "a5", frequency: 5180, profile: profile), .init(nic: ap, address: "a2", frequency: 2412, profile: .init(standard: "802.11n", width: 20))]
        now.stations = [.init(nic: phone, address: "p", state: .connected, accessPoint: "a5", frequency: 5180, profile: profile)]
        now.links = [.init(link: .init(.init(from: ap, to: phone), frequency: 5180),
                           statistics: .init(frames: 10, bytes: 900, tries: 12, failed: 1, rate: "HE 80", mbps: 1200.98))]
        return now
    }

    private func text(_ part: WirelessInspection.Part, now: WirelessControl.Response?, records: [ScenarioRecord] = [], newest: Int = 20) throws -> [String] {
        WirelessInspection(network, try radios(), now: now, records: records).details(part, page: { $0 }, newest: newest).components(separatedBy: "\n")
    }

    private func record(_ lines: [ScenarioRecord.Line]) throws -> ScenarioRecord {
        let scenario = try LossScenario(tracks: [.init([.init(from: ap, to: phone)], [.init(tenths: 0, dB: 50), .init(tenths: 300, dB: 110)])])
        let start = ScenarioRecord.Line(start: .init(date: Date(timeIntervalSince1970: 0), scenario: scenario, names: [ap.uuidString: "ap", phone.uuidString: "phone"]))
        return try #require(ScenarioRecord(try ([start] + lines).map { try JSONEncoder().encode($0) + [10] }.reduce(Data(), +)))
    }

    private func move(_ time: Double, up: Bool, gap: Double?) -> ScenarioRecord.Line {
        .init(handover: .init(time: time, isUp: up, station: phone, stationAddress: "p", from: .init(nic: ap, address: "a5", frequency: 5180), to: .init(nic: ap, address: "a2", frequency: 2412), gap: gap))
    }

    @Test func readsWhatTheQueryAsks() {
        let id = UUID()
        #expect([WirelessInspection.Part(""), .init("links"), .init("runs"), .init(id.uuidString.lowercased())] == [.state, .links, .runs, .run(id)])
        #expect(WirelessInspection.Part("link") == nil)
    }

    @Test func findsANetworkByNameOrID() throws {
        let other = WirelessNetwork(name: "cafe"), office = WirelessNetwork(name: "office")
        let all = [network, other, office]
        #expect(try WirelessInspection.find("office", among: all).id == office.id)
        #expect(try WirelessInspection.find(other.id.uuidString.lowercased(), among: all).id == other.id)
        #expect(throws: WirelessRefusal.self) { try WirelessInspection.find("cafe", among: all) }
        #expect(throws: WirelessRefusal.self) { try WirelessInspection.find("home", among: all) }
    }

    @Test func showsWhoIsOnTheAir() throws {
        #expect(WirelessInspection(network, try radios()).row(isMCPs: true) == "cafe\t\(network.id.uuidString.lowercased())\tmcp\t50\tap,off,phone")
        let rows = try text(.state, now: answer())
        #expect(rows.contains("helper\tanswers") && rows.contains("scenario\tnone running"))
        #expect(rows.contains("ap\tup\tap\t-\t2412\t802.11n\t20\t-") && rows.contains("ap\tup\tap\t-\t5180\t802.11ax\t80\t-"))
        #expect(rows.contains("off\tvm Stopped\t-\t-\t-\t-\t-\t-"))
        #expect(rows.contains { $0.hasPrefix("phone\tup\tconnected\tap\t5180\t802.11ax\t80\t-") }, "\(rows)")
        #expect(!rows.contains { $0.hasPrefix("note") })
    }

    @Test func saysWhenARadioIsMissingAndWhenNobodyAnswers() throws {
        var now = answer()
        now.connected = [.init(id: ap, addresses: ["a5"])]
        let rows = try text(.state, now: now)
        // What it was connected to before says nothing any more.
        #expect(rows.contains("phone\tnone\t-\t-\t-\t-\t-\t-") && rows.contains { $0.hasPrefix("note\tradio none") })
        let silent = try text(.state, now: nil)
        #expect(silent.contains { $0.hasPrefix("helper\tno answer") } && silent.contains("scenario\tunknown") && silent.contains("phone\tunknown\t-\t-\t-\t-\t-\t-"))
    }

    @Test func showsEveryDirection() throws {
        let rows = try text(.links, now: answer())
        #expect(rows.contains { $0.hasPrefix("ap\tphone\t60\tno\t5180\t-") && $0.hasSuffix("\t1201\t10\t2\t1") }, "\(rows)")
        #expect(rows.contains("phone\tap\t50\tyes\t-\t-\t-\t-\t-\t-"))
        #expect(rows.count { $0.split(separator: "\t").count == 10 } == 7)
        var now = answer()
        now.scenario = .init(id: UUID(), elapsed: 1, duration: 30, losses: [.init(.init(from: phone, to: ap), dB: 100)])
        #expect(try text(.links, now: now).contains("phone\tap\t100\tscenario\t-\t-\t-\t-\t-\t-"))
    }

    @Test func showsRunsAndTheirEvents() throws {
        let done = try record([move(3, up: true, gap: 0.25), move(3.1, up: false, gap: 0.5), move(9, up: true, gap: 1.152), .init(end: .init(time: 30, wasStopped: false))])
        let cut = try record([]), current = try record([move(3, up: true, gap: 0.25), move(9, up: true, gap: 1)])
        var now = answer()
        now.scenario = .init(id: current.id, elapsed: 12.34, duration: 30, losses: [])
        let rows = try text(.runs, now: now, records: [current, done, cut])
        func id(_ r: ScenarioRecord) -> String { r.id.uuidString.lowercased() }
        #expect(rows.contains("\(id(done))\t1970-01-01T00:00:00Z\tcompleted\t30\t2\t1152\t500\t0"), "\(rows)")
        #expect(rows.contains { $0.hasPrefix(id(current)) && $0.contains("\trunning\t12.3\t2\t1000\t-\t-") } && rows.contains { $0.hasPrefix(id(cut)) && $0.contains("\tcutOff\t") })
        // Without the helper's word nobody knows whether it still runs.
        #expect(try text(.runs, now: nil, records: [cut]).last?.contains("\tunknown\t") == true)

        #expect(try text(.run(done.id), now: now, records: [done]).suffix(3) == ["3\tphone\tmovedUp\tap\t2412\t-\t250", "3.1\tphone\tmovedDown\tap\t2412\t-\t500", "9\tphone\tmovedUp\tap\t2412\t-\t1152"])
        // While it runs, the newest ones: there is no place yet to go on from.
        let newest = try text(.run(current.id), now: now, records: [current], newest: 1)
        #expect(newest.contains { $0.hasPrefix("9\t") } && !newest.contains { $0.hasPrefix("3\t") } && newest.last == "note\tno end yet: only the newest 1 of 2 events")
        // One that was cut off gets no more, so it is read page by page.
        let broken = try record([move(3, up: false, gap: 0.25), move(9, up: false, gap: 1)])
        #expect(try text(.runs, now: now, records: [broken]).last?.contains("\tcutOff\t30\t2\t-\t1000\t") == true)
        #expect(try text(.run(broken.id), now: now, records: [broken], newest: 1).contains { $0.hasPrefix("3\t") })
        #expect(try text(.run(UUID()), now: now, records: [done]).last?.hasPrefix("error\tno such run") == true)
    }
}
