import Foundation
import LimaKit
import Testing
@testable import NetworkKit

/// The mirror port (docs/17) with the real helper and three Alpine VMs on a guest-only network:
/// C sees nothing of A's pings to B until it becomes the mirror; then tcpdump in C (promiscuous)
/// sees each request and reply once, and netd's own ARP reply; C reaches nobody meanwhile; after
/// the stop, C is an ordinary port again; and the mirror ends when C disconnects. Needs
/// `scripts/build-app.sh` first; don't run it alongside the other guest-only E2E suites.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"))
struct MirrorEndToEndTests {
    var network: VirtualNetwork {
        VirtualNetwork(name: "e2e-mirror", mode: .guestOnly, gateway: "192.168.226.254", prefixLength: 24)
    }
    let vms = ["hanalima-e2e-mir-a", "hanalima-e2e-mir-b", "hanalima-e2e-mir-c"]
    let macs = ["52:55:55:e2:3a:01", "52:55:55:e2:3a:02", "52:55:55:e2:3a:03"]
    let agents = LaunchAgentManager()
    let client = LimaClient(limactlURL: LimaClient.locate()!)

    @Test(.timeLimit(.minutes(25)))
    func copiesTheSegmentToOnePort() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: ObservationEndToEndTests.bundledHelper.path), "run scripts/build-app.sh first")
        try HelperInstaller.installIfNeeded(from: ObservationEndToEndTests.bundledHelper)
        let network = network
        var saved = try NetworkStore.load().filter { $0.name != network.name }
        let original = saved
        saved.append(network)
        try NetworkStore.save(saved)
        defer {
            agents.uninstall(network.name)
            try? NetworkStore.save(original)
        }
        try agents.install(network)
        let control = NetworkPaths.control(for: network.name).path

        for vm in vms { _ = try? await drain(client.delete(vm, force: true)) }
        defer { E2ECleanup.deleteInstances(vms) }
        for (vm, mac) in zip(vms, macs) {
            _ = try await drain(client.create(CreateOptions(name: vm, template: "alpine", cpus: 1, memoryGiB: 1, diskGiB: 10, vmType: .vz)))
            _ = try await drain(client.edit(vm, set: [#".networks = [{"socket":"\#(network.socketPath)","macAddress":"\#(mac)"}]"#]))
        }
        for vm in vms { _ = try await drain(client.start(vm)) }
        let (a, b, c) = (vms[0], vms[1], vms[2])
        let addressA = try await lima0Address(a), addressB = try await lima0Address(b)
        _ = try await lima0Address(c)
        #expect(try await sh(c, "sudo apk add -q tcpdump >/dev/null && echo ok") == "ok")
        #expect(try await sh(a, "ping -c 2 -W 2 \(addressB) >/dev/null && echo ok") == "ok")  // both learned
        func pings() async throws { #expect(try await sh(a, "ping -c 3 -W 2 \(addressB) >/dev/null && echo ok") == "ok") }

        // Not the mirror yet: A's unicast to B never reaches C.
        #expect(try await watch(from: c, filter: "icmp and host \(addressA) and host \(addressB)", during: pings).isEmpty)

        // C becomes the mirror: one copy of each request and reply, and of netd's ARP reply.
        let status = try #require(NetworkDaemonStatus.load(for: network.name)?.observation)
        #expect(status.supportsMirror)
        let portC = try #require(status.ports.first { $0.connected && $0.macs.contains(macs[2]) }?.id)
        #expect(throws: NetdControl.Failure.self) {
            try NetdControl.send(.init(op: .startMirror, port: portC, runID: "another run"), to: control)
        }
        let mirror = try #require(try NetdControl.send(.init(op: .startMirror, port: portC, runID: status.runID), to: control).mirror)
        #expect(throws: NetdControl.Failure.self) {
            try NetdControl.send(.init(op: .startMirror, port: portC, runID: status.runID), to: control)
        }
        let seen = try await watch(from: c, filter: "(icmp and host \(addressA) and host \(addressB)) or arp") {
            try await pings()
            _ = try await sh(a, "sudo arping -c 1 -I lima0 192.168.226.254")
        }
        #expect(seen.filter { $0.contains("\(addressA) > \(addressB): ICMP echo request") }.count == 3, "\(seen)")
        #expect(seen.filter { $0.contains("\(addressB) > \(addressA): ICMP echo reply") }.count == 3, "\(seen)")
        #expect(seen.contains { $0.contains("Reply 192.168.226.254 is-at") }, "netd's ARP reply: \(seen)")
        // C sends onto the segment no more.
        #expect(try await sh(c, "ping -c 2 -W 1 \(addressA) >/dev/null && echo ok || echo none") == "none")
        #expect(try NetworkDaemonStatus.load(for: network.name)?.observation?.mirror?.id == mirror.id)

        // Stopped: C is an ordinary port again.
        #expect(throws: NetdControl.Failure.self) { try NetdControl.send(.init(op: .stopMirror), to: control) }
        _ = try NetdControl.send(.init(op: .stopMirror, mirrorID: mirror.id), to: control)
        #expect(try await watch(from: c, filter: "icmp and host \(addressA) and host \(addressB)", during: pings).isEmpty)
        #expect(try await sh(c, "ping -c 3 -W 2 \(addressA) >/dev/null && echo ok") == "ok")

        // C disconnects: its mirror ends with it.
        _ = try NetdControl.send(.init(op: .startMirror, port: portC, runID: status.runID), to: control)
        _ = try await drain(client.stop(c))
        try await Task.sleep(for: .seconds(2))
        let after = try #require(NetworkDaemonStatus.load(for: network.name)?.observation)
        #expect(after.mirror == nil)

        for vm in [a, b] { _ = try await drain(client.stop(vm)) }
    }

    /// What tcpdump in `vm` prints for `filter` on lima0 while `traffic` runs (about 12 seconds).
    /// Requires that tcpdump listened and ran until the timeout ended it, so an empty result means "nothing seen".
    private func watch(from vm: String, filter: String, during traffic: () async throws -> Void) async throws -> [String] {
        async let output = sh(vm, "sudo timeout 12 tcpdump -n -l -i lima0 '\(filter)' 2>&1; echo \"exit $?\"")
        try await Task.sleep(for: .seconds(3))  // tcpdump is listening
        try await traffic()
        let lines = try await output.split(separator: "\n").map(String.init)
        // tcpdump prints its counts when the timeout's SIGTERM ends it (and then exits 0).
        #expect(lines.contains { $0.contains("listening on lima0") } && lines.contains { $0.hasSuffix("packets captured") }, "\(lines)")
        return lines.filter { $0.contains(" > ") || $0.contains("ARP") }
    }

    private func lima0Address(_ vm: String) async throws -> String {
        for _ in 0..<30 {
            let out = try await sh(vm, "ip -4 -o addr show lima0 2>/dev/null")
            if let m = out.firstMatch(of: /inet (192\.168\.226\.\d+)/) { return String(m.1) }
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
