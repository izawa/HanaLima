import CryptoKit
import Foundation
import LimaKit
import MCPKit
import NetworkKit
import WirelessKit

// The interface between the planner (written to this spec) and the app's `apply` runner.
// docs/14 §2.2, stage 2: guest-only networks and new VMs only.

/// A declaration as the `plan` tool receives it, decoded and checked for shape.
public struct TopologySpec: Equatable, Sendable {
    public struct Defaults: Equatable, Sendable {
        public var template: String?
        public var cpus: Int?
        public var memoryGiB: Double?
        public var diskGiB: Double?
        public var usernet: Bool?
        public init(template: String? = nil, cpus: Int? = nil, memoryGiB: Double? = nil, diskGiB: Double? = nil, usernet: Bool? = nil) {
            self.template = template; self.cpus = cpus; self.memoryGiB = memoryGiB; self.diskGiB = diskGiB; self.usernet = usernet
        }
    }
    public struct Network: Equatable, Sendable {
        public var ref: String
        /// "guestOnly", or "guestOnlyL2" (netd only switches frames: no cidr, router, range or aliases).
        public var mode: String
        public var cidr: String
        /// The `ref` of the VM that routes for this network, if any.
        public var router: String?
        /// The name of a guest-only network that exists already, to attach new VMs to (DHCP only);
        /// mode, cidr and router are then not given.
        public var existing: String?
        /// The addresses DHCP hands to NICs without an ip (both or neither).
        public var dhcpStart: String?
        public var dhcpEnd: String?
        /// Names netd's DNS answers with the address a declared VM's NIC on this network leases.
        public var dnsAliases: [Alias]
        public init(ref: String, mode: String = "", cidr: String = "", router: String? = nil, existing: String? = nil,
                    dhcpStart: String? = nil, dhcpEnd: String? = nil, dnsAliases: [Alias] = []) {
            self.ref = ref; self.mode = mode; self.cidr = cidr; self.router = router; self.existing = existing
            self.dhcpStart = dhcpStart; self.dhcpEnd = dhcpEnd; self.dnsAliases = dnsAliases
        }
        public struct Alias: Equatable, Sendable {
            public var name: String
            /// The `ref` of a VM with a NIC on this network.
            public var vm: String
            public init(name: String, vm: String) { self.name = name; self.vm = vm }
        }
        public var isL2: Bool { mode == VirtualNetwork.Mode.guestOnlyL2.rawValue }
        /// The network's real name.
        public var name: String { existing ?? ref }
    }
    public struct NIC: Equatable, Sendable {
        public var network: String
        public var ip: String?
        public init(network: String, ip: String? = nil) { self.network = network; self.ip = ip }
    }
    public struct VM: Equatable, Sendable {
        public var ref: String
        public var template: String?
        public var cpus: Int?
        public var memoryGiB: Double?
        public var diskGiB: Double?
        /// NIC 0 (Lima's user-mode network); nil = defaults.usernet, then true.
        public var usernet: Bool?
        /// With usernet false: boot once with NIC 0 first (Alpine and older systemd install
        /// socat for vsock SSH then), stop, remove NIC 0, start again.
        public var bootstrapUsernet: Bool
        public var nics: [NIC]
        /// The egress-filtering gateway example with this allow list (lines of gateway.conf).
        public var gatewayAllow: [String]?
        /// Bundled provisioning examples, in order (DeclaredProvisioning says which may be named).
        public var provision: [ProvisionExample.ID]
        /// Runs as root on every boot, after the bundled examples.
        public var bootScript: String?
        public var portForwards: [PortForward]
        /// A fault disk of this size from the first boot on (docs/27 chapter 15).
        public var faultDiskGiB: Int?
        /// Its part in a simulated Wi-Fi network.
        public var wifi: WiFi?
        public init(ref: String, template: String? = nil, cpus: Int? = nil, memoryGiB: Double? = nil, diskGiB: Double? = nil,
                    usernet: Bool? = nil, bootstrapUsernet: Bool = false, nics: [NIC] = [], gatewayAllow: [String]? = nil,
                    provision: [ProvisionExample.ID] = [], bootScript: String? = nil, portForwards: [PortForward] = [],
                    faultDiskGiB: Int? = nil, wifi: WiFi? = nil) {
            self.ref = ref; self.template = template; self.cpus = cpus; self.memoryGiB = memoryGiB; self.diskGiB = diskGiB
            self.usernet = usernet; self.bootstrapUsernet = bootstrapUsernet; self.nics = nics; self.gatewayAllow = gatewayAllow
            self.provision = provision; self.bootScript = bootScript; self.portForwards = portForwards
            self.faultDiskGiB = faultDiskGiB; self.wifi = wifi
        }
    }
    /// A guest TCP port reachable at the Mac's 127.0.0.1:hostPort.
    public struct PortForward: Equatable, Sendable {
        public var guestPort: Int
        public var hostPort: Int
        public init(guestPort: Int, hostPort: Int) { self.guestPort = guestPort; self.hostPort = hostPort }
    }
    public struct Assumption: Equatable, Sendable {
        public var path: String
        public var reason: String
        public init(path: String, reason: String) { self.path = path; self.reason = reason }
    }

