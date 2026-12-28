import AgentKit
import Foundation
import LimaKit
import Testing
import WirelessKit
@testable import NetworkKit

/// Roaming (docs/35) with real guests, set up by the provisioning examples alone: two access points
/// joined by a guest-only network, a station that walks from one to the other and back while a TCP
/// connection to a VM on the wire goes on, first with ordinary connections and then with 802.11r.
/// Needs `scripts/build-app.sh` first, macOS 27 and the Internet (packages). About 2.5 minutes. Don't
/// run it alongside the guest-only E2E suites. `HANALIMA_E2E_KEEP=1` leaves everything in place.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1" && ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 27, minorVersion: 0, patchVersion: 0))))
struct RoamingEndToEndTests {
    private let wire = VirtualNetwork(name: "e2e-roam", mode: .guestOnly, gateway: "192.168.225.254", prefixLength: 24)
    private let air = "hanalima-e2e-roam"
    private let ap1 = "hanalima-e2e-roam-ap1", ap2 = "hanalima-e2e-roam-ap2", phone = "hanalima-e2e-roam-phone", peer = "hanalima-e2e-roam-peer"
    private let client = LimaClient(limactlURL: LimaClient.locate()!,
                                    environment: ProcessInfo.processInfo.environment.merging(["LIMA_DRIVERS_PATH": WirelessEndToEndTests.drivers.path]) { $1 })

