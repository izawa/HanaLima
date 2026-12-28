import Foundation
import LimaKit
import NetworkKit
import Testing
import WirelessKit
@testable import AgentKit
@testable import MCPKit

struct AgentReachTests {
    private let networks = [VirtualNetwork(name: "inner", mode: .guestOnly, gateway: "10.20.0.254", prefixLength: 24),
                            VirtualNetwork(name: "lab", mode: .guestOnly, gateway: "10.21.0.254", prefixLength: 24),
                            VirtualNetwork(name: "nat", mode: .shared, gateway: "10.22.0.1", prefixLength: 24)]

    private func vm(nics: [String] = [], config: String = #"{"mounts":[],"vmOpts":{"hanalima":{"usernet":false}}}"#) throws -> LimaInstance {
        let nics = nics.map { name in name == "vzNAT" ? #"{"vzNAT":true}"# : "{\"socket\":\"\(networks.first { $0.name == name }!.socketPath)\"}" }
        let json = "{\"name\":\"a\",\"status\":\"Stopped\",\"dir\":\"/a\",\"vmType\":\"hanalima\",\"network\":[\(nics.joined(separator: ","))],\"config\":\(config)}"
        return try JSONDecoder().decode(LimaInstance.self, from: Data(json.utf8))
    }
    private func gains(_ vm: LimaInstance, _ made: AgentState.Reach?, wireless: Bool = false) -> [AgentReach.Gain] {
        AgentReach.gains(of: vm, made: made, networks: networks, ownsWireless: { _ in wireless })
    }

    @Test func whatThePersonAdded() throws {
        let made = AgentState.Reach(usernet: false, networks: ["inner"])
        #expect(try gains(vm(nics: ["inner"]), made).isEmpty)
        #expect(try gains(vm(), made).isEmpty, "less is fine")
        #expect(try gains(vm(nics: ["inner", "lab", "nat", "vzNAT"]), made) == [.network("lab"), .network("nat"), .network("vzNAT")])
        #expect(try gains(vm(config: #"{"mounts":[{"location":"/Users/a"}]}"#), made) == [.share("/Users/a", writable: false), .nic0])
        #expect(try gains(vm(config: "null"), made).contains(.unreadable), "unreadable")
        #expect(try gains(vm(config: "{}"), .init(usernet: true, networks: [])).isEmpty)
        let air = #"{"vmOpts":{"hanalima":{"wireless":{"network":"6F1C1C0E-6A0B-4F0E-9C38-0F2B0E3C1A11","mac":"02:00:00:00:00:01"}}}}"#
        #expect(try gains(vm(config: air), .init(usernet: true, networks: [])) == [.wireless])
    }

    /// Before the declaration was kept: any guest-only network and NIC 0 may be MCP's own.
    @Test func ledgersWithoutTheDeclaration() throws {
        #expect(try gains(vm(nics: ["inner", "lab"], config: "{}"), nil).isEmpty)
        #expect(try gains(vm(nics: ["nat"], config: "{}"), nil) == [.network("nat")])
        #expect(try gains(vm(config: #"{"mounts":[{"location":"/x"}]}"#), nil) == [.share("/x", writable: false)])
        let old = #"{"id":"6F1C1C0E-6A0B-4F0E-9C38-0F2B0E3C1A11","name":"a","job":"j1"}"#
        #expect(try JSONDecoder().decode(AgentState.LedgerVM.self, from: Data(old.utf8)).reach == nil)
    }

    @Test func textIsShownWithNothingHidden() {
        #expect(VisibleText.escaped("a\tb\n日本語 é 👍") == "a\tb\n日本語 é 👍")
        #expect(VisibleText.escaped("x\u{202E}y\u{200B}\r\u{1B}[2J\u{2028}") == "x‹U+202E›y‹U+200B›‹U+000D›‹U+001B›[2J‹U+2028›")
        #expect(VisibleText.script("a\n\n\n \n\nrm\n\nb") { "<\($0)>" } == "a\n<4>\nrm\n\nb")
        #expect(VisibleText.isPlainLine("2026-10-12 11:35") && VisibleText.isPlainLine("更新の前（1）"))
        #expect(!VisibleText.isPlainLine("a\nb") && !VisibleText.isPlainLine("a\u{2066}b") && !VisibleText.isPlainLine("a\u{3164}"))
    }
}
