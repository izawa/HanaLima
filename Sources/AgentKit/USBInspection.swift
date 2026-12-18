import Foundation
import LimaKit

/// The USB accessories HanaLima has and the routes that send them to VMs, as tab-separated rows
/// for MCP's `inspect` (docs/14 §12, docs/19). Reads only. Only what the drivers report is here:
/// what is plugged into the Mac and not assigned to HanaLima isn't listed, and serial numbers,
/// VM folders and the drivers' error texts stay out.
public struct USBInspection: Sendable {
    /// False on a Mac or a build that can't pass USB devices to VMs.
    public var supported: Bool
    public var routes: Result<USBRoutes, USBRoutes.LoadError>
    /// What each running `hanalima` VM's driver reports, by VM name.
    public var reports: [String: USBRoutingStatus]
    /// The VMs a route can name, by name.
    public var targets: [String: USBTarget]
    /// Running VMs with the `hanalima` driver, answering or not.
    public var running: [String]
    /// Of `running`: those whose driver didn't answer.
    public var unreachable: [String]
    /// Of `running`: those whose driver is from before routing.
    public var oldDrivers: [String]

    public init(supported: Bool, routes: Result<USBRoutes, USBRoutes.LoadError>, reports: [String: USBRoutingStatus],
                targets: [String: USBTarget], running: [String], unreachable: [String] = [], oldDrivers: [String] = []) {
        self.supported = supported; self.routes = routes; self.reports = reports; self.targets = targets
        self.running = running; self.unreachable = unreachable; self.oldDrivers = oldDrivers
    }

    public static let deviceHeader = "device\tname\tvid:pid\tmatch\trule\tdestination\tholder\tstate"
    public static let ruleHeader = "rule\tvid:pid\tmatch\tdestination"

    public var rows: [USBDeviceRow] { USBRoutingBoard.rows(reports) }

    /// What `usb` takes as `revision`: the saved table's, shortened; `initial` before any save.
    public static func revision(_ routes: USBRoutes) -> String {
        routes.revision.isEmpty ? "initial" : String(routes.revision.prefix(8)).lowercased()
    }

    /// `r<n>`: the rule's place in the table of the revision shown with it.
    public static func ruleID(_ index: Int) -> String { "r\(index)" }

    public static func ruleIndex(_ id: String) -> Int? {
        id.hasPrefix("r") ? Int(id.dropFirst()) : nil
    }

    func name(of target: USBTarget?) -> String {
        guard let target else { return "-" }
        return targets.first { $0.value == target }?.key ?? "?"
    }

    /// The ways a rule can tell `row`'s device apart now: not by a serial number another
    /// connected device has too.
    public func matches(_ row: USBDeviceRow, among rows: [USBDeviceRow]) -> [String] {
        let identity = row.device.identity
        let shared = rows.contains { $0.id != row.id && $0.device.identity.serialMatch == identity.serialMatch }
        return (identity.serialMatch != nil && !shared ? ["serial"] : []) + (identity.portMatch != nil ? ["port"] : [])
    }

    /// Attached and the like with a holder; otherwise why the device is held.
    public func state(_ row: USBDeviceRow) -> String {
        let device = row.device
        if row.holder != nil { return device.state.rawValue }
        if let hold = device.hold { return "held:\(hold.rawValue)" }
        guard let destination = device.destination else { return "unknown" }
        guard let vm = targets.first(where: { $0.value == destination })?.key else { return "held:destinationMissing" }
        guard running.contains(vm) else { return "held:destinationStopped" }
        // macOS gives a device to the app its menu names: a VM started from Terminal or at
        // login is "Unknown Application" there, one started by HanaLima is HanaLima.
        if let devices = reports[vm]?.devices, !devices.contains(where: { $0.identity.matches(device.identity) }) {
            return "held:notGivenToDestination"
        }
        return "waiting"
    }

    /// The last three columns of a device's row: destination, holder, state.
    public func where_(_ row: USBDeviceRow) -> [String] {
        [name(of: row.device.destination), row.holder ?? "-", state(row)]
    }

    public var text: String {
        guard supported else {
            return "# usb unsupported\nnote\tthis Mac or this build of HanaLima can't pass USB devices to VMs (macOS 27 and a Developer ID build)"
        }
        var lines: [String] = [], notes: [String] = []
        let saved = try? routes.get()
        let revision = saved.map(Self.revision) ?? "-"
        lines.append("# usb revision=\(revision) default=\(name(of: saved?.defaultRoute)) drivers=\(running.count)")
        if case .failure = routes { notes.append("the saved routes can't be read: changes are refused (the USB page in the HanaLima app says why)") }

        let rows = rows
        if !rows.isEmpty {
            lines.append(Self.deviceHeader)
            for row in rows {
                let identity = row.device.identity
                let matches = matches(row, among: rows)
                lines.append(([row.id, Self.clean(identity.name ?? "-"), identity.ids, matches.isEmpty ? "-" : matches.joined(separator: ","),
                               row.device.rule.map { $0 == .defaultRoute ? "default" : $0.rawValue } ?? "-"] + where_(row)).joined(separator: "\t"))
                if !row.errors.isEmpty { notes.append("\(row.id): the driver reported an error; see the USB page in the HanaLima app") }
            }
            if rows.contains(where: { state($0) == "held:notGivenToDestination" }) {
                notes.append("held:notGivenToDestination: macOS gives the device to another app. The user must choose, in Virtual Machine Accessories in the menu bar, "
                    + "“Use with HanaLima” if HanaLima started the destination VM, “Use with Unknown Application” if Terminal or login did")
            }
        } else if running.isEmpty {
            notes.append("no VM with the HanaLima driver is running, so which devices HanaLima has can't be known: start one and inspect usb again")
        } else if unreachable.count < running.count {
            notes.append("no device has reached HanaLima. A person must choose “Use with HanaLima” for the device in Virtual Machine Accessories in the menu bar "
                + "(shown while a VM with the HanaLima driver runs; VMs started from Terminal or at login are “Unknown Application” there)")
        }
        if let saved {
            let absent = USBRoutingBoard.absentRules(saved, rows: rows)
            if !absent.isEmpty {
                lines.append("# rules for devices not reported now")
                lines.append(Self.ruleHeader)
                for rule in absent {
                    guard let index = saved.rules.firstIndex(of: rule) else { continue }
                    let match = rule.match.isSerial ? "serial" : String(format: "port 0x%08x", rule.match.locationID ?? 0)
                    lines.append([Self.ruleID(index), String(format: "%04x:%04x", rule.match.vendor, rule.match.product), match,
                                  name(of: rule.destination)].joined(separator: "\t"))
                }
            }
            if reports.values.contains(where: { $0.revision != saved.revision }) {
                notes.append("the drivers are still reading the saved routes: inspect usb again in a moment")
            }
        }
        for vm in unreachable.sorted() { notes.append("the driver of \(vm) doesn't answer: the list may be incomplete, and changes that could take a device from it are refused") }
        for vm in oldDrivers.sorted() { notes.append("\(vm) runs an older HanaLima's driver: it follows the routes after a restart") }
        return (lines + notes.map { "note\t\($0)" }).joined(separator: "\n")
    }

    /// A device's own name, safe in a row: one line, no tabs, at most 40 characters.
    static func clean(_ name: String) -> String {
        let flat = name.map { $0.isNewline || $0 == "\t" ? " " : $0 }
        return String(String(flat).trimmingCharacters(in: .whitespaces).prefix(40))
    }
}
