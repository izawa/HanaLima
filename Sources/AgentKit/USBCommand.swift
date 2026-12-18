import Foundation
import LimaKit
import MCPKit

/// What the `usb` tool was asked (docs/14 §12): the edits the app's USB page makes to the routes,
/// and attaching a device again. Devices and rules are named by the ids `inspect usb` showed
/// with `revision`.
public struct USBCommand: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// The device's own rule sends it to `vm`; `bySerial` nil: by serial number if that
        /// tells it apart, else by port.
        case route(device: String, vm: String, bySerial: Bool?)
        /// The device's own rules go: it follows the default.
        case inherit(device: String)
        /// Devices without a rule go to `vm`; nil: nowhere (held).
        case setDefault(vm: String?)
        /// A rule for a device not reported now goes to another VM.
        case retarget(rule: String, vm: String)
        case forget(rule: String)
        /// Detach from its VM and attach again; the routes stay.
        case reattach(device: String)
    }

    public var action: Action
    public var revision: String

    public init(_ arguments: DeviceArguments) throws {
        typealias Failure = DeviceArguments.Failure
        let input = arguments.input
        let known: Set = ["key", "action", "revision", "device", "rule", "vm", "match"]
        if let unknown = input.objectValue?.keys.first(where: { !known.contains($0) }) { throw Failure.invalid("unknown argument: \(unknown)") }
        func string(_ key: String) throws -> String? {
            guard let raw = input[key] else { return nil }
            guard let value = raw.stringValue, !value.isEmpty else { throw Failure.invalid("\(key) must be a non-empty string") }
            return value
        }
        guard let revision = try string("revision") else { throw Failure.invalid("revision is required: the one inspect usb showed") }
        self.revision = revision
        let (device, rule, vm, match) = (try string("device"), try string("rule"), try string("vm"), try string("match"))
        /// Exactly the arguments the action takes: one that would be ignored is an error.
        func only(_ allowed: String...) throws {
            for (key, value) in [("device", device), ("rule", rule), ("vm", vm), ("match", match)] {
                if allowed.contains(key) {
                    if value == nil, key != "match" { throw Failure.invalid("\(key) is required for this action") }
                } else if value != nil {
                    throw Failure.invalid("\(key) isn't an argument of this action")
                }
            }
        }
        switch input["action"]?.stringValue {
        case "route":
            try only("device", "vm", "match")
            guard match == nil || ["serial", "port"].contains(match) else { throw Failure.invalid("match must be serial or port") }
            action = .route(device: device!, vm: vm!, bySerial: match.map { $0 == "serial" })
        case "inherit": try only("device"); action = .inherit(device: device!)
        case "set_default": try only("vm"); action = .setDefault(vm: vm!)
        case "clear_default": try only(); action = .setDefault(vm: nil)
        case "retarget": try only("rule", "vm"); action = .retarget(rule: rule!, vm: vm!)
        case "forget": try only("rule"); action = .forget(rule: rule!)
        case "reattach": try only("device"); action = .reattach(device: device!)
        default: throw Failure.invalid("action must be route, inherit, set_default, clear_default, retarget, forget or reattach")
        }
    }
}

extension USBInspection {
    public typealias Failure = DeviceArguments.Failure

    /// The saved routes, if `revision` is the one they have now.
    public func routes(at revision: String) throws -> USBRoutes {
        guard supported else { throw Failure.invalid("this Mac or this build of HanaLima can't pass USB devices to VMs") }
        guard case .success(let saved) = routes else { throw Failure.invalid("the saved routes can't be read") }
        guard Self.revision(saved) == revision else { throw Failure.invalid("STALE: the routes are at another revision now; inspect usb again") }
        return saved
    }

    public func row(_ id: String) throws -> USBDeviceRow {
        guard let row = rows.first(where: { $0.id == id }) else {
            throw Failure.invalid("STALE: no device \(id) now (connected again, it has a new id); inspect usb again")
        }
        return row
    }

    /// A VM a route can name: on HanaLima's driver, started at least once.
    public func target(_ vm: String) throws -> USBTarget {
        guard let target = targets[vm] else {
            throw Failure.invalid("\(vm) can't receive USB devices: not a VM on HanaLima's driver that has been started once")
        }
        return target
    }

    /// The rule `id` names among those for devices not reported now.
    public func absentRule(_ id: String, in saved: USBRoutes) throws -> USBRoutes.Rule {
        guard let index = Self.ruleIndex(id), saved.rules.indices.contains(index),
              USBRoutingBoard.absentRules(saved, rows: rows).contains(saved.rules[index]) else {
            throw Failure.invalid("no rule \(id) for a device not reported now; a connected device's rule is changed with route or inherit")
        }
        return saved.rules[index]
    }

    /// Whether a new rule for `row` goes by serial number: as asked, if the device can be told
    /// apart that way now.
    public func bySerial(_ asked: Bool?, for row: USBDeviceRow) throws -> Bool {
        let possible = matches(row, among: rows)
        guard let chosen = asked.map({ $0 ? "serial" : "port" }) ?? possible.first else {
            throw Failure.invalid("this device can't be told apart, so no rule can name it; plugging it in again may help")
        }
        guard possible.contains(chosen) else { throw Failure.invalid("this device can't be matched by \(chosen); possible: \(possible.joined(separator: ","))") }
        return chosen == "serial"
    }

    /// "Stick 8564:1000" for job rows and the approval.
    public static func label(_ identity: USBDeviceIdentity) -> String {
        identity.name.map { "\(clean($0)) \(identity.ids)" } ?? identity.ids
    }
}
