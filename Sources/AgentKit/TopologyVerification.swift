import Foundation
import LimaKit
import NetworkKit

public struct TrafficCheck: Equatable, Sendable {
    public var vm: String
    public var id: String
    public var description: String

    public init(vm: String, id: String, description: String) {
        self.vm = vm; self.id = id; self.description = description
    }
}

public struct TrafficCheckResult: Equatable, Sendable {
    public var check: TrafficCheck
    public var verified: Bool
    public var reason: String?

    public init(check: TrafficCheck, verified: Bool, reason: String? = nil) {
        self.check = check; self.verified = verified; self.reason = reason
    }
}

public enum TopologyVerification {
    /// One POSIX sh script per VM, run as the login user with the script on stdin.
    public static func scripts(for plan: TopologyPlan) -> [String: (checks: [TrafficCheck], script: String)] {
        var scripts: [String: (checks: [TrafficCheck], script: String)] = [:]
        func append(_ vm: String, _ id: String, _ description: String, _ script: String) {
            scripts[vm, default: ([], "")].checks.append(.init(vm: vm, id: id, description: description))
            scripts[vm, default: ([], "")].script += script + "\n"
        }
        func probe(_ vm: String, _ id: String, _ description: String, command: String, reason: String) {
            append(vm, id, description, """
            if \(command) >/dev/null 2>&1; then
                printf '%s\\n' \(ShellWord.quoted("HLCHECK \(id) ok"))
            else
                printf '%s\\n' \(ShellWord.quoted("HLCHECK \(id) fail \(reason)"))
            fi
            """)
        }
        // netd answers no DHCP or DNS on an L2 network: its addresses are the guests' to set.
        for entry in plan.networks where entry.network.mode != .guestOnlyL2 {
            let network = entry.network
            let members = plan.vms.filter { vm in vm.nics.contains { $0.network == network.name } && !TopologyPlan.isUplink(network.name, of: vm) }
            let router = members.first { vm in
                !network.router.isEmpty && vm.nics.contains { $0.network == network.name && $0.ip == network.router }
            }
            let clients = members.filter { $0.name != router?.name }
            // An existing network's router isn't in the plan, but its clients still route through it.
            let routed = router != nil || (entry.action == .existing && !network.router.isEmpty)
            for (index, client) in clients.enumerated() {
                let vm = client.name
                if routed {
                    append(vm, "route", "\(vm) → default route via \(network.router)", """
                    routes=$(ip route show default 2>/dev/null)
                    routes=$(echo $routes)
                    case " $routes " in
                        *\(ShellWord.quoted(" via \(network.router) "))*) printf '%s\\n' 'HLCHECK route ok' ;;
                        *) printf 'HLCHECK route fail %s\\n' "${routes:-no default route}" ;;
                    esac
                    """)
                    probe(vm, "router", "\(vm) → router \(network.router)",
                          command: "ping -c 2 -W 2 \(ShellWord.quoted(network.router))", reason: "no reply")
                }
                if clients.count > 1 {
                    let peer = clients[(index + 1) % clients.count].name
                    probe(vm, "peer:\(peer)", "\(vm) → lima-\(peer)",
                          command: "ping -c 2 -W 2 \(ShellWord.quoted("lima-" + peer))", reason: "no reply")
                }
            }
            if routed, let host = plan.verifyOutside {
                for vm in members where scripts[vm.name]?.checks.contains(where: { $0.id == "outside" }) != true {
                    probe(vm.name, "outside", "\(vm.name) → \(host)",
                          command: "wget -q -T 5 -O /dev/null \(ShellWord.quoted("http://" + host))", reason: "wget failed")
                }
            }
        }
        // Bound to the radio, a simulated one: a VM may have wires too, or a real adapter. DHCP can come a moment after the connection.
        for vm in plan.vms {
            guard let wifi = vm.wifi, wifi.role == .station else { continue }
            func overWiFi(_ target: String, _ command: String, _ reason: String) {
                probe(vm.name, "wifi", "\(vm.name) → \(target)",
                      command: "sh -c \(ShellWord.quoted("case $(readlink -f /sys/class/net/wlan0/device/driver) in */mac80211_hwsim) ;; *) exit 1 ;; esac; n=0; until \(command); do n=$((n+1)); [ $n -lt 20 ] || exit 1; sleep 1; done"))", reason: reason)
            }
            let ping = { (address: String) in "ping -c 1 -W 1 -I wlan0 \(address)" }
            // Through several access points' uplink, to a VM on the wire: names there aren't for the station.
            if let uplink = plan.uplink(of: wifi.network) {
                let wired = plan.vms.lazy.compactMap { peer in peer.nics.first { $0.network == uplink }?.ip.map { (peer.name, $0) } }.first
                if let (name, address) = wired {
                    overWiFi("\(name) \(address) on \(uplink)", ping(address), "no reply")
                } else if let subnet = plan.networks.first(where: { $0.network.name == uplink })?.network.subnet {
                    overWiFi("an address from \(uplink)'s DHCP", "ip -4 -o address show dev wlan0 scope global to \(subnet) | grep -q inet", "no address")
                }
            } else {
                overWiFi("access point \(DeclaredWiFi.accessPointAddress)", ping(DeclaredWiFi.accessPointAddress), "no reply")
            }
        }
        return scripts
    }

    /// Execution errors override output, including any results printed before a timeout.
    public static func results(checks: [TrafficCheck], output: String, runError: String?) -> [TrafficCheckResult] {
        var parsed: [String: [(verified: Bool, reason: String?)]] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count >= 3, fields[0] == "HLCHECK" else { continue }
            if fields[2] == "ok", fields.count == 3 {
                parsed[String(fields[1]), default: []].append((true, nil))
            } else if fields[2] == "fail", fields.count == 4, !fields[3].isEmpty {
                parsed[String(fields[1]), default: []].append((false, String(fields[3])))
            }
        }
        return checks.map { check in
            if let runError { return .init(check: check, verified: false, reason: runError) }
            // IDs can repeat when a VM belongs to more than one routed network.
            let result = parsed[check.id]?.isEmpty == false ? parsed[check.id]!.removeFirst() : (false, "no result")
            return .init(check: check, verified: result.verified, reason: result.reason)
        }
    }

    public static func summary(_ results: [TrafficCheckResult], outsideGiven: Bool) -> String {
        let unverified = results.filter { !$0.verified }
        var lines = ["verification\tverified=\(results.count - unverified.count)\tunverified=\(unverified.count + (outsideGiven ? 0 : 1))"]
        for result in unverified {
            lines.append(["unverified", result.check.vm, result.check.id, result.reason ?? "no result"].map(cell).joined(separator: "\t"))
        }
        if !outsideGiven { lines.append("unverified\t-\toutside\tno verifyOutside given") }
        return lines.joined(separator: "\n")
    }

    private static func cell(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\t", with: "\\t")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}
