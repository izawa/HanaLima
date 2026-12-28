import Foundation
import Testing
@testable import LimaKit

struct CreatedIsolationTests {
    private func vm(network: String = "[]", config: String) throws -> LimaInstance {
        try JSONDecoder().decode(LimaInstance.self, from: Data(
            "{\"name\":\"a\",\"status\":\"Stopped\",\"dir\":\"/a\",\"vmType\":\"hanalima\",\"network\":\(network),\"config\":\(config)}".utf8))
    }
    private let cutOff = #"{"mounts":[],"vmOpts":{"hanalima":{"usernet":false}}}"#

    @Test func whatLimasDefaultsAdded() throws {
        var options = CreateOptions(name: "a", template: "alpine", mountNone: true,
                                    setExpressions: [#".networks += [{"socket":"/net/lab.sock"}]"#, CreateOptions.withoutUsernet])
        let lab = #"[{"socket":"/net/lab.sock"}]"#
        #expect(options.unwanted(in: try vm(network: lab, config: cutOff), isolated: true).isEmpty)
        #expect(options.unwanted(in: try vm(network: #"[{"socket":"/net/lab.sock"},{"vzNAT":true},{"socket":"/net/la.sock"}]"#, config: cutOff), isolated: true)
                == [.nic("vzNAT"), .nic("socket:/net/la.sock")])
        #expect(options.unwanted(in: try vm(network: lab, config: #"{"mounts":[{"location":"/Users/a"}]}"#), isolated: true) == [.share("/Users/a"), .nic0])
        #expect(options.unwanted(in: try vm(config: "null"), isolated: true) == [.unreadable, .nic0])
        // NIC 0 stays for the first boot; NICs are still checked.
        options.setExpressions.removeLast()
        #expect(options.unwanted(in: try vm(network: #"[{"vzNAT":true}]"#, config: "{}"), isolated: true) == [.nic("vzNAT")])
    }

    @Test func theChosenFolderOnly() throws {
        let options = CreateOptions(name: "a", template: "alpine", mountNone: true, mountOnly: ["/work"])
        #expect(options.unwanted(in: try vm(config: #"{"mounts":[{"location":"/work","writable":false}]}"#), isolated: false).isEmpty)
        #expect(options.unwanted(in: try vm(config: #"{"mounts":[{"location":"/work","writable":true}]}"#), isolated: false) == [.share("/work")])
        // Not isolated, the home shared as chosen: nothing to check.
        let open = CreateOptions(name: "a", template: "alpine")
        #expect(open.unwanted(in: try vm(network: #"[{"vzNAT":true}]"#, config: #"{"mounts":[{"location":"/Users/a"}]}"#), isolated: false).isEmpty)
    }

    @Test func nic0AsTheDriverGetsIt() throws {
        let raw = try JSONValue.parseYAML("vmOpts: {hanalima: {usernet: false}}")
        #expect(InstanceConfig(raw: raw, effective: nil).usernet == false)
        // An override.yaml wins, and one that replaces the whole table drops the key.
        #expect(InstanceConfig(raw: raw, effective: try JSONValue.parseYAML("vmOpts: {hanalima: {usernet: true}}")).usernet == true)
        #expect(InstanceConfig(raw: raw, effective: try JSONValue.parseYAML("vmOpts: {hanalima: {clipboard: true}}")).usernet == nil)
    }
}