    public var group: String?
    public var verifyOutside: String?
    public var defaults: Defaults
    public var networks: [Network]
    public var wireless: [Wireless]
    public var vms: [VM]
    public var assumptions: [Assumption]

    public init(group: String? = nil, verifyOutside: String? = nil, defaults: Defaults = .init(), networks: [Network] = [], wireless: [Wireless] = [], vms: [VM] = [],
                assumptions: [Assumption] = []) {
        self.group = group; self.verifyOutside = verifyOutside; self.defaults = defaults; self.networks = networks; self.wireless = wireless; self.vms = vms; self.assumptions = assumptions
    }
}

/// One thing the planner can't do as declared, with a way that works (docs/14 §2, §4).
public struct PlanProblem: Equatable, Sendable {
    public var code: String          // "INVALID", "UNSUPPORTED", "CONFLICT"
    public var path: String          // JSON pointer, e.g. "/networks/0/cidr"
    public var message: String
    public var alternative: String?
    public init(code: String, path: String, message: String, alternative: String? = nil) {
        self.code = code; self.path = path; self.message = message; self.alternative = alternative
    }
}

/// What the planner needs to know about the Mac now.
public struct PlannerFacts: Sendable {
    public struct ExistingVM: Sendable, Equatable {
        public var name: String
        /// The VM's record id (InstanceMetadata.id), nil if it has no record yet.
        public var id: UUID?
        /// In the MCP ledger (made by an earlier apply).
        public var ownedByMCP: Bool
        /// For a VM MCP made: what it was made from and what it is now.
        public var made: Made?
        /// Host TCP ports its configuration forwards to (any address), as ranges.
        public var hostPorts: [ClosedRange<Int>]
        /// Its NICs on HanaLima's networks, as "<socket path> <normalized MAC>".
        public var nics: [String]
        public init(name: String, id: UUID?, ownedByMCP: Bool, made: Made? = nil, hostPorts: [ClosedRange<Int>] = [], nics: [String] = []) {
            self.name = name; self.id = id; self.ownedByMCP = ownedByMCP; self.made = made; self.hostPorts = hostPorts; self.nics = nics
        }

        /// The host TCP ports of a configuration's `portForwards` (UDP-only, ignore and socket rules aren't ports).
        public static func hostPorts(_ config: LimaKit.JSONValue?) -> [ClosedRange<Int>] {
            (config?["portForwards"]?.arrayValue ?? []).compactMap { rule in
                guard rule["ignore"]?.boolValue != true, rule["hostSocket"] == nil, rule["proto"]?.stringValue != "udp" else { return nil }
                if let port = rule["hostPort"]?.intValue { return port...port }
                if let range = rule["hostPortRange"]?.arrayValue, range.count == 2, let a = range[0].intValue, let b = range[1].intValue, a <= b { return a...b }
                // A rule without a host port forwards to the same port as the guest's.
                if let port = rule["guestPort"]?.intValue { return port...port }
                return nil
            }
        }
    }
    /// A VM MCP made, to tell whether a declaration still describes it.
    public struct Made: Sendable, Equatable {
        /// `PlannedVM.fingerprint` of the plan that made it (nil: made before it was recorded).
        public var fingerprint: String?
        /// `settings(of:)` right after it was made, and now (nil: not recorded, or unreadable).
        public var madeSettings: String?
        public var settings: String?
        public var usernet: Bool
        public var group: String?
        /// Made with bootstrapUsernet and NIC 0 not yet removed by MCP (an interrupted build).
        public var bootstrapPending = false
        /// `LimaInstance.hasNoShares`: a VM recorded by an earlier version may share folders.
        public var hasNoShares: Bool
        /// The simulated Wi-Fi network its radio is in.
        public var wireless: UUID?
        public init(fingerprint: String?, madeSettings: String?, settings: String?, usernet: Bool, group: String?, bootstrapPending: Bool, hasNoShares: Bool = true, wireless: UUID? = nil) {
            self.fingerprint = fingerprint; self.madeSettings = madeSettings; self.settings = settings
            self.usernet = usernet; self.group = group; self.bootstrapPending = bootstrapPending
            self.hasNoShares = hasNoShares; self.wireless = wireless
        }

