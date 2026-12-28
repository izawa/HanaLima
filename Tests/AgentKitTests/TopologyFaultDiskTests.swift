import Foundation
import Testing
@testable import AgentKit
import MCPKit

private func facts(_ canUseCustomDevices: Bool = true) -> PlannerFacts {
    .init(vms: [], networks: [], ownedNetworks: [], templates: [.init(name: "default")],
          physicalMemory: 16 * 1_073_741_824, runningMemory: 0, hasDriver: true, canUseCustomDevices: canUseCustomDevices)
}

private func spec(_ size: Int?) -> TopologySpec { .init(vms: [.init(ref: "db", faultDiskGiB: size)]) }

@Test(arguments: [1, 2, 4096]) func faultDiskSizesAreAccepted(size: Int) throws {
    let decoded = TopologySpec.decode(["vms": [["ref": "db", "faultDiskGiB": .number(Double(size))]]])
    #expect(decoded.problems.isEmpty)
    #expect(decoded.spec?.vms.first?.faultDiskGiB == size)
}

@Test(arguments: [MCPKit.JSONValue.number(0), .number(4097), .number(1.5), .string("2"), .bool(true)])
func badFaultDiskSizesAreRefused(size: MCPKit.JSONValue) {
    let problems = TopologySpec.decode(["vms": [["ref": "db", "faultDiskGiB": size]]]).problems
    #expect(problems.contains { $0.code == "INVALID" && $0.path == "/vms/0/faultDiskGiB" })
}

@Test func faultDiskIsNotADefault() {
    let decoded = TopologySpec.decode(["defaults": ["faultDiskGiB": 2], "vms": [["ref": "db"]]])
    #expect(!decoded.problems.isEmpty)
}

@Test func faultDiskIsPlannedAndFingerprinted() throws {
    let plain = TopologyPlanner.plan(spec(nil), facts: facts()), two = TopologyPlanner.plan(spec(2), facts: facts())
    let three = TopologyPlanner.plan(spec(3), facts: facts())
    #expect(two.problems.isEmpty && otherApprovals(two).isEmpty)
    #expect(two.vms.first?.faultDiskGiB == 2)
    #expect(two.text(planID: "p", expires: .now).contains(" faultDisk=2GiB"))
    #expect(!plain.text(planID: "p", expires: .now).contains("faultDisk"))
    #expect(Set([plain, two, three].map(\.fingerprint)).count == 3)
    #expect(Set([plain, two, three].compactMap { $0.vms.first?.fingerprint }).count == 3)
    // The plan's own hash covers the size even if the VM's didn't.
    var changed = two
    changed.vms[0].faultDiskGiB = 3
    #expect(changed.fingerprint != two.fingerprint)
}

@Test func faultDiskNeedsMacOS27() {
    let plan = TopologyPlanner.plan(spec(2), facts: facts(false))
    #expect(plan.problems.map(\.code) == ["UNSUPPORTED"] && plan.problems.first?.path == "/vms/0/faultDiskGiB")
    #expect(TopologyPlanner.plan(spec(nil), facts: facts(false)).problems.isEmpty)
}

@Test func anExistingVMIsReusedOnlyWithItsFaultDisk() throws {
    let made = try #require(TopologyPlanner.plan(spec(2), facts: facts()).vms.first)
    func problems(_ size: Int?, settings: String?, canUseCustomDevices: Bool = true) -> [String] {
        var facts = facts(canUseCustomDevices)
        facts.vms = [.init(name: "db", id: .init(), ownedByMCP: true,
                           made: .init(fingerprint: made.fingerprint, madeSettings: settings, settings: "s1", usernet: true,
                                       group: nil, bootstrapPending: false))]
        return TopologyPlanner.plan(spec(size), facts: facts).problems.map(\.code)
    }
    #expect(problems(2, settings: "s1") == [])
    #expect(problems(3, settings: "s1") == ["CONFLICT"])
    #expect(problems(nil, settings: "s1") == ["CONFLICT"])
    // Moved to a Mac where the driver would refuse to start it.
    #expect(problems(2, settings: "s1", canUseCustomDevices: false) == ["UNSUPPORTED"])
    // The build ended before the disk was attached.
    #expect(problems(2, settings: nil) == ["CONFLICT"])
}
