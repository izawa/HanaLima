import AgentKit
import Foundation
import LimaKit
import MCPKit

/// What a `usb` job changes in the routes, for the approval sheet.
enum USBChange {
    case route(device: String, vm: String, bySerial: Bool)
    /// `row`: the device, to look again at save time for another one that shares its serial rule.
    case inherit(device: String, row: USBDeviceRow)
    case setDefault(vm: String?)
    case retarget(rule: String, vm: String)
    /// `vm`: where the device goes from then on, by the default; nil: held.
    case forget(rule: String, vm: String?)
}

/// The `usb` tool (docs/14 §12, docs/19): what the app's USB page does, as jobs. Every one is
/// approved in the app, also for VMs made through MCP: a device is the person's, taking one from
/// a guest that uses it can lose data, and a radio transmits once a guest drives it.
extension DeviceJobs {
    /// How long a job watches the drivers act on what it did.
    private static let settleTime: Duration = .seconds(15)

    func usb(_ arguments: MCPKit.JSONValue, asked: Int) async throws -> String {
        try await call("usb", arguments, asked: asked) { [self] args in
            let command = try USBCommand(args)
            // The drivers' answers and the routes of now, not of the USB page's last poll.
            let snapshot = await model.usbInspection()
            let saved = try snapshot.routes(at: command.revision)
            if case .reattach(let id) = command.action {
                let row = try snapshot.row(id)
                guard let vm = row.holder, row.device.state == .attached else { throw Failure.invalid("the device isn't attached to a VM") }
                guard snapshot.reports[vm]?.canReattach == true else {
                    throw Failure.invalid("\(vm) runs an older HanaLima's driver, which can't do this: restart the VM")
                }
                return (.usbReattach(device: row, vm: vm, revision: saved.revision), "usb reattach \(USBInspection.label(row.device.identity)) on \(vm)", true)
            }
            let (step, change, summary) = try await prepare(command.action, snapshot, saved)
            switch step {
            case .unchanged: throw Failure.invalid("nothing to change: the routes say that already")
            case .refused(let refusal): throw Failure.invalid(refusal.english)
            case .ready(let pending): return (.usbRoutes(pending, change), "usb " + summary, true)
            }
        }
    }

    private func prepare(_ action: USBCommand.Action, _ snapshot: USBInspection, _ saved: USBRoutes) async throws
        -> (USBRoutesStep, USBChange, String) {
        let since = saved.revision
        switch action {
        case .route(let id, let vm, let asked):
            let row = try snapshot.row(id), target = try snapshot.target(vm)
            let bySerial = try snapshot.bySerial(asked, for: row), label = USBInspection.label(row.device.identity)
            return (await model.prepareUSBRoute(for: row, to: target, bySerial: bySerial, since: since),
                    .route(device: USBRoutingView.fullLabel(row.device.identity), vm: vm, bySerial: bySerial), "route \(label) → \(vm) by \(bySerial ? "serial" : "port")")
        case .inherit(let id):
            let row = try snapshot.row(id), label = USBInspection.label(row.device.identity)
            // Dropping a serial rule two connected devices share would send the other one to
            // the default too, which the approval wouldn't show.
            if Self.sharesSerialRule(row, snapshot, saved) { throw Failure.invalid(Self.sharedRule) }
            return (await model.prepareUSBRoute(for: row, to: nil, bySerial: true, since: since), .inherit(device: USBRoutingView.fullLabel(row.device.identity), row: row), "inherit \(label)")
        case .setDefault(let vm):
            let target = try vm.map(snapshot.target)
            return (await model.prepareUSBRoutes(since: since) { $0.defaultRoute = target }, .setDefault(vm: vm), "default → \(vm ?? "none")")
        case .retarget(let id, let vm):
            let rule = try snapshot.absentRule(id, in: saved), target = try snapshot.target(vm)
            let label = USBRoutingView.label(rule.match)
            return (await model.prepareUSBRoutes(since: since) { routes in
                if let i = routes.rules.firstIndex(where: { $0.match == rule.match }) { routes.rules[i].destination = target }
            }, .retarget(rule: label, vm: vm), "retarget \(id) → \(vm)")
        case .forget(let id):
            let rule = try snapshot.absentRule(id, in: saved)
            return (await model.prepareUSBRoutes(since: since) { $0.rules.removeAll { $0.match == rule.match } },
                    .forget(rule: USBRoutingView.label(rule.match), vm: saved.defaultRoute.map { model.usbName(of: $0) ?? "" }), "forget \(id)")
        case .reattach:
            throw Failure.invalid("reattach changes no routes")
        }
    }

