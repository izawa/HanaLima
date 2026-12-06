import Foundation
import LimaKit
import Testing
@testable import NetworkKit

/// An L2 guest-only network with the real helper and two Alpine VMs: netd answers neither DHCP
/// nor ARP (B gets no address, and nothing answers for the server address the network had), a
/// DHCP server in A leases B an address, and a block still works. A lease file left from before
/// is removed. Needs `scripts/build-app.sh` first; don't run it alongside the other guest-only
/// E2E suites. While it runs, networks.json holds an L2 network, which builds without the mode
/// (v0.22 and older) can't read: don't open such a HanaLima meanwhile.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"))
struct GuestOnlyL2EndToEndTests {
    /// The gateway is the dormant address of a guest-only network switched to L2.
    var network: VirtualNetwork {
        VirtualNetwork(name: "e2e-l2", mode: .guestOnlyL2, gateway: "192.168.227.254", prefixLength: 24)
    }
    let vms = ["hanalima-e2e-l2-a", "hanalima-e2e-l2-b"]
    let macs = ["52:55:55:e2:12:01", "52:55:55:e2:12:02"]
    let agents = LaunchAgentManager()
    let client = LimaClient(limactlURL: LimaClient.locate()!)

    @Test(.timeLimit(.minutes(20)))
    func switchesOnlyAndAVMServesDHCP() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: ObservationEndToEndTests.bundledHelper.path), "run scripts/build-app.sh first")
        try HelperInstaller.installIfNeeded(from: ObservationEndToEndTests.bundledHelper)
        let network = network
        var saved = try NetworkStore.load().filter { $0.name != network.name }
        let original = saved
        saved.append(network)
        try NetworkStore.save(saved)
        let leases = NetworkPaths.leases(for: network.name)
        defer {
            agents.uninstall(network.name)
            try? NetworkStore.save(original)
            try? FileManager.default.removeItem(at: leases)
        }
        // A lease left from when netd addressed the network. Written before the agent: launchd
        // may start the helper as soon as it's registered.
        try FileManager.default.createDirectory(at: NetworkPaths.socketDirectory, withIntermediateDirectories: true)
        try Data("{\n\tname=lima-old\n\tip_address=192.168.227.9\n\thw_address=1,52:55:55:e2:12:9\n\tlease=0x7fffffff\n}\n".utf8).write(to: leases)
        try agents.install(network)
        let control = NetworkPaths.control(for: network.name).path
        _ = try NetdControl.send(.init(op: .status), to: control)  // starts the helper
        #expect(!FileManager.default.fileExists(atPath: leases.path), "the old lease file is gone")

        for vm in vms { _ = try? await drain(client.delete(vm, force: true)) }
        defer { E2ECleanup.deleteInstances(vms) }
        for (vm, mac) in zip(vms, macs) {
            _ = try await drain(client.create(CreateOptions(name: vm, template: "alpine", cpus: 1, memoryGiB: 1, diskGiB: 10, vmType: .vz)))
            _ = try await drain(client.edit(vm, set: [#".networks = [{"socket":"\#(network.socketPath)","macAddress":"\#(mac)"}]"#]))
        }
        for vm in vms { _ = try await drain(client.start(vm)) }
        let (a, b) = (vms[0], vms[1])

        // netd is silent: B's DHCP client gets nothing, and nothing answers ARP for the old server address.
        try await Task.sleep(for: .seconds(10))
        let before = try await sh(b, "ip -4 -o addr show lima0 && echo shown")  // "shown": the command ran
        #expect(before.hasSuffix("shown") && !before.contains("inet 192.168.227."), "\(before)")
        // An entry for the address shows B asked on lima0; no link-layer address, that nobody answered.
        let neighbor = try await sh(b, "sudo ip addr add 192.168.227.200/24 dev lima0 && "
            + "{ ping -I lima0 -c 2 -W 1 192.168.227.254 >/dev/null; ip neigh show 192.168.227.254 dev lima0; }")
        #expect(neighbor.contains("192.168.227.254") && !neighbor.contains("lladdr"), "\(neighbor)")
        _ = try await sh(b, "sudo ip addr del 192.168.227.200/24 dev lima0")
        #expect(try observation().answered.frames == 0)
        #expect(!FileManager.default.fileExists(atPath: leases.path))

        // A serves DHCP on the segment; B gets its lease from A.
        _ = try await sh(a, "sudo apk add -q dnsmasq")
        _ = try await sh(a, """
            sudo dhcpcd -x lima0 2>/dev/null; sudo ip addr flush dev lima0; sudo ip addr add 192.168.227.1/24 dev lima0 && \
            sudo dnsmasq --interface=lima0 --bind-interfaces --port=0 --dhcp-authoritative \
              --dhcp-range=192.168.227.100,192.168.227.150,1h --dhcp-leasefile=/tmp/e2e-l2.leases
            """)
        _ = try await sh(b, "sudo dhcpcd -n lima0")
        let addressB = try await lima0Address(b)
        #expect((100...150).contains(Int(addressB.split(separator: ".").last ?? "") ?? 0), "B: \(addressB)")
        #expect(try await sh(a, "cat /tmp/e2e-l2.leases").contains(macs[1]))
        #expect(try await sh(b, "ping -c 2 -W 2 192.168.227.1 >/dev/null && echo ok") == "ok")
        #expect(try observation().answered.frames == 0)
        #expect(!FileManager.default.fileExists(atPath: leases.path), "netd writes no lease file")

        // A block on B still applies.
        let block = try #require(try NetdControl.send(.init(op: .startFault, fault: .init(target: macs[1], block: true, seconds: 60)), to: control).faults?.first)
        #expect(try await sh(b, "ping -c 2 -W 1 192.168.227.1 >/dev/null && echo ok || echo none") == "none")
        _ = try NetdControl.send(.init(op: .stopFault, faultID: block.id), to: control)
        #expect(try await sh(b, "ping -c 3 -W 2 192.168.227.1 >/dev/null && echo ok") == "ok")

        for vm in vms { _ = try await drain(client.stop(vm)) }
    }

    private func observation() throws -> NetworkObservation {
        try #require(NetworkDaemonStatus.load(for: network.name)?.observation)
    }

    private func lima0Address(_ vm: String, tries: Int = 30) async throws -> String {
        for _ in 0..<tries {
            let out = try await sh(vm, "ip -4 -o addr show lima0 2>/dev/null")
            if let m = out.firstMatch(of: /inet (192\.168\.227\.\d+)/) { return String(m.1) }
            try await Task.sleep(for: .seconds(2))
        }
        throw NSError(domain: "e2e", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(vm): no address on lima0"])
    }

    private func sh(_ vm: String, _ script: String) async throws -> String {
        let out = try? await client.runner.run(["shell", vm, "sh", "-c", script])
        return (out?.stdoutString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@discardableResult
private func drain(_ s: AsyncThrowingStream<LogEntry, Error>) async throws -> [LogEntry] {
    var out: [LogEntry] = []
    for try await e in s { out.append(e) }
    return out
}