    @Test(.timeLimit(.minutes(15)))
    func aConnectionOutlivesTheWalk() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: WirelessEndToEndTests.command), "run scripts/build-app.sh first")
        let vms = [ap1, ap2, phone, peer]
        func cleanUp() {
            E2ECleanup.deleteInstances(vms, environment: ["LIMA_DRIVERS_PATH": WirelessEndToEndTests.drivers.path])
            _ = try? wireless("delete", air)
            LaunchAgentManager().uninstall(wire.name)
            if let networks = try? NetworkStore.load(), networks.contains(where: { $0.name == wire.name }) { try? NetworkStore.save(networks.filter { $0.name != wire.name }) }
            try? FileManager.default.removeItem(at: NetworkPaths.leases(for: wire.name))
        }
        cleanUp()
        defer { if ProcessInfo.processInfo.environment["HANALIMA_E2E_KEEP"] != "1" { cleanUp() } }
        try HelperInstaller.installIfNeeded(from: ObservationEndToEndTests.bundledHelper)
        try NetworkStore.save(NetworkStore.load() + [wire])
        try LaunchAgentManager().install(wire)
        try wireless("create", air)
        // One band, so that every move is one between the VMs. One after another by some seconds: see WirelessEndToEndTests.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (i, vm) in vms.enumerated() {
                group.addTask {
                    try await Task.sleep(for: .seconds(8 * i))
                    var set = [".containerd = {\"system\":false,\"user\":false}"], packages = "iperf3"
                    if vm != phone { set.append(#".networks = [{"socket":"\#(wire.socketPath)","macAddress":"52:55:55:e2:25:0\#(i + 1)"}]"#) }
                    if vm == ap1 || vm == ap2 {
                        set.append(try example(.wifiAccessPoint, ["BAND5": "off", "UPLINK": "lima0", "CHANNEL24": vm == ap1 ? "1" : "11", "FAST_ROAMING": "on"]))
                        packages = ""
                    } else if vm == phone {
                        set.append(try example(.wifiStation, ["SCAN_INTERVAL": "5"]))
                    }
                    try await drain(client.create(CreateOptions(name: vm, template: "ubuntu-26.04", cpus: 2, memoryGiB: 2, diskGiB: 10, vmType: .hanalima, mountNone: true)))
                    try await drain(client.edit(vm, set: set))
                    if vm != peer { try wireless("attach", air, vm) }
                    if vm == phone { try wireless("loss", air, ap2, phone, "98") }
                    try await drain(client.start(vm))
                    if !packages.isEmpty { try await sh(vm, "export DEBIAN_FRONTEND=noninteractive; apt-get update -q; apt-get install -qy \(packages)") }
                }
            }
            try await group.waitForAll()
        }
        let network = try #require(try WirelessNetwork.all().networks.first { $0.name == air })
        let server = try await sh(peer, "iperf3 -s -D; ip -4 -br address show dev lima0 | awk '{ sub(\"/.*\", \"\", $3); print $3 }'")
        #expect(try await sh(ap1, "ip -4 -br address show dev lima0; ip -4 -br address show dev br-wifi").contains("192.168.") == false)
        // The addresses come from the wire, and the way to the Internet stays.
        let address = "ip -4 -br address show dev wlan0 | awk '{ print $3 }'"
        let before = try await sh(phone, "for i in $(seq 300); do ping -q -c 1 -W 1 \(server) >/dev/null 2>&1 && break; sleep 0.1; done; \(address)")
        #expect(server.hasPrefix("192.168.225.") && before.hasPrefix("192.168.225."), "\(server) \(before)")
        #expect(try await sh(phone, "ip route show default").contains("wlan0") == false)

        let file = FileManager.default.temporaryDirectory.appending(path: "hanalima-e2e-walk.yaml")
        try """
            tracks:
              - between: [\(ap1), \(phone)]
                loss: [[0, 50], [4, 98], [18, 98], [22, 50], [38, 50]]
              - between: [\(ap2), \(phone)]
                loss: [[0, 98], [4, 50], [18, 50], [22, 98], [38, 98]]
            """.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        for isFast in [false, true] {
            if isFast {
                let script = try #require(ProvisionExamples.example(.wifiStation).entries.last?.script)
                try await sh(phone, "sed -i 's/^FAST_ROAMING=.*/FAST_ROAMING=on/' /etc/hanalima/wifi.conf\necho \(Data(script.utf8).base64EncodedString()) | base64 -d | sh")
                try await sh(phone, "for i in $(seq 300); do ping -q -c 1 -W 1 \(server) >/dev/null 2>&1 && break; sleep 0.1; done")
            }
            try wireless("run", air, file.path)
            let result = try await sh(phone, """
                (timeout 37 ip monitor address dev wlan0 > /tmp/address || true) &
                ping -q -i 0.02 -w 36 \(server) > /tmp/ping || true &
                iperf3 -J -c \(server) -b 5M -t 36 > /tmp/tcp && echo ended well || true
                python3 -c 'import json; print(json.load(open("/tmp/tcp"))["end"]["sum_received"]["bytes"])'
                wait; grep -c Deleted /tmp/address || true; grep loss /tmp/ping; wpa_cli -i wlan0 status | grep ^key_mgmt; \(address)
                """)
            let lines = result.split(separator: "\n")
            #expect(lines.first == "ended well" && Int(lines[1]) ?? 0 > 15_000_000, "one connection: \(result)")
            #expect(lines[2] == "0", "the address stays: \(result)")
            #expect(result.contains(isFast ? "key_mgmt=FT-" : "key_mgmt=SAE") && result.hasSuffix(before), "\(result)")
            for _ in 0..<50 where try WirelessControl.send(.init(), to: network.id).scenario != nil { try await Task.sleep(for: .milliseconds(200)) }
            let record = try #require(ScenarioRecord.all(of: network.id).first)
            print(try wireless("record", air), result)
            // The same for an AI (docs/14).
            let radios = Radios(of: network.id, among: try await client.list())
            let told = WirelessInspection(network, radios, now: try WirelessControl.send(.init(), to: network.id), records: [record])
            func text(_ part: WirelessInspection.Part) -> String { told.details(part, page: { $0 }, newest: 20) }
            #expect(text(.state).contains("\n\(phone)\tup\tconnected\t\(ap1)\t") && text(.runs).contains("\tcompleted\t38\t2\t"), "\(text(.state))\n\(text(.runs))")
            #expect(text(.run(record.id)).contains("\t\(phone)\tmovedUp\t\(ap2)\t2462\t-\t"), "\(text(.run(record.id)))")
            print(text(.state), text(.links), text(.runs), text(.run(record.id)), separator: "\n")
            let moves = record.events.compactMap { if case .handover(let move) = $0 { move } else { nil } }
            for isUp in [true, false] {
                let path = moves.filter { $0.isUp == isUp }
                #expect(path.map { record.name(of: $0.from.nic) } == [ap1, ap2] && path.map { record.name(of: $0.to.nic) } == [ap2, ap1], "\(path)")
                #expect(path.map(\.to.frequency) == [2462, 2412])
                // There was data all the time. Coming back takes over a second without 802.11r.
                #expect(path.allSatisfy { ($0.gap ?? 0) > 0 && $0.gap! < (isFast ? 1 : 5) }, "\(path)")
            }
        }
    }

    private func example(_ id: ProvisionExample.ID, _ settings: [String: String]) throws -> String {
        var entries = ProvisionExamples.example(id).entries
        for (key, value) in settings {
            let line = try #require(entries[0].content.split(separator: "\n").first { $0.hasPrefix("\(key)=") })
            entries[0].content = entries[0].content.replacingOccurrences(of: "\n\(line)\n", with: "\n\(key)=\(value)\n")
        }
        return ".provision = \(JSONValue.array(entries.map(\.json)).yqText)"
    }

    @discardableResult
    private func wireless(_ arguments: String...) throws -> String { try WirelessEndToEndTests.tool(WirelessEndToEndTests.command, arguments) }

    @discardableResult
    private func sh(_ vm: String, _ script: String) async throws -> String {
        try await client.runner.run(["shell", "--workdir=/", vm, "sudo", "bash", "-c", "set -e\n" + script]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func drain(_ stream: AsyncThrowingStream<some Sendable, Error>) async throws { for try await _ in stream {} }
}