        /// What a person could change on a VM that matters to a build, as Lima reports it: CPUs,
        /// memory, disk, the driver, every NIC, the shares, the provisioning, port forwards and
        /// extra disks (NIC 0, which a
        /// build itself removes, and the group are compared apart). Nil without its config.
        public static func settings(of inst: LimaInstance) -> String? {
            guard let config = inst.config else { return nil }
            var parts = ["\(inst.cpus ?? 0)", "\(inst.memory ?? 0)", "\(inst.disk ?? 0)", inst.vmType ?? "",
                         config["networks"]?.jsonText ?? "[]", config["mounts"]?.jsonText ?? "[]",
                         config["provision"]?.jsonText ?? "[]", config["portForwards"]?.jsonText ?? "[]",
                         config["additionalDisks"]?.jsonText ?? "[]"]
            // Only when there is one, so the hashes recorded before fault disks stay valid.
            if let disk = inst.faultDiskID { parts.append(disk.uuidString) }
            if let radio = inst.wirelessOption { parts.append("wireless=\(radio.jsonText)") }
            // As it is, so a value the driver refuses differs too.
            if let clock = inst.config?["vmOpts"]?["hanalima"]?["clockDivisor"], clock.intValue != 1 { parts.append("clock=\(clock.jsonText)") }
            if let start = inst.config?["vmOpts"]?["hanalima"]?["clockStart"], start != .string("") { parts.append("clockStart=\(start.jsonText)") }
            if let board = inst.boardID { parts.append("board=\(board.uuidString)") }
            return SHA256.hash(data: Data(parts.joined(separator: "\u{1}").utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        }
    }
    /// A simulated Wi-Fi network.
    public struct ExistingWireless: Sendable, Equatable {
        public var id: UUID
        public var name: String
        public var ownedByMCP: Bool
        /// The VMs with a radio in it.
        public var vms: [String]
        public init(id: UUID, name: String, ownedByMCP: Bool, vms: [String]) { self.id = id; self.name = name; self.ownedByMCP = ownedByMCP; self.vms = vms }
    }
    public var vms: [ExistingVM]
    public var networks: [VirtualNetwork]
    public var wireless: [ExistingWireless]
    /// Names of networks in the MCP ledger.
    public var ownedNetworks: Set<String>
    public var templates: [LimaTemplate]
    public var physicalMemory: Int64
    /// Memory of the VMs running now.
    public var runningMemory: Int64
    public var hasDriver: Bool
    /// macOS 27 and HanaLima's driver: fault disks and simulated Wi-Fi.
    public var canUseCustomDevices: Bool
    public init(vms: [ExistingVM], networks: [VirtualNetwork], ownedNetworks: Set<String>, templates: [LimaTemplate],
                physicalMemory: Int64, runningMemory: Int64, hasDriver: Bool, canUseCustomDevices: Bool = false, wireless: [ExistingWireless] = []) {
        self.vms = vms; self.networks = networks; self.ownedNetworks = ownedNetworks; self.templates = templates
        self.physicalMemory = physicalMemory; self.runningMemory = runningMemory; self.hasDriver = hasDriver
        self.canUseCustomDevices = canUseCustomDevices; self.wireless = wireless
    }
}

/// The planner's answer. `problems` empty = ready to apply.
public struct TopologyPlan: Equatable, Sendable {
    /// `existing`: a network the declaration attaches to and leaves as it is.
    public enum Action: String, Sendable { case create, unchanged, existing }

