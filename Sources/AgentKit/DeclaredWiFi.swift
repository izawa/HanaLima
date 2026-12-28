import Foundation
import LimaKit
import MCPKit
import NetworkKit
import WirelessKit

// Simulated Wi-Fi (docs/35) in a declaration (docs/14 §12): a network with its access points and
// stations, set up in the guests by the two bundled examples.

extension TopologySpec {
    /// A new simulated Wi-Fi network. What both ends must agree on belongs to it, not to its VMs.
    public struct Wireless: Equatable, Sendable {
        public var ref: String
        public var ssid: String
        /// Never in a plan's text, a job or a message.
        public var passphrase: String
        /// 802.11r, which the access points and the stations must all have on.
        public var fastRoaming: Bool
        public init(ref: String, ssid: String, passphrase: String, fastRoaming: Bool = false) {
            self.ref = ref; self.ssid = ssid; self.passphrase = passphrase; self.fastRoaming = fastRoaming
        }
    }

    /// A VM's part in one. What isn't given stays as the example has it.
    public struct WiFi: Equatable, Sendable {
        public enum Role: String, Sendable { case ap, station }
        public var network: String
        public var role: Role
        /// By the declaration's keys; only `Setting.all` of the role.
        public var settings: [String: String]
        /// Of an access point: the guest-only network it joins the air to, whose DHCP then serves the
        /// stations. Its NIC there has no address of its own.
        public var uplink: String?
        public init(network: String, role: Role, settings: [String: String] = [:], uplink: String? = nil) {
            self.network = network; self.role = role; self.settings = settings; self.uplink = uplink
        }

        /// A key of `wifi` and the shell variable of the example that it sets.
        struct Setting {
            var key: String, variable: String, role: Role
            var kind: Kind
            enum Kind { case choice([String]), number(ClosedRange<Int>), onOff }

            static let all: [Setting] = [
                .init(key: "band24", variable: "BAND24", role: .ap, kind: .choice(["off", "b", "g", "n", "ax"])),
                .init(key: "band5", variable: "BAND5", role: .ap, kind: .choice(["off", "a", "n", "ac", "ax"])),
                .init(key: "channel24", variable: "CHANNEL24", role: .ap, kind: .number(1...13)),
                .init(key: "bands", variable: "BANDS", role: .station, kind: .choice(["both", "2.4", "5"])),
                .init(key: "maxStandard", variable: "MAX_STANDARD", role: .station, kind: .choice(["g", "n", "ax"])),
                .init(key: "roaming", variable: "ROAMING", role: .station, kind: .onOff),
                .init(key: "scanInterval", variable: "SCAN_INTERVAL", role: .station, kind: .number(1...300)),
            ]

            /// The variable's value, or what was expected.
            func value(_ json: MCPKit.JSONValue) -> (value: String?, expected: String) {
                switch kind {
                case .choice(let choices): (json.stringValue.flatMap { choices.contains($0) ? $0 : nil }, "one of the strings " + choices.joined(separator: ", "))
                case .number(let range): (json.intValue.flatMap { range.contains($0) ? "\($0)" : nil }, "an integer from \(range.lowerBound) to \(range.upperBound)")
                case .onOff: (json.boolValue.map { $0 ? "on" : "off" }, "a boolean")
                }
            }
        }

        /// The bands an access point is on the air in.
        public var bands: [WiFiBand] {
            [("band24", WiFiBand(frequency: 2412)), ("band5", WiFiBand(frequency: 5180))].compactMap { settings[$0.0] == "off" ? nil : $0.1 }
        }
    }
}

public enum DeclaredWiFi {
    static let keys = Set(["network", "role", "uplink"] + TopologySpec.WiFi.Setting.all.map(\.key))
    /// The example's, whose access point hands out addresses in it.
    static let accessPointAddress = "10.77.0.1"
    static let subnet = IPv4Subnet(containing: IPv4(accessPointAddress)!, prefixLength: 24)
    /// What the examples are written for: `TemplateCatalog.distribution` knows no versions.
    static let template = "ubuntu-26.04"

    /// What the guest calls the NIC of an uplink. Lima's own names shift when its default.yaml has networks.
    static let uplinkInterface = "uplink0"

    /// `problem` gets a key and what was expected there.
    static func decode(_ object: [String: MCPKit.JSONValue], problem: (String, String) -> Void) -> TopologySpec.WiFi {
        guard let role = object["role"]?.stringValue.flatMap(TopologySpec.WiFi.Role.init(rawValue:)) else {
            problem("role", "Expected ap or station")
            return .init(network: "", role: .station)
        }
        var wifi = TopologySpec.WiFi(network: object["network"]?.stringValue ?? "", role: role)
        if wifi.network.isEmpty { problem("network", "Expected the ref of an entry in wireless") }
        if let uplink = object["uplink"] {
            if role == .ap { wifi.uplink = uplink.stringValue }
            if wifi.uplink == nil { problem("uplink", role == .ap ? "Expected the ref of a guestOnly network" : "Only for role ap") }
        }
        for setting in TopologySpec.WiFi.Setting.all {
            guard let json = object[setting.key] else { continue }
            guard setting.role == role else { problem(setting.key, "Only for role \(setting.role.rawValue)"); continue }
            let (value, expected) = setting.value(json)
            if let value { wifi.settings[setting.key] = value } else { problem(setting.key, "Expected \(expected)") }
        }
        return wifi
    }

