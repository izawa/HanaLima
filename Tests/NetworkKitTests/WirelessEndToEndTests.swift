import Foundation
import LimaKit
import Testing
import WirelessKit
@testable import NetworkKit

/// The simulated Wi-Fi network (docs/35) with three real guests, which know nothing of HanaLima:
/// from the first boot of an unchanged image, with Linux's default of two radios and ordinary
/// hostapd and wpa_supplicant, set up by the provisioning examples but for one station. An 802.11ax access point (WPA2 and WPA3), one station of each kind;
/// the speed follows the signal; a station out of reach is lost and comes back; two stations share
/// the air; the network survives its helper. Needs `scripts/build-app.sh` first, macOS 27 and the
/// Internet (packages). About 4 minutes. `HANALIMA_E2E_KEEP=1` leaves everything in place.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1" && ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 27, minorVersion: 0, patchVersion: 0))))
struct WirelessEndToEndTests {
    static let drivers = URL(filePath: FileManager.default.currentDirectoryPath)
        .appending(path: "build/HanaLima.app/Contents/Helpers/HanaLimaDriver.app/Contents/MacOS")

    /// Its radio is what `hanalima-wireless attach` gave it.
    private final class Guest: @unchecked Sendable {
        let vm: String
        /// Of a station of the example, what DHCP gave it.
        var ip: String
        var nic = UUID()
        var mac = MACBytes([0, 0, 0, 0, 0, 0])!
        init(_ name: String, _ number: Int) {
            vm = "hanalima-e2e-wl-\(name)"
            ip = "10.77.0.\(number)"
        }
    }