    private static let sharedRule = "another connected device shares this device's serial rule: route each of them by match port first"

    private static func sharesSerialRule(_ row: USBDeviceRow, _ snapshot: USBInspection, _ saved: USBRoutes) -> Bool {
        guard let match = row.device.identity.serialMatch, saved.rules.contains(where: { $0.match == match }) else { return false }
        return snapshot.rows.contains { $0.id != row.id && $0.device.identity.serialMatch == match }
    }

    func fail(_ jobID: String, _ target: String, _ message: String) {
        state.jobs.record(jobID, JobTargetResult(target: target, outcome: "failed", message: message))
    }

    /// Saves the approved routes, unless more would be taken away now than the person saw,
    /// then reports where each device is once the drivers have acted.
    func runUSBRoutes(_ pending: PendingUSBRoutes, _ change: USBChange, jobID: String) async {
        let before = await model.usbInspection()
        // A second device with the same serial number may have been plugged in while this waited.
        if case .inherit(_, let row) = change, let routes = try? before.routes.get() {
            guard before.unreachable.isEmpty else { return fail(jobID, "routes", "a running VM's driver doesn't answer, so the devices can't be checked; try again") }
            if Self.sharesSerialRule(row, before, routes) { return fail(jobID, "routes", "STALE: " + Self.sharedRule) }
        }
        let saved: USBRoutes
        switch await model.commitUSBRoutes(pending, stillWanted: { self.stillWanted(jobID) }) {
        case .saved(let routes): saved = routes
        case .moreTaken: return fail(jobID, "routes", "STALE: more devices would move now than the user approved; inspect usb again")
        case .refused(let refusal): return fail(jobID, "routes", refusal.english)
        }
        state.jobs.record(jobID, JobTargetResult(target: "routes", outcome: "done", message: "saved, revision \(USBInspection.revision(saved))"))
        // Saved isn't arrived: the drivers read the routes, detach, and the device comes back.
        // A device on its way (waiting out the grace before an attach) isn't there yet either.
        // Arrived: with the VM the routes name, or held for a reason that waiting won't change.
        func arrived(_ row: USBDeviceRow, _ snapshot: USBInspection) -> Bool {
            let at = snapshot.where_(row)
            return at[2].hasPrefix("held:") || (at[2] == "attached" && at[0] == at[1])
        }
        func stale(_ snapshot: USBInspection) -> [String] {
            (snapshot.unreachable + snapshot.reports.filter { $0.value.revision != saved.revision }.keys).sorted()
        }
        // A device being enumerated again is in no driver's list for a moment.
        func missing(_ snapshot: USBInspection) -> [USBDeviceRow] {
            before.rows.filter { USBRoutingBoard.find($0, in: snapshot.rows) == nil }
        }
        let snapshot = await settled { now in stale(now).isEmpty && missing(now).isEmpty && now.rows.allSatisfy { arrived($0, now) } }
        func unverified(_ target: String, _ message: String) {
            state.jobs.record(jobID, JobTargetResult(target: target, outcome: "unverified", message: message))
        }
        if !stale(snapshot).isEmpty {
            unverified("drivers", "no answer from, or the new routes not read yet by: \(stale(snapshot).joined(separator: ", ")); inspect usb")
        }
        for row in missing(snapshot) {
            unverified("device \(row.id)", "\(USBInspection.label(row.device.identity)) isn't reported by any driver now; inspect usb")
        }
        for row in snapshot.rows {
            let columns = [USBInspection.label(row.device.identity)] + snapshot.where_(row)
            state.jobs.record(jobID, JobTargetResult(target: "device \(row.id)", outcome: arrived(row, snapshot) ? "done" : "unverified",
                                                     message: columns.joined(separator: " ")))
        }
    }