    /// What is wrong with the declaration by itself.
    static func problems(_ spec: TopologySpec) -> [PlanProblem] {
        var problems: [PlanProblem] = []
        func problem(_ path: String, _ message: String, _ alternative: String? = nil, code: String = "INVALID") {
            problems.append(.init(code: code, path: path, message: message, alternative: alternative))
        }
        guard spec.wireless.count <= 4 else {
            problem("/wireless", "At most 4 wireless networks are supported")
            return problems
        }
        var bands: [String: [WiFiBand]] = [:]  // of each network's access points
        var uplinks: [String: String] = [:]
        for (i, network) in spec.wireless.enumerated() {
            let path = "/wireless/\(i)"
            // Read by a shell, hostapd and wpa_supplicant, which each quote in their own way.
            if network.ssid.wholeMatch(of: /[A-Za-z0-9._-]{1,32}/) == nil { problem(path + "/ssid", "Expected 1–32 ASCII letters, digits, dots, underscores or hyphens") }
            if network.passphrase.wholeMatch(of: /[A-Za-z0-9._-]{8,63}/) == nil { problem(path + "/passphrase", "Expected 8–63 ASCII letters, digits, dots, underscores or hyphens") }
            if spec.wireless.prefix(i).contains(where: { $0.ref == network.ref }) { problem(path + "/ref", "Duplicate wireless ref") }
            let accessPoints = spec.vms.filter { $0.wifi?.network == network.ref && $0.wifi?.role == .ap }
            bands[network.ref] = accessPoints.flatMap { $0.wifi?.bands ?? [] }
            uplinks[network.ref] = accessPoints.first?.wifi?.uplink
            if accessPoints.isEmpty { problem(path, "No VM is its access point", "give a VM wifi {network: \(network.ref), role: ap}") }
            if accessPoints.count > 1, accessPoints.contains(where: { $0.wifi?.uplink == nil || $0.wifi?.uplink != uplinks[network.ref] }) {
                problem(path, "Several access points need the same uplink, a guestOnly network that joins them", "a NIC on one guestOnly network for each ap, and its ref as their uplink")
            }
        }
        for (i, vm) in spec.vms.enumerated() {
            guard let wifi = vm.wifi else { continue }
            let path = "/vms/\(i)"
            if !spec.wireless.contains(where: { $0.ref == wifi.network }) { problem(path + "/wifi/network", "Unknown wireless ref: \(wifi.network)") }
            if wifi.role == .ap && wifi.bands.isEmpty { problem(path + "/wifi", "band24 and band5 are both off") }
            if let own = wifi.settings["bands"], own != "both", bands[wifi.network]?.contains(own == "5" ? .ghz5 : .ghz2) == false, bands[wifi.network]?.isEmpty == false {
                problem(path + "/wifi/bands", "No access point is on in this band", "both")
            }
            if wifi.role != .ap && wifi.uplink != nil { problem(path + "/wifi/uplink", "Only for role ap") }
            if let uplink = wifi.uplink {
                let nics = vm.nics.enumerated().filter { $0.element.network == uplink }
                if nics.isEmpty { problem(path + "/wifi/uplink", "The VM has no NIC on \(uplink)", "add {network: \(uplink)} to its nics") }
                for (j, nic) in nics where nic.ip != nil { problem(path + "/nics/\(j)/ip", "The NIC of an uplink has no address: it is the access point's port", "leave ip out") }
            } else if wifi.role == .station, let uplink = uplinks[wifi.network], let j = vm.nics.firstIndex(where: { $0.network == uplink }) {
                problem(path + "/nics/\(j)", "The station would be on \(uplink) twice, by wire and by air", "leave this NIC out")
            }
            if vm.gatewayAllow != nil {
                problem(path + "/gateway", "The gateway example would serve the Wi-Fi interface too", "another VM as the gateway", code: "UNSUPPORTED")
            }
        }
        return problems
    }

    /// The example's entries with the declared settings in its file.
    static func entries(_ wifi: TopologySpec.WiFi, in network: TopologySpec.Wireless) -> [ProvisionConfig] {
        var values = ["SSID": network.ssid, "PASSWORD": network.passphrase]
        if network.fastRoaming { values["FAST_ROAMING"] = "on" }
        if wifi.uplink != nil { values["UPLINK"] = uplinkInterface }
        for setting in TopologySpec.WiFi.Setting.all { values[setting.variable] = wifi.settings[setting.key] }
        return ProvisionExamples.example(wifi.role == .ap ? .wifiAccessPoint : .wifiStation).entries.map { original in
            guard original.mode == .data else { return original }
            var entry = original
            entry.content = original.content.components(separatedBy: "\n").map { line in
                line.firstIndex(of: "=").flatMap { values[String(line[..<$0])] }.map { "\(line.prefix { $0 != "=" })=\"\($0)\"" } ?? line
            }.joined(separator: "\n")
            return entry
        }
    }

    /// Why `vms` of a plan, all in one network, aren't on the air as declared yet, by name.
    public static func waiting(_ vms: [TopologyPlan.PlannedVM], for accessPoints: Set<String>, on board: WirelessBoard) -> [String: String] {
        Dictionary(uniqueKeysWithValues: vms.compactMap { vm in
            guard let wifi = vm.wifi else { return nil }
            switch wifi.role {
            case .ap:
                let heard = board.accessPoints.filter { $0.name == vm.name }.compactMap { WiFiBand(frequency: $0.channel.frequency) }
                let count = wifi.bands.filter(heard.contains).count
                return count == wifi.bands.count ? nil : (vm.name, "access point on the air in \(count) of \(wifi.bands.count) bands")
            case .station:
                let addresses = board.accessPoints.filter { $0.name.map(accessPoints.contains) == true }.map(\.address)
                let joined = board.clients.contains { $0.name == vm.name && $0.state == .connected && addresses.contains($0.accessPoint) }
                return joined ? nil : (vm.name, "not connected to a declared access point")
            }
        })
    }
}
