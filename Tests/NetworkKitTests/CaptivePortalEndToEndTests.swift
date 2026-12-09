import Foundation
import LimaKit
import Testing
@testable import NetworkKit

/// Stage 0 of docs/24: a captive portal built from an L2 guest-only network and three Ubuntu VMs
/// on HanaLima's driver. The portal VM (NIC 0 plus the L2 NIC) serves DHCP and DNS with dnsmasq,
/// gates forwarding with nftables on a set of consented MACs, and answers plain HTTP with a small
/// server; the two clients have no NIC 0, so the portal is their only way out. Checks: before
/// consent HTTP is redirected to the portal and HTTPS fails; after one client consents it gets
/// out while the other stays blocked; private destinations behind NIC 0 stay blocked; flushing
/// the set blocks the client again and stalls a connection it held open; a timeout ends consent
/// by itself; a restart of the portal VM brings the gate back; netd's capture shows the exchange.
/// Only IPv4 is checked.
///
/// Needs `scripts/build-app.sh` first and the internet (example.com). Don't run it alongside the
/// other guest-only E2E suites. `HANALIMA_E2E_KEEP=1` leaves the VMs and the network for a look.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"))
struct CaptivePortalEndToEndTests {
    static let helpers = URL(filePath: FileManager.default.currentDirectoryPath)
        .appending(path: "build/HanaLima.app/Contents/Helpers")
    static let drivers = helpers.appending(path: "HanaLimaDriver.app/Contents/MacOS")
    static let template = ProcessInfo.processInfo.environment["HANALIMA_E2E_TEMPLATE"] ?? "ubuntu-lts"
    static let keep = ProcessInfo.processInfo.environment["HANALIMA_E2E_KEEP"] == "1"

    /// The gateway is dormant on an L2 network; the portal VM addresses 10.77.0.0/24 itself.
    let network = VirtualNetwork(name: "e2e-portal", mode: .guestOnlyL2, gateway: "10.77.0.254", prefixLength: 24)
    let portal = "hanalima-e2e-portal"
    let clients = ["hanalima-e2e-pclient1", "hanalima-e2e-pclient2"]
    let client = LimaClient(limactlURL: LimaClient.locate()!,
                            environment: ProcessInfo.processInfo.environment.merging(["LIMA_DRIVERS_PATH": drivers.path]) { $1 })

    /// What docs/24 puts in the portal VM: the inside address, dnsmasq, the nftables gate and the
    /// consent page. Runs as root; safe to run again.
    static let portalSetup = #"""
        set -eu
        LAN=lima0
        WAN=$(ip -4 route show default | awk '{for (i = 1; i <= NF; i++) if ($i == "dev") { print $(i + 1); exit }}')
        ip addr replace 10.77.0.1/24 dev "$LAN"
        ip link set "$LAN" up
        export DEBIAN_FRONTEND=noninteractive
        command -v dnsmasq >/dev/null 2>&1 && command -v nft >/dev/null 2>&1 || { apt-get update -q; apt-get install -y -q dnsmasq-base nftables; }
        mkdir -p /etc/hanalima-portal

        cat > /etc/hanalima-portal/dnsmasq.conf <<EOF
        interface=$LAN
        bind-dynamic
        except-interface=lo
        dhcp-authoritative
        dhcp-range=10.77.0.100,10.77.0.199,255.255.255.0,10m
        dhcp-leasefile=/run/hanalima-portal.leases
        address=/portal.hotel.test/10.77.0.1
        no-resolv
        server=192.168.5.2
        EOF

