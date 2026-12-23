import Testing
@testable import LimaKit

struct UsernetHostsTests {
    private func zones(_ hosts: [String: String]) -> [String: [String: String]] {
        UsernetHosts.zones(hosts: hosts, gateway: "192.168.5.2")
    }
    private let mac = ["lima.internal.": ["host": "192.168.5.2"]]

    @Test func dockerTemplateNameFollowsTheMac() {
        #expect(zones(["host.docker.internal": "host.lima.internal"])
                == ["docker.internal.": ["host": "192.168.5.2"], "lima.internal.": ["host": "192.168.5.2"]])
    }

    @Test func alwaysNamesTheMac() {
        #expect(zones([:]) == mac)
        #expect(zones(["host.lima.internal": "10.0.0.1"]) == mac)
    }

    @Test(arguments: ["mirror.example.org", "example.org", "nodot", "internal", "db.internal", ".internal",
                      ".dev.internal", "mirror.corp.internal", "a.b.docker.internal", "host.docker.internal.", "sp ace.docker.internal"])
    func leavesOutOtherNames(name: String) {
        #expect(zones([name: "10.0.0.1"]) == mac)
    }

    @Test(arguments: ["127.1", "10.0.0.01", "10.0.0.256", "+1.0.0.1", "fd00::1", "", "missing.internal", "b.loop"])
    func aBadValueCostsOnlyItsOwnName(value: String) {
        #expect(zones(["bad.lima.internal": value, "b.loop": "c.loop", "c.loop": "b.loop"]) == mac)
    }
}