    /// Asked last before a job changes anything: not cancelled meanwhile, and its record can be saved.
    func stillWanted(_ jobID: String) -> Bool {
        state.saveError == nil && state.jobs.job(jobID)?.cancelRequested == false
    }

    /// Asks the VM's driver to detach the device, and reports whether it came back attached.
    func runUSBReattach(_ device: USBDeviceRow, vm: String, revision: String, jobID: String) async {
        let label = USBInspection.label(device.device.identity)
        let before = await model.usbInspection()
        // As approved: the same routes, which still send it to the VM it is attached to.
        guard (try? before.routes.get())?.revision == revision,
              let row = before.rows.first(where: { $0.id == device.id }), row.holder == vm, row.device.state == .attached,
              row.device.destination.flatMap({ target in before.targets.first { $0.value == target }?.key }) == vm,
              let dir = model.instance(named: vm).map({ URL(fileURLWithPath: $0.dir) }) else {
            return fail(jobID, label, "STALE: the routes changed or the device is no longer attached to \(vm); inspect usb again")
        }
        guard stillWanted(jobID) else { return fail(jobID, label, USBRoutesRefusal.withdrawn.english) }
        do {
            let request = DriverControl.Request(op: .usbReattach, usbDevice: device.id, usbRevision: revision)
            _ = try await Task.detached { try DriverControl.send(request, instanceDir: dir) }.value
        } catch {
            // The driver's own words (English, no paths), or that it didn't answer.
            return fail(jobID, label, "the driver of \(vm) refused: \((error as? DriverControl.Failure)?.description ?? "no answer")")
        }
        // Detached, the device is enumerated again and comes back under a new id; one that
        // isn't comes back under the old id after the driver's grace.
        // Left: the driver answers and no longer has it attached or on its way out (a detach
        // that fails goes back to attached). Back: the same device (by serial number and port).
        var left = false
        func back(_ snapshot: USBInspection) -> USBDeviceRow? {
            guard let row = USBRoutingBoard.find(device, in: snapshot.rows), row.holder == vm, row.device.state == .attached else { return nil }
            return row
        }
        let after = await settled { snapshot in
            if !left, !snapshot.unreachable.contains(vm), snapshot.reports[vm] != nil {
                let old = snapshot.reports[vm]?.devices.first { $0.registryID == device.id }
                // Also on its way back in already (a poll slower than the driver's grace).
                left = old == nil || [.observed, .waiting, .attaching].contains(old!.state)
            }
            return left && back(snapshot) != nil
        }
        if left, let row = back(after) {
            state.jobs.record(jobID, JobTargetResult(target: label, outcome: "done", message: "attached to \(vm) again as device \(row.id)"))
        } else {
            fail(jobID, label, left ? "detached, but not attached to \(vm) again within \(Self.settleTime.components.seconds) s; inspect usb"
                                    : "the device didn't leave \(vm) within \(Self.settleTime.components.seconds) s; inspect usb")
        }
    }

    /// The drivers' answers once `done` holds, or after `settleTime` whatever they are.
    private func settled(_ done: (USBInspection) -> Bool) async -> USBInspection {
        let deadline = ContinuousClock.now + Self.settleTime
        while true {
            let snapshot = await model.usbInspection()
            if done(snapshot) || ContinuousClock.now >= deadline { return snapshot }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }
}