        cat > /etc/hanalima-portal/portal.nft <<EOF
        table inet portal
        delete table inet portal
        table inet portal {
          set authed { type ether_addr; timeout 1h; }
          chain prerouting {
            type nat hook prerouting priority dstnat;
            iifname "$LAN" ether saddr != @authed tcp dport 80 redirect to :80
          }
          chain forward {
            type filter hook forward priority filter; policy drop;
            ct state invalid drop
            iifname "$WAN" oifname "$LAN" ct state established,related accept
            iifname "$LAN" ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } counter drop
            iifname "$LAN" oifname "$WAN" ether saddr @authed accept
            iifname "$LAN" tcp dport 443 reject with tcp reset
          }
          chain postrouting {
            type nat hook postrouting priority srcnat;
            oifname "$WAN" masquerade
          }
        }
        EOF

        cat > /etc/hanalima-portal/portal.py <<'EOF'
        #!/usr/bin/env python3
        import subprocess
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

        PORTAL = "portal.hotel.test"
        PAGE = (b"<meta name=viewport content='width=device-width, initial-scale=1'>"
                b"<form method=post action=/agree><button style='font-size: 1.2em; padding: .6em 1em'>Agree and connect</button></form>")

        def mac_of(ip):
            words = subprocess.run(["ip", "neigh", "show", ip], capture_output=True, text=True).stdout.split()
            return words[words.index("lladdr") + 1] if "lladdr" in words else None

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                if self.headers.get("Host", "").split(":")[0] != PORTAL:
                    self.send_response(302)
                    self.send_header("Location", f"http://{PORTAL}/")
                    self.send_header("Cache-Control", "no-store")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                self.send_response(200)
                self.send_header("Content-Type", "text/html")
                self.send_header("Content-Length", str(len(PAGE)))
                self.end_headers()
                self.wfile.write(PAGE)

            def do_POST(self):
                if self.headers.get("Host", "").split(":")[0] != PORTAL or self.path != "/agree":
                    return self.do_GET()
                mac = mac_of(self.client_address[0])
                ok = mac is not None and subprocess.run(
                    ["nft", "add", "element", "inet", "portal", "authed", "{", mac, "}"]).returncode == 0
                body = b"Connected." if ok else b"Unknown client."
                self.send_response(200 if ok else 500)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        ThreadingHTTPServer(("", 80), Handler).serve_forever()
        EOF

        nft -f /etc/hanalima-portal/portal.nft
        sysctl -qw net.ipv4.ip_forward=1
        systemctl stop hanalima-portal-dns hanalima-portal-web 2>/dev/null || true
        systemctl reset-failed hanalima-portal-dns hanalima-portal-web 2>/dev/null || true
        systemd-run -q --unit=hanalima-portal-dns dnsmasq -k --conf-file=/etc/hanalima-portal/dnsmasq.conf
        systemd-run -q --unit=hanalima-portal-web python3 /etc/hanalima-portal/portal.py
        sleep 2
        systemctl is-active -q hanalima-portal-dns
        systemctl is-active -q hanalima-portal-web
        echo "portal: out via $WAN"
        """#

    /// Whether the portal's two services run and the gate is loaded.
    static let portalIsUp = "systemctl is-active -q hanalima-portal-dns && systemctl is-active -q hanalima-portal-web "
        + "&& sudo nft list table inet portal >/dev/null 2>&1 && echo up"

    /// One TCP connection to the outside, asked three times: twice at once (it is open and stays
    /// open), then once more when /tmp/revoked appears. Writes the three results to /tmp/held.out.
    static let heldConnection = #"""
        rm -f /tmp/revoked /tmp/held.out
        cat > /tmp/held.py <<'EOF'
        import os, socket, time
        s = socket.create_connection(("example.com", 80), 8)
        def ask():
            try:
                s.sendall(b"HEAD / HTTP/1.1\r\nHost: example.com\r\n\r\n")
                s.settimeout(6)
                head = b""
                while b"\r\n\r\n" not in head:
                    more = s.recv(4096)
                    if not more: return "closed"
                    head += more
                return "open" if head.split(b"\r\n")[0].split()[1:2] == [b"200"] else "closed"
            except socket.timeout:
                return "stalled"
            except OSError:
                return "broken"
        out = open("/tmp/held.out", "w")
        print(ask(), ask(), end="", file=out, flush=True)
        for _ in range(120):
            if os.path.exists("/tmp/revoked"): break
            time.sleep(0.5)
        print("", ask(), "done", end="", file=out, flush=True)
        EOF
        (nohup python3 /tmp/held.py >/dev/null 2>&1 &)
        """#

    @Test(.timeLimit(.minutes(30)))
    func consentOpensTheWayOutForOneClient() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: Self.drivers.appending(path: "lima-driver-hanalima").path),
                     "run scripts/build-app.sh first")
        _ = try HelperInstaller.installIfNeeded(from: Self.helpers.appending(path: "hanalima-netd"))
        let agents = LaunchAgentManager()
        let network = network
        let original = try NetworkStore.load().filter { $0.name != network.name }
        try NetworkStore.save(original + [network])
        defer {
            if !Self.keep {
                agents.uninstall(network.name)
                try? NetworkStore.save(original)
            }
        }
        try agents.install(network)
        let all = [portal] + clients
        for vm in all { _ = try? await drain(client.delete(vm, force: true)) }
        defer { if !Self.keep { E2ECleanup.deleteInstances(all, environment: ["LIMA_DRIVERS_PATH": Self.drivers.path]) } }

        let nic = #".networks = [{"socket":"\#(network.socketPath)"}]"#
        // The portal's setup is a provisioning entry, so it runs at every boot (docs/24 6.2).
        let entry = try JSONSerialization.data(withJSONObject: [["mode": "system", "script": "#!/bin/sh\n" + Self.portalSetup]],
                                               options: .withoutEscapingSlashes)
        _ = try await drain(client.create(CreateOptions(
            name: portal, template: Self.template, cpus: 2, memoryGiB: 2, diskGiB: 10, vmType: .hanalima,
            setExpressions: [nic, ".provision += " + String(decoding: entry, as: UTF8.self)])))
        for vm in clients {
            _ = try await drain(client.create(CreateOptions(
                name: vm, template: Self.template, cpus: 1, memoryGiB: 1, diskGiB: 10, vmType: .hanalima,
                setExpressions: [nic, ".vmOpts.hanalima.usernet = false"])))
        }
        for vm in all {
            let started = Date.now
            _ = try await drain(client.start(vm))
            print("portal e2e: \(vm) booted in \(Int(Date.now.timeIntervalSince(started))) s")
        }

        try #require(try await sh(portal, Self.portalIsUp) == "up", "the provisioning entry set the portal up")

        // The clients lease from the portal's dnsmasq and route through it.
        for vm in clients {
            let address = try await lima0Address(vm)
            print("portal e2e: \(vm) leased \(address)")
            #expect((100...199).contains(Int(address.split(separator: ".").last ?? "") ?? 0), "from dnsmasq's range: \(address)")
            #expect(try await sh(portal, "cat /run/hanalima-portal.leases").contains(" \(address) "))
            let routes = try await sh(vm, "ip -4 route show default")
            #expect(routes.hasPrefix("default via 10.77.0.1 dev lima0") && !routes.contains("\n"), "the portal is the only way out: \(routes)")
            #expect(try await sh(vm, "resolvectl dns lima0").hasSuffix(": 10.77.0.1"))
        }
        let (a, b) = (clients[0], clients[1])
        // Record the segment through the consent (netd ends a capture after five minutes, so not from boot).
        let control = NetworkPaths.control(for: network.name).path
        let capture = try #require(try NetdControl.send(.init(op: .startCapture), to: control).capture)
        defer { for suffix in ["", ".partial", ".json"] { try? FileManager.default.removeItem(atPath: capture.file + suffix) } }
        _ = try await sh(a, "sudo networkctl renew lima0")
        let http = #"curl -s -m 8 -o /dev/null -w '%{http_code} %{redirect_url}' http://example.com/"#
        let https = #"curl -s -m 8 -o /dev/null -w '%{http_code}' https://example.com/; echo " exit=$?""#
        let refused = "000 exit=7"   // the gate answers the SYN with a reset
        let agreed = "sudo nft list set inet portal authed | grep -c elements; true"
        // A DNS query for example.com straight to a resolver outside: UDP that isn't the portal's own DNS.
        let udp = #"python3 -c 'import socket; s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.settimeout(3); "#
            + #"s.sendto(bytes.fromhex("123401000001000000000000076578616d706c6503636f6d0000010001"), ("1.1.1.1", 53)); "#
            + #"s.recv(512); print("answered")' 2>/dev/null || echo silent"#

        // Before consent: names resolve, HTTP is redirected to the portal, HTTPS fails.
        #expect(try await sh(a, "getent ahostsv4 example.com | head -1").isEmpty == false, "DNS works before consent")
        #expect(try await sh(a, "getent ahostsv4 portal.hotel.test | awk 'NR == 1 { print $1 }'") == "10.77.0.1")
        #expect(try await sh(a, http) == "302 http://portal.hotel.test/")
        #expect(try await sh(a, https) == refused)
        try #require(try await sh(portal, udp) == "answered", "this network lets DNS to 1.1.1.1 out (the UDP probe needs it)")
        #expect(try await sh(a, udp) == "silent", "UDP to the outside is dropped before consent")
        #expect(try await sh(a, "curl -s -m 8 http://portal.hotel.test/").contains("Agree and connect"))
        // A POST that isn't the portal's own form is redirected like a GET and consents to nothing.
        #expect(try await sh(a, #"curl -s -m 8 -o /dev/null -w '%{http_code}' -X POST http://example.com/agree"#) == "302")
        #expect(try await sh(portal, agreed) == "0")

        // Consent: A gets out, B doesn't.
        #expect(try await sh(a, "curl -s -m 8 -X POST http://portal.hotel.test/agree") == "Connected.")
        #expect(try await sh(a, https) == "200 exit=0")
        #expect(try await sh(a, udp) == "answered")
        #expect(try await sh(a, #"curl -s -m 8 -o /dev/null -w '%{http_code}' http://example.com/"#) == "200", "HTTP is no longer redirected")
        #expect(try await sh(b, https) == refused, "the client that didn't consent stays blocked")
        #expect(try await sh(b, http) == "302 http://portal.hotel.test/")
        // What lies behind NIC 0 (the Mac at 192.168.5.2, the LAN) stays out of reach after consent.
        // The portal VM itself reaches it, so the client's failure is the gate's drop (its counter moves).
        #expect(try await sh(portal, "ping -c 1 -W 2 192.168.5.2 >/dev/null 2>&1 && echo reached") == "reached")
        #expect(try await sh(a, "ping -c 1 -W 2 192.168.5.2 >/dev/null 2>&1 && echo reached || echo blocked") == "blocked")
        #expect(try await sh(portal, "sudo nft list chain inet portal forward | grep -c 'counter packets [1-9]'") == "1")
        #expect(try await sh(portal, agreed) == "1")

        // netd's capture of the segment holds the story: DHCP, DNS, the redirect, the consent.
        _ = try NetdControl.send(.init(op: .stopCapture, capture: capture.id), to: control)
        let frames = ObservationEndToEndTests.frames(in: try Data(contentsOf: URL(filePath: capture.file)))
        func holds(_ text: String) -> Bool { frames.contains { $0.firstRange(of: Array(text.utf8)) != nil } }
        #expect(frames.contains { ObservationEndToEndTests.isUDP($0, port: 67) })
        #expect(frames.contains { ObservationEndToEndTests.isUDP($0, port: 53) })
        #expect(holds("302 Found") && holds("Location: http://portal.hotel.test/"))
        #expect(frames.contains { $0.firstRange(of: Array("POST /agree".utf8)) != nil && $0.firstRange(of: Array("Host: portal.hotel.test".utf8)) != nil })
        #expect(holds("Connected."))
        print("portal e2e: capture: \(frames.count) frames")

        // Revoking: the same client is blocked again, and a connection it held open stalls.
        _ = try await root(a, Self.heldConnection)
        #expect(try await sh(a, "for i in $(seq 20); do grep -q 'open open' /tmp/held.out && break; sleep 1; done; cat /tmp/held.out") == "open open")
        _ = try await sh(portal, "sudo nft flush set inet portal authed")
        #expect(try await sh(a, "touch /tmp/revoked; for i in $(seq 20); do grep -q 'done' /tmp/held.out && break; sleep 1; done; cat /tmp/held.out")
                == "open open stalled done")
        #expect(try await sh(a, https) == refused)
        #expect(try await sh(a, http) == "302 http://portal.hotel.test/")

        // An element's timeout ends the consent by itself.
        let mac = try await sh(a, "cat /sys/class/net/lima0/address")
        _ = try await sh(portal, "sudo nft add element inet portal authed '{ \(mac) timeout 6s }'")
        #expect(try await sh(a, https) == "200 exit=0")
        try await Task.sleep(for: .seconds(8))
        #expect(try await sh(a, https) == refused)

        // After a restart the provisioning entry brings the portal back, and A's consent is gone.
        #expect(try await sh(a, "curl -s -m 8 -X POST http://portal.hotel.test/agree") == "Connected.")
        #expect(try await sh(a, https) == "200 exit=0")
        _ = try await drain(client.stop(portal))
        _ = try await drain(client.start(portal))
        try #require(try await sh(portal, Self.portalIsUp) == "up")
        #expect(try await sh(portal, agreed) == "0")
        #expect(try await sh(a, https) == refused)
        #expect(try await sh(b, http) == "302 http://portal.hotel.test/")
        #expect(try await sh(b, "curl -s -m 8 -X POST http://portal.hotel.test/agree") == "Connected.")
        #expect(try await sh(b, https) == "200 exit=0")

        if !Self.keep { for vm in all.reversed() { _ = try await drain(client.stop(vm)) } }
    }

    private func lima0Address(_ vm: String, tries: Int = 30) async throws -> String {
        for _ in 0..<tries {
            let out = try await sh(vm, "ip -4 -o addr show lima0 2>/dev/null")
            if let m = out.firstMatch(of: /inet (10\.77\.0\.\d+)/) { return String(m.1) }
            try await Task.sleep(for: .seconds(2))
        }
        throw NSError(domain: "e2e", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(vm): no address on lima0"])
    }

    private func sh(_ vm: String, _ script: String) async throws -> String {
        let out = try? await client.runner.run(["shell", "--workdir", "/", vm, "sh", "-c", script])
        return (out?.stdoutString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Runs a longer script as root, passed as base64 so no quoting gets in the way.
    private func root(_ vm: String, _ script: String) async throws -> String {
        try await sh(vm, "echo \(Data(script.utf8).base64EncodedString()) | base64 -d | sudo sh 2>&1")
    }
}

@discardableResult
private func drain(_ s: AsyncThrowingStream<LogEntry, Error>) async throws -> [LogEntry] {
    var out: [LogEntry] = []
    for try await e in s { out.append(e) }
    return out
}