    private let ap = Guest("ap", 1), wpa3 = Guest("s1", 2), wpa2 = Guest("s2", 3)
    private var guests: [Guest] { [ap, wpa3, wpa2] }
    private let name = "hanalima-e2e-wireless", copy = "hanalima-e2e-wl-copy"
    private var network: WirelessNetwork {
        get throws { try #require(try WirelessNetwork.all().networks.first { $0.name == name }) }
    }
    private let client = LimaClient(limactlURL: LimaClient.locate()!,
                                    environment: ProcessInfo.processInfo.environment.merging(["LIMA_DRIVERS_PATH": drivers.path]) { $1 })

    @Test(.timeLimit(.minutes(20)))
    func guestsTalkOverWiFi() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: Self.command), "run scripts/build-app.sh first")
        let keep = ProcessInfo.processInfo.environment["HANALIMA_E2E_KEEP"] == "1"
        E2ECleanup.deleteInstances(guests.map(\.vm) + [copy])
        // Of a run that was kept or interrupted.
        _ = try? wireless("delete", name)
        defer {
            if !keep {
                E2ECleanup.deleteInstances(guests.map(\.vm) + [copy], environment: ["LIMA_DRIVERS_PATH": Self.drivers.path])
                _ = try? wireless("delete", name)
            }
        }
        try wireless("create", name)
        let network = try network
        // One after another by some seconds: three at once have failed to boot for other reasons.
        try await each { index, guest in
            try await Task.sleep(for: .seconds(8 * index))
            try await drain(client.create(CreateOptions(name: guest.vm, template: "ubuntu-26.04", cpus: 2, memoryGiB: 2, diskGiB: 10,
                                                        vmType: .hanalima, mountNone: true)))
            let example: ProvisionExample.ID? = index == 0 ? .wifiAccessPoint : index == 1 ? .wifiStation : nil
            try await drain(client.edit(guest.vm, set: [".containerd = {\"system\":false,\"user\":false}"]
                + (example.map { [".provision = \(JSONValue.array(ProvisionExamples.example($0).entries.map(\.json)).yqText)"] } ?? [])))
            try wireless("attach", name, guest.vm)
            let radio = try #require(try await client.list().first { $0.name == guest.vm }?.config?["vmOpts"]?["hanalima"]?["wireless"])
            guest.nic = try #require(radio["nic"]?.stringValue.flatMap(UUID.init(uuidString:)))
            guest.mac = try #require(radio["mac"]?.stringValue.flatMap(MACBytes.init(string:)))
            try await drain(client.start(guest.vm))
            #expect(try await sh(guest, "cat /sys/class/net/wlan0/address /sys/class/net/wlan1/address").split(separator: "\n").map(String.init)
                == [guest.mac.description, guest.mac.next.description])
            try await sh(guest, """
                export DEBIAN_FRONTEND=noninteractive
                apt-get update -q; apt-get install -qy wpasupplicant iw iperf3 wireless-regdb
                """)
        }

        try await sh(ap, """
            iperf3 -s -D -p 5201; iperf3 -s -D -p 5202
            """)
        try await sh(wpa2, """
            printf 'ctrl_interface=/run/wpa_supplicant\\nnetwork={\\n ssid="HanaLima"\\n psk="hanalima-wifi"\\n key_mgmt=WPA-PSK\\n ieee80211w=1\\n freq_list=5180\\n}\\n' > /root/sta.conf
            ip link set wlan0 up
            wpa_supplicant -B -i wlan0 -c /root/sta.conf -f /var/log/wpa.log
            ip address add \(wpa2.ip)/24 dev wlan0
            """)
        for guest in [wpa3, wpa2] {
            try await waitForLink(guest, up: true)
            #expect(try await sh(guest, "wpa_cli -i wlan0 status").contains(guest.vm == wpa3.vm ? "key_mgmt=SAE" : "key_mgmt=WPA2-PSK"))
        }
        wpa3.ip = try await address(wpa3)
        #expect(wpa3.ip.hasPrefix("10.77.0.1") && wpa3.ip.count == 11, "\(wpa3.ip)")
        // The Internet stays where it was.
        #expect(try await sh(wpa3, "ip route show default; resolvectl dns wlan0").contains("10.77.0") == false)

        // The 5 GHz radio comes up later, and a station that looked before that stays at 2.4 GHz.
        try await configure(wpa3, .wifiStation, "wifi.conf", ["BANDS": "5"])
        try await waitForLink(wpa3, up: true)

        // Near the access point: fast both ways, at an 802.11ax rate, with the signal the loss gives.
        #expect(try await sh(wpa3, "iw dev wlan0 link").contains("signal: -37 dBm"))
        let near = try await speed(wpa3), nearDown = try await speed(wpa3, down: true)
        // How fast that gets depends on the Mac and the build (about 450 Mbit/s with a release
        // build, 130 with debug), so only the slower links below are held to a speed.
        #expect(near > 50 && nearDown > 50, "\(near) up, \(nearDown) down (Mbit/s)")
        // The best of what both can do; the air never chooses less at this distance.
        let rate = try link(from: wpa3, to: ap)?.rate
        #expect(rate == "802.11ax 80 MHz MCS11 x2")
        let report = try wireless("show", name)
        #expect(report.contains("802.11ax 80 MHz MCS11 x2") && !report.contains("no radio"), "\(report)")
        // Who is connected how, without asking the guests.
        let ax = PHYProfile(standard: "802.11ax", width: 80)
        #expect(try state(of: ap) == nil && state(of: wpa3)?.state == .connected && state(of: wpa3)?.profile == ax && state(of: wpa3)?.accessPoint == ap.mac.description)
        #expect(try state(of: wpa2)?.state == .connected && state(of: wpa2)?.profile == ax)
        #expect(try WirelessControl.send(.init(), to: network.id).accessPoints.map(\.profile) == [PHYProfile(standard: "802.11ax", width: 20), ax])
        // Not with VMs attached.
        #expect(throws: (any Error).self) { try wireless("delete", name) }
        let ping = try await sh(wpa3, "ping -q -i 0.01 -c 300 \(ap.ip) | tail -2")
        #expect(ping.contains(" 0% packet loss"), "\(ping)")
        // Between the stations, by way of the access point.
        #expect(try await sh(wpa3, "ping -q -i 0.05 -c 20 \(wpa2.ip) | grep loss").contains(" 0% packet loss"))

        // Two stations at the same distance get about the same.
        async let one = speed(wpa3, port: 5201), two = speed(wpa2, port: 5202)
        let shares = try await [one, two]
        #expect(shares.min()! > shares.max()! * 0.7, "\(shares) Mbit/s")
        // The drivers keep nothing of what they passed on, by now some hundred MB each way.
        let home = try await client.limaHome()
        for guest in guests {
            let driver = home.appending(path: "\(guest.vm)/hanalima.pid")
            let pid = try #require(Int32(try String(contentsOf: driver, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
            let footprint = try #require(VMProcess.reading(pid: pid)).footprint
            #expect(footprint < 200 << 20, "\(guest.vm): \(footprint >> 20) MB")
        }

        // Without a look around for something better, which takes time off the air and may end in the other band.
        try await configure(wpa3, .wifiStation, "wifi.conf", ["BANDS": "5", "ROAMING": "off"])
        try await expect(wpa3, ax, 5180)

        // Farther away, slower, at once and for new connections too; and only that station.
        try lose(88, wpa3)
        let far = try await speed(wpa3)
        #expect(far > 90 && far < 150, "\(far) Mbit/s at 88 dB")
        #expect(try link(from: wpa3, to: ap)?.rate != rate)
        #expect(try await sh(wpa2, "iw dev wlan0 link").contains("signal: -37 dBm"))
        try lose(93, wpa3)
        let farther = try await speed(wpa3)
        #expect(farther > 30 && farther < 75, "\(farther) Mbit/s at 93 dB")

        // Out of reach, and back without anyone's help.
        try lose(130, wpa3)
        try await waitForLink(wpa3, up: false)
        for _ in 0..<150 where try state(of: wpa3)?.state != .disconnected { try await Task.sleep(for: .milliseconds(200)) }
        #expect(try state(of: wpa3)?.state == .disconnected && state(of: wpa2)?.state == .connected)
        #expect(try await sh(wpa2, "ping -q -i 0.05 -c 20 \(ap.ip) | grep loss").contains(" 0% packet loss"))
        try lose(nil, wpa3)
        try await waitForLink(wpa3, up: true)
        let back = try await speed(wpa3)
        #expect(try state(of: wpa3)?.state == .connected && state(of: wpa3)?.profile == ax)
        #expect(back > 50, "\(back) Mbit/s after coming back")

        // A scenario: slowly away with the wildest variation there is, then a jump out of reach, for long enough to be lost. It goes on
        // by itself, nothing else may change the losses, and afterwards they are as before.
        try lose(55, wpa2)
        let file = FileManager.default.temporaryDirectory.appending(path: "hanalima-e2e-\(UUID().uuidString).yaml")
        defer { try? FileManager.default.removeItem(at: file) }
        try "tracks:\n  - between: [\(ap.vm), \(wpa3.vm)]\n    loss: [[0, 30], [10, 42], [10, 150], [22, 150]]\n    variation: 20\n    interval: 0.1\nseed: 7\n".write(to: file, atomically: true, encoding: .utf8)
        try wireless("run", name, file.path)
        let walking = try await speed(wpa3)
        #expect(walking > back / 2, "\(walking) Mbit/s while the loss changes all the time, \(back) before")
        #expect(throws: (any Error).self) { try lose(60, wpa2) }
        #expect(throws: (any Error).self) { try wireless("save", name) }
        #expect(throws: (any Error).self) { try wireless("run", name, file.path) }
        #expect(try wireless("show", name).contains("scenario running"))
        try await waitForLink(wpa3, up: false)
        #expect(try await sh(wpa2, "ping -q -i 0.05 -c 20 \(ap.ip) | grep loss").contains(" 0% packet loss"))
        for _ in 0..<150 where try WirelessControl.send(.init(), to: network.id).scenario != nil { try await Task.sleep(for: .milliseconds(200)) }
        try await waitForLink(wpa3, up: true)
        #expect(try WirelessControl.send(.init(), to: network.id).losses.map(\.dB) == [55, 55])
        // What the air saw of it, with the VMs' names. The first two were connected before.
        let record = try wireless("record", name)
        print(record)
        #expect(record.contains("completed after 22 s") && record.components(separatedBy: "was connected").count == 3, "\(record)")
        #expect(record.split(separator: "\n").contains { $0.contains("\(wpa3.vm)  disconnected") }, "\(record)")
        // Stopped early.
        try wireless("run", name, file.path)
        try wireless("stop", name)
        #expect(try wireless("record", name).contains("run 1 of 2") && wireless("record", name).contains("stopped after"))
        #expect(try WirelessControl.send(.init(), to: network.id).scenario == nil)
        #expect(throws: (any Error).self) { try wireless("stop", name) }
        try await expect(wpa3, ax, 5180)

        // Of these two, only the first is there when the helper has started again.
        try lose(60, wpa2)
        try wireless("save", name)
        try lose(70, wpa2)
        #expect(try wireless("show", name).contains("70*"))

        // The helper dies. launchd starts another, the drivers connect again, the guests notice little.
        let helperProcess = ["-f", "hanalima-netd.* --wireless \(network.id)"]
        let before = try Self.tool("/usr/bin/pgrep", helperProcess)
        #expect(!before.isEmpty)
        _ = try Self.tool("/usr/bin/pkill", ["-KILL"] + helperProcess)
        for _ in 0..<150 where (try? WirelessControl.send(.init(), to: network.id).connected.count) != 3 { try await Task.sleep(for: .milliseconds(200)) }
        #expect(try WirelessControl.send(.init(), to: network.id).connected.count == 3)
        #expect(try Self.tool("/usr/bin/pgrep", helperProcess) != before)
        #expect(try WirelessControl.send(.init(), to: network.id).losses.map(\.dB) == [60, 60])
        try await waitForLink(wpa3, up: true)
        #expect(try await sh(wpa3, "for i in $(seq 60); do ping -q -c 1 -W 1 \(ap.ip) >/dev/null && break; done; ping -q -i 0.05 -c 20 \(ap.ip) | grep loss").contains(" 0% packet loss"))
        let again = try await speed(wpa3)
        #expect(again > 50, "\(again) Mbit/s with the new helper")

        #expect(try link(from: wpa3, to: ap)?.rate == rate)
        #expect(try state(of: wpa3)?.state == .connected)

        // With the wrong password it is let in at first, but never counts as connected.
        try await sh(wpa2, "wpa_cli -i wlan0 set_network 0 psk '\"not-the-password\"' && wpa_cli -i wlan0 reassociate; wpa_cli -i wlan0 disconnect; wpa_cli -i wlan0 reconnect")
        var states: Set<Air.Station.State> = []
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(200))
            if let now = try state(of: wpa2)?.state { states.insert(now) }
        }
        #expect(!states.contains(.connected) && states.contains(.joining), "\(states)")
        try await sh(wpa2, "wpa_cli -i wlan0 set_network 0 psk '\"hanalima-wifi\"' && wpa_cli -i wlan0 enable_network 0 && wpa_cli -i wlan0 reassociate")
        try await waitForLink(wpa2, up: true)

        // At the next boot, out of reach at first: that doesn't hold it up. The service finds the
        // radio's own address in place, and connects by itself once it can.
        try await drain(client.stop(wpa3.vm))
        try lose(130, wpa3)
        let clock = ContinuousClock(), begin = clock.now
        try await drain(client.start(wpa3.vm))
        #expect(clock.now - begin < .seconds(90), "networkd must not wait for wlan0")
        #expect(try await sh(wpa3, "cat /sys/class/net/wlan0/address") == wpa3.mac.description)
        #expect(try await sh(wpa3, "udevadm info /sys/class/net/wlan0 | grep ID_NET_LINK_FILE").contains("10-hanalima-wlan0.link"))
        try lose(nil, wpa3)
        try await waitForLink(wpa3, up: true)
        #expect(try await address(wpa3) == wpa3.ip)

        // What the station can do, and what the access point offers, decide which band and standard they use.
        for (bands, newest, standard, width, frequency) in [("2.4", "ax", "802.11ax", 20, 2412), ("2.4", "n", "802.11n", 20, 2412), ("2.4", "g", "802.11g", 20, 2412),
                                                            ("5", "n", "802.11n", 40, 5180), ("5", "g", "802.11a", 20, 5180), ("both", "ax", "802.11ax", 80, 5180)] {
            try await configure(wpa3, .wifiStation, "wifi.conf", ["BANDS": bands, "MAX_STANDARD": newest])
            try await expect(wpa3, PHYProfile(standard: standard, width: width), UInt32(frequency))
        }
        // Too far for 5 GHz, but not for 2.4: it finds that by itself. When it moves is up to its
        // Linux, which waits longer each time that a beacon still gets through (8 to 24 s in 20 tries).
        try lose(108, wpa3)
        try await expect(wpa3, PHYProfile(standard: "802.11ax", width: 20), 2412, within: 90)
        try lose(nil, wpa3)
        for (band24, band5, standard, width, frequency) in [("b", "off", "802.11b", 20, 2412), ("n", "ac", "802.11ac", 80, 5180), ("ax", "a", "802.11a", 20, 5180)] {
            try await configure(ap, .wifiAccessPoint, "wifi-ap.conf", ["BAND24": band24, "BAND5": band5])
            try await configure(wpa3, .wifiStation, "wifi.conf", ["BANDS": band5 == "off" ? "both" : "5"])
            try await expect(wpa3, PHYProfile(standard: standard, width: width), UInt32(frequency))
        }
        await #expect(throws: (any Error).self) { try await configure(ap, .wifiAccessPoint, "wifi-ap.conf", ["BAND24": "off", "BAND5": "off"]) }
        await #expect(throws: (any Error).self) { try await configure(wpa3, .wifiStation, "wifi.conf", ["MAX_STANDARD": "ac"]) }

        // A copy made as the app makes it is a VM of its own in the same network.
        try await drain(client.stop(wpa2.vm))
        let source = try #require(try await client.list().first { $0.name == wpa2.vm })
        try await drain(client.clone(wpa2.vm, as: copy, set: RadioSetting.cloneExpressions(sourceConfig: client.configYAML(of: source))))
        let radios = Radios(of: network.id, among: try await client.list()).radios
        #expect(radios.count == 4 && Set(radios.map(\.nic)).count == 4)

        print("802.11ax: \(near) up, \(nearDown) down; shared \(shares); 88 dB \(far); 93 dB \(farther); back \(back); walking \(walking); new helper \(again) Mbit/s\n\(ping)")
    }

    // MARK: -

    private func each(_ body: @Sendable @escaping (Int, Guest) async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (i, guest) in guests.enumerated() { group.addTask { try await body(i, guest) } }
            try await group.waitForAll()
        }
    }

    /// Both ways between a station and the access point.
    private func lose(_ dB: Double?, _ station: Guest) throws {
        try wireless("loss", name, station.vm, ap.vm, dB.map { "\($0)" } ?? "default")
    }

    static let command = FileManager.default.currentDirectoryPath + "/build/HanaLima.app/Contents/Helpers/hanalima-wireless"

    @discardableResult
    private func wireless(_ arguments: String...) throws -> String { try Self.tool(Self.command, arguments) }

    private func link(from: Guest, to: Guest) throws -> Air.LinkStatistics? {
        try WirelessControl.send(.init(), to: network.id).links.first { $0.link == .init(.init(from: from.nic, to: to.nic), frequency: 5180) }?.statistics
    }

    /// Changes settings of a provisioning example and runs its script, as the next boot would.
    private func configure(_ guest: Guest, _ example: ProvisionExample.ID, _ file: String, _ settings: [String: String]) async throws {
        let script = try #require(ProvisionExamples.example(example).entries.last?.script)
        let edits = settings.map { "sed -i 's/^\($0.key)=.*/\($0.key)=\($0.value)/' /etc/hanalima/\(file)" }.joined(separator: "\n")
        try await sh(guest, "\(edits)\necho \(Data(script.utf8).base64EncodedString()) | base64 -d > /root/example.sh\nsh /root/example.sh")
    }

    /// Waits for the station to use this standard on this frequency, and tries the way.
    private func expect(_ guest: Guest, _ profile: PHYProfile, _ frequency: UInt32, within seconds: Int = 30, at line: SourceLocation = #_sourceLocation) async throws {
        func now() throws -> Bool { try state(of: guest).map { $0.state == .connected && $0.profile == profile && $0.frequency == frequency } ?? false }
        for _ in 0..<seconds * 5 where try !now() { try await Task.sleep(for: .milliseconds(200)) }
        let last = try state(of: guest)
        #expect(try now(), "\(profile) at \(frequency) MHz, not \(String(describing: last))", sourceLocation: line)
        let got = try await sh(guest, "for i in $(seq 100); do ping -q -c 1 -W 1 \(ap.ip) >/dev/null 2>&1 && break; sleep 0.1; done; ping -q -i 0.05 -c 10 \(ap.ip) | grep loss")
        #expect(got.contains(" 0% packet loss"), "\(profile): \(got)", sourceLocation: line)
    }

    private func state(of guest: Guest) throws -> Air.Station? {
        try WirelessControl.send(.init(), to: network.id).stations.first { $0.nic == guest.nic }
    }

    /// What DHCP gave the station.
    private func address(_ guest: Guest) async throws -> String {
        try await sh(guest, "for i in $(seq 300); do a=$(ip -4 -o address show dev wlan0 | awk '{ sub(\"/.*\", \"\", $4); print $4 }'); [ -n \"$a\" ] && break; sleep 0.1; done; echo $a")
    }

    private func waitForLink(_ guest: Guest, up: Bool) async throws {
        let state = try await sh(guest, "for i in $(seq 300); do iw dev wlan0 link | grep -q Connected && s=up || s=down; [ $s = \(up ? "up" : "down") ] && break; sleep 0.1; done; echo $s")
        #expect(state == (up ? "up" : "down"), "\(guest.vm)")
    }

    /// Mbit/s of a new TCP connection to the access point's VM, over a few seconds.
    private func speed(_ guest: Guest, down: Bool = false, port: Int = 5201) async throws -> Double {
        let json = try await sh(guest, "iperf3 -J -t 4 -O 1 -p \(port) -c \(ap.ip) --connect-timeout 5000 \(down ? "-R" : "")")
        let end = (try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])?["end"] as? [String: Any]
        return (((end?["sum_received"] as? [String: Any])?["bits_per_second"] as? Double ?? 0) / 1e5).rounded() / 10
    }

    static func tool(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw NetdControl.Failure(message: "\(path) \(arguments) failed") }
        return String(decoding: output, as: UTF8.self)
    }

    @discardableResult
    private func sh(_ guest: Guest, _ script: String) async throws -> String {
        let result = try await client.runner.run(["shell", "--workdir=/", guest.vm, "sudo", "bash", "-c", "set -e\n" + script])
        return result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func drain(_ stream: AsyncThrowingStream<some Sendable, Error>) async throws { for try await _ in stream {} }
}