    public struct PlannedNetwork: Equatable, Sendable {
        public var action: Action
        /// To save as is (reservations and router filled in).
        public var network: VirtualNetwork
        /// An existing network the user made (attaching to it needs their approval).
        public var theUsers = false
    }
    public struct PlannedWireless: Equatable, Sendable {
        public var action: Action
        public var name: String
        public var ssid: String
        public var fastRoaming = false
        /// Nil until it is made.
        public var id: UUID?
    }
    /// Whether `network` is planned as guestOnlyL2 (nothing leased; checked by its switch).
    public func isL2(_ network: String) -> Bool {
        networks.contains { $0.network.name == network && $0.network.mode == .guestOnlyL2 }
    }
    public struct PlannedVM: Equatable, Sendable {
        public var action: Action
        public var name: String
        /// For `limactl create`; NICs, NIC 0, provisioning and mounts are in `setExpressions`.
        public var options: CreateOptions
        /// The template as pinned at plan time (e.g. "alpine-3.24"), also in options.template.
        public var template: String
        public var bootstrapUsernet: Bool
        /// network name -> (mac, ip?) for this VM's NICs on planned networks.
        public var nics: [PlannedNIC]
        public var memoryBytes: Int64
        /// The allow list of the gateway example, if it gets that.
        public var gatewayAllow: [String]?
        /// The examples it gets (the gateway is shown apart).
        public var provision: [ProvisionExample.ID] = []
        public var bootScript: String?
        public var portForwards: [TopologySpec.PortForward] = []
        /// Added between create and the first start.
        public var faultDiskGiB: Int?
        /// Its radio is added between create and the first start. `uplink` is the network's real name.
        public var wifi: TopologySpec.WiFi?
        /// What the VM is made from (template, sizes, every set expression, the bootstrap, the fault disk, the Wi-Fi network): the
        /// ledger keeps it, and an existing VM is reused only for the same fingerprint.
        public var fingerprint: String

        /// NIC 0 on its first boot: always, or until that boot is over (`bootstrapUsernet`).
        public var startsWithUsernet: Bool { !options.setExpressions.contains(".vmOpts.hanalima.usernet = false") }
        /// NIC 0 once it is built.
        public var keepsUsernet: Bool { startsWithUsernet && !bootstrapUsernet }
    }
    /// `network`'s NIC is the port of an access point: it has no address, and no lease.
    public static func isUplink(_ network: String, of vm: PlannedVM) -> Bool { vm.wifi?.uplink == network }
    /// The guest-only network that serves the stations of a Wi-Fi network, when its access points have one.
    public func uplink(of wireless: String) -> String? { vms.lazy.compactMap { $0.wifi?.network == wireless ? $0.wifi?.uplink : nil }.first }
    /// The stations that are on `network` by air.
    public func stations(on network: String) -> [PlannedVM] {
        vms.filter { vm in vm.wifi.map { $0.role == .station && uplink(of: $0.network) == network } == true }
    }
    /// Why `network` can't lease an address to each NIC and station that needs one, or nil.
    func leaseShortage(on network: VirtualNetwork) -> String? {
        let wired = vms.filter { !Self.isUplink(network.name, of: $0) }.flatMap(\.nics).filter { $0.network == network.name && $0.ip == nil }
        let count = wired.count + stations(on: network.name).count
        guard let left = network.leasableAddressCount, count > left else { return nil }
        return "\(count) NICs and Wi-Fi stations take an address by DHCP, but only \(left) are left to lease"
    }
    public struct PlannedNIC: Equatable, Sendable {
        public var network: String
        public var mac: String
        public var ip: String?
    }

    public var networks: [PlannedNetwork]
    public var wireless: [PlannedWireless] = []
    /// In start order: routers first, then access points, then the rest in declaration order.
    public var vms: [PlannedVM]
    public var group: String?
    public var verifyOutside: String?
    /// "key=value" notes of what HanaLima filled in (driver, DHCP server address, pinned template...).
    public var filled: [String]
    public var assumptions: [TopologySpec.Assumption]
    public var problems: [PlanProblem]
    /// Reasons a person must approve in the app (empty in the stage 2 trial).
    public var approvals: [String]
}
