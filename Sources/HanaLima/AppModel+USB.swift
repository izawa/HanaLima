import AgentKit
import Foundation
import LimaKit
import NetworkKit

/// USB passthrough (docs/19): every running `hanalima` VM's driver is told of the USB
/// accessories the user assigns in macOS's "Virtual Machine Accessories" menu, and attaches
/// those the routes (`usb-routes.json`) send to its VM. The app writes the routes and shows
/// what the drivers report; the drivers watch the file.
extension AppModel {
    static var usbSupport: URL { NetworkPaths.supportDirectory }

    /// macOS 27 and a driver signed to claim USB accessories (a Developer ID build with the
    /// driver's provisioning profile; never an ad hoc build).
    static let offersUSBPassthrough: Bool = {
        guard #available(macOS 27, *), let dir = driverDirectory else { return false }
        return USBTarget.isEntitled(executable: dir.appending(path: DriverInstaller.driverName))
    }()

    /// Reads the routes and names the VMs they can send to.
    func updateUSBRoutes() {
        guard Self.offersUSBPassthrough else { return }
        let routes = USBRoutes.load(support: Self.usbSupport)
        if routes != usbRoutes { usbRoutes = routes }
        var targets: [String: USBTarget] = [:]
        for instance in instances where instance.usesHanaLimaDriver {
            targets[instance.name] = USBTarget(instanceDir: URL(fileURLWithPath: instance.dir))
        }
        if targets != usbTargets { usbTargets = targets }
        usbReports = usbReports.filter { name, _ in instance(named: name)?.isRunning == true }
    }

    /// The VM the routes name by `target`; nil if none is (renamed, copied, made again).
    func usbName(of target: USBTarget) -> String? {
        usbTargets.first { $0.value == target }?.key
    }

    /// Asks every running `hanalima` VM's driver, together.
    func refreshUSBReports() async {
        let running = instances.filter { $0.isRunning && $0.usesHanaLimaDriver }
        let answers = await withTaskGroup(of: (String, DriverControl.Response?).self) { group in
            for instance in running {
                let dir = URL(fileURLWithPath: instance.dir)
                group.addTask {
                    (instance.name, try? DriverControl.send(DriverControl.Request(op: .status), instanceDir: dir, timeout: 2))
                }
            }
            var answers: [String: DriverControl.Response?] = [:]
            for await (name, response) in group { answers[name] = response }
            return answers
        }
        let reports = answers.compactMapValues { $0 }
        if reports != usbReports { usbReports = reports }
        let unreachable = answers.filter { $0.value == nil }.keys.sorted()
        if unreachable != usbUnreachable { usbUnreachable = unreachable }
    }

    /// A running VM whose driver is v0.19's: it read the single USB target at its start and
    /// receives every accessory, so routes that send one elsewhere would make two VMs compete.
    var usbLegacyReceiver: String? {
        usbReports.first { $0.value.usbTarget == true && $0.value.usbRouting == nil }?.key
    }

    /// Running VMs whose driver is from before routing (v0.19, which answers `usbTarget`):
    /// not receiving by the routes until they start again.
    var usbOldDrivers: [String] {
        usbReports.filter { $0.value.usbTarget != nil && $0.value.usbRouting == nil }.keys.sorted()
    }

    /// Why the routes can't be changed now, or nil.
    var usbRoutesRefusal: USBRoutesRefusal? {
        if let name = usbLegacyReceiver { return .legacyDriver(name) }
        if case .failure(let error) = usbRoutes { return .unreadable(error.description) }
        return nil
    }

    var usbRoutesBlocker: String? { usbRoutesRefusal?.message }

    /// The page's edits: saves the routes with `change` applied; first asks if that takes a
    /// device away from the VM using it (storage there should be unmounted first).
    func changeUSBRoutes(since: String? = nil, _ change: (inout USBRoutes) -> Void) async {
        await followUSB(await prepareUSBRoutes(since: since, change))
    }

    /// The page's choice for one device (see `prepareUSBRoute`).
    func setUSBRoute(for chosen: USBDeviceRow, to destination: USBTarget?, bySerial: Bool) async {
        await followUSB(await prepareUSBRoute(for: chosen, to: destination, bySerial: bySerial))
    }

    /// The user confirmed taking `pending.taken` away.
    func confirmUSBRoutes(_ pending: PendingUSBRoutes) async {
        showUSB(await commitUSBRoutes(pending))
    }

    private func followUSB(_ step: USBRoutesStep) async {
        switch step {
        case .unchanged: break
        case .refused(let refusal): usbAlert(refusal)
        // Nothing taken away: saved at once, from the reports `prepare` has just read.
        case .ready(let pending) where pending.taken.isEmpty: showUSB(await commitUSBRoutes(pending, recheck: false))
        case .ready(let pending): pendingUSBRoutes = pending
        }
    }

    private func showUSB(_ result: USBRoutesCommit) {
        switch result {
        case .saved: break
        case .moreTaken(let pending): pendingUSBRoutes = pending
        case .refused(let refusal): usbAlert(refusal)
        }
    }

    private func usbAlert(_ refusal: USBRoutesRefusal) {
        alert = AlertMessage(title: String(localized: "USB 機器の振り分けを保存できませんでした"), message: refusal.message)
    }

    /// The routes with `change` applied and what saving them would take away from the VMs
    /// using it, for the page and for MCP (docs/14 §12); saves nothing.
    /// Ownership is asked of every driver now, not taken from the last poll; a driver that
    /// doesn't answer may have one attached, so it is asked about too.
    /// `since`: the revision the caller saw when the user chose (a caller that waited before
    /// this); another edit saved meanwhile stops this one.
    func prepareUSBRoutes(since: String? = nil, _ change: (inout USBRoutes) -> Void) async -> USBRoutesStep {
        guard case .success(var routes) = usbRoutes else { return .refused(usbRoutesRefusal ?? .unreadable("")) }
        let base = routes.revision
        if let since, since != base { return .refused(.overlapped) }
        change(&routes)
        guard routes != (try? usbRoutes.get()) else { return .unchanged }
        await refreshUSBReports()
        if usbNewRuleIsShared(routes) { return .refused(.sharedRule) }
        return .ready(PendingUSBRoutes(routes: routes, base: base, taken: usbTaken(by: routes)))
    }

    /// A rule this edit adds or changes matches two connected devices (one may have connected
    /// since the user chose): the edit isn't saved. Conflicts the edit doesn't touch stay held
    /// as they are.
    private func usbNewRuleIsShared(_ routes: USBRoutes) -> Bool {
        let before = (try? usbRoutes.get())?.rules ?? []
        let all = usbDevices.map(\.device.identity)
        return routes.rules.contains { rule in
            !before.contains(rule) && all.filter { (rule.match.isSerial ? $0.serialMatch : $0.portMatch) == rule.match }.count > 1
        }
    }

    /// What `routes` would take away now: attached devices (by connection and VM) and the VMs
    /// whose drivers don't answer.
    private func usbTaken(by routes: USBRoutes) -> PendingUSBRoutes.Taken {
        PendingUSBRoutes.Taken(
            devices: USBRoutingBoard.takenAway(by: routes, rows: usbDevices, name: usbName(of:)),
            silent: usbUnreachable,
            given: USBRoutingBoard.given(by: routes, from: (try? usbRoutes.get()) ?? USBRoutes(), rows: usbDevices)
                .map { .init(row: $0.row, vm: usbName(of: $0.to) ?? "") })
    }

    /// Saves routes the user has confirmed (or that move nothing). With `recheck`, asks the
    /// drivers again first and hands back `moreTaken` if more would be taken away now (another
    /// device attached meanwhile). Refuses if the routes saved are no longer the ones
    /// `pending.base` names (another edit came first: it would be undone).
    /// `stillWanted` is asked last, after everything that waits (MCP: the job wasn't cancelled meanwhile).
    func commitUSBRoutes(_ pending: PendingUSBRoutes, recheck: Bool = true, stillWanted: () -> Bool = { true }) async -> USBRoutesCommit {
        if recheck {
            await refreshUSBReports()
            if usbNewRuleIsShared(pending.routes) { return .refused(.sharedRule) }
            let taken = usbTaken(by: pending.routes)
            guard taken.isWithin(pending.taken) else {
                return .moreTaken(PendingUSBRoutes(routes: pending.routes, base: pending.base, taken: taken))
            }
        }
        if let refusal = await usbLegacyRefusal() ?? usbRoutesRefusal { return .refused(refusal) }
        guard stillWanted() else { return .refused(.withdrawn) }
        guard (try? USBRoutes.load(support: Self.usbSupport).get())?.revision == pending.base else {
            updateUSBRoutes()
            return .refused(.overlapped)
        }
        do {
            let saved = try pending.routes.save(support: Self.usbSupport)
            usbRoutes = .success(saved)
            return .saved(saved)
        } catch {
            return .refused(.saveFailed("\(error)"))
        }
    }

    /// v0.19's target, asked directly (not the last poll: it may not have answered yet, or
    /// may run under another Lima home): while its driver runs it receives every accessory.
    private func usbLegacyRefusal() async -> USBRoutesRefusal? {
        guard let target = USBTarget.load(from: Self.usbSupport.appending(path: USBTarget.fileName)) else { return nil }
        let dir = URL(fileURLWithPath: target.instanceDir)
        let response = await Task.detached {
            try? DriverControl.send(DriverControl.Request(op: .status), instanceDir: dir, timeout: 2)
        }.value
        let name = usbName(of: target) ?? dir.lastPathComponent
        guard let response else {
            // No answer: stopped is fine, but a driver that runs and doesn't answer may be one.
            return DriverControl.driverPID(instanceDir: dir) == nil ? nil : .silentLegacy(name)
        }
        return response.usbTarget == true && response.usbRouting == nil ? .legacyDriver(name) : nil
    }

    /// The routes with `device` sent to `destination` (nil: by the default route) by the rule
    /// `bySerial` picks, replacing the device's rules. Turning a serial rule that matches
    /// several connected devices into port rules turns it for all of them at once, to the same
    /// VM, so none falls to the default route before the user chooses.
    func prepareUSBRoute(for chosen: USBDeviceRow, to destination: USBTarget?, bySerial: Bool,
                         since: String? = nil) async -> USBRoutesStep {
        let since = since ?? (try? usbRoutes.get())?.revision
        // The devices of now, not of the last poll: one that came since must not lose its rule.
        await refreshUSBReports()
        guard let row = USBRoutingBoard.find(chosen, in: usbDevices) else { return .refused(.reconnected) }
        // Replacing a shared serial rule needs every device it matches, so no driver may be silent.
        let device = row.device.identity
        let shared = device.serialMatch.flatMap { match in (try? usbRoutes.get())?.rules.contains { $0.match == match } } ?? false
        if !bySerial, shared, !usbUnreachable.isEmpty { return .refused(.silentDrivers) }
        let rows = usbDevices
        if let routes = try? usbRoutes.get() {
            do throws(USBRoutingBoard.Refusal) {
                _ = try USBRoutingBoard.route(routes, device: row, among: rows, to: destination, bySerial: bySerial)
            } catch {
                return .refused(.rule(error))
            }
        }
        return await prepareUSBRoutes(since: since) { routes in
            routes = (try? USBRoutingBoard.route(routes, device: row, among: rows, to: destination, bySerial: bySerial)) ?? routes
        }
    }

    /// What MCP's `inspect` and `usb` read (docs/14 §12), from the drivers' answers of now.
    func usbInspection() async -> USBInspection {
        updateUSBRoutes()
        await refreshUSBReports()
        return USBInspection(
            supported: Self.offersUSBPassthrough, routes: usbRoutes, reports: usbReports.compactMapValues(\.usbRouting),
            targets: usbTargets, running: instances.filter { $0.isRunning && $0.usesHanaLimaDriver }.map(\.name),
            unreachable: usbUnreachable, oldDrivers: usbOldDrivers)
    }

    /// The accessories the drivers know, one row each (every driver is told of every one).
    var usbDevices: [USBDeviceRow] {
        USBRoutingBoard.rows(usbReports.compactMapValues(\.usbRouting))
    }

    /// Rules for devices no driver reports now (or no driver that answered).
    var usbAbsentRules: [USBRoutes.Rule] {
        guard case .success(let routes) = usbRoutes else { return [] }
        return USBRoutingBoard.absentRules(routes, rows: usbDevices)
    }

    /// A driver works by other routes than the saved ones (it hasn't read them yet).
    var usbApplying: Bool {
        guard case .success(let routes) = usbRoutes else { return false }
        return usbReports.values.contains { $0.usbRouting.map { $0.revision != routes.revision } ?? false }
    }

    /// What the driver of `instance` reports; nil if it doesn't answer.
    func usbStatus(of instance: LimaInstance) async -> DriverControl.Response? {
        guard instance.isRunning, instance.usesHanaLimaDriver else { return nil }
        let dir = URL(fileURLWithPath: instance.dir)
        let response = try? await Task.detached { try DriverControl.send(DriverControl.Request(op: .status), instanceDir: dir, timeout: 2) }.value
        usbReports[instance.name] = response
        return response
    }
}

/// Routes waiting for the user to confirm taking devices away from the VMs using them.
struct PendingUSBRoutes {
    var routes: USBRoutes
    /// The revision the edit started from.
    var base: String
    var taken: Taken

    struct Taken {
        var devices: [USBDeviceRow]
        /// VMs whose drivers don't answer: they may have devices the change takes away.
        var silent: [String]
        /// Devices the change gives to a VM they don't go to now (for MCP's approval).
        var given: [Given]
        struct Given {
            let row: USBDeviceRow
            let vm: String
            var key: String { "\(row.id) \(vm)" }
        }

        var isEmpty: Bool { devices.isEmpty && silent.isEmpty }

        /// Nothing more than `confirmed` (the same connections on the same VMs).
        func isWithin(_ confirmed: Taken) -> Bool {
            Set(devices.map { "\($0.id) \($0.holder ?? "")" }).isSubset(of: confirmed.devices.map { "\($0.id) \($0.holder ?? "")" })
                && Set(silent).isSubset(of: confirmed.silent)
                && Set(given.map(\.key)).isSubset(of: confirmed.given.map(\.key))
        }

        /// "device (VM)" for the confirmation.
        var labels: [String] {
            devices.map { String(localized: "\($0.device.identity.name ?? $0.device.identity.ids)（\($0.holder ?? "")）") }
                + silent.map { String(localized: "「\($0)」の機器（応答しないので確かめられません）") }
        }
    }
}

/// What preparing a change to the routes gives: nothing to do, the routes to save (with what
/// saving takes away, for the person to confirm), or why not.
enum USBRoutesStep {
    case unchanged
    case ready(PendingUSBRoutes)
    case refused(USBRoutesRefusal)
}

enum USBRoutesCommit {
    case saved(USBRoutes)
    /// More would be taken away now than was confirmed: ask again with these.
    case moreTaken(PendingUSBRoutes)
    case refused(USBRoutesRefusal)
}

/// Why the routes can't be changed: `message` for the page, `english` for MCP.
enum USBRoutesRefusal: Equatable {
    /// A VM still runs v0.19's driver, which receives every accessory.
    case legacyDriver(String)
    /// The driver of v0.19's target runs and doesn't answer.
    case silentLegacy(String)
    case unreadable(String)
    /// Another edit was saved since the caller read the routes.
    case overlapped
    case sharedRule
    case reconnected
    case silentDrivers
    case rule(USBRoutingBoard.Refusal)
    case saveFailed(String)
    /// The request was taken back while the drivers were asked (MCP only).
    case withdrawn

    var message: String {
        switch self {
        case .legacyDriver(let name): String(localized: "「\(name)」が前のバージョンの HanaLima で起動したまま動いています。その仮想マシンを停止するまで、振り分けは変えられません。")
        case .silentLegacy(let name): String(localized: "「\(name)」のドライバーが応答しないので、前のバージョンの HanaLima で起動したものか確かめられません。しばらくしてからもう一度選んでください。")
        case .unreadable(let error): String(localized: "振り分けの設定を読めません（\(error)）。")
        case .overlapped: String(localized: "ほかの変更と重なりました。もう一度選んでください。")
        case .sharedRule: String(localized: "この規則に当たる機器がほかにもつながっています。見分け方を変えてください。")
        case .reconnected: String(localized: "機器がつなぎ直されました。もう一度選んでください。")
        case .silentDrivers: String(localized: "応答しないドライバーがあり、同じシリアル番号の機器をすべて確かめられません。しばらくしてからもう一度選んでください。")
        case .rule(.twinsWithoutPorts): String(localized: "同じシリアル番号の機器のなかに、挿したポートで見分けられないものがあります。")
        case .rule(.serialShared): String(localized: "同じシリアル番号の機器がほかにもつながっています。見分け方を「挿したポート」にしてください。")
        case .rule(.noKey): String(localized: "この機器は、選んだ見分け方では見分けられません。")
        case .saveFailed(let error): error
        case .withdrawn: ""
        }
    }

    var english: String {
        switch self {
        case .legacyDriver(let name): "\(name) still runs a driver from HanaLima 0.19, which receives every device: stop that VM first"
        case .silentLegacy(let name): "the driver of \(name) doesn't answer, so it can't be told whether it is from HanaLima 0.19: try again later"
        case .unreadable: "the saved routes can't be read"
        case .overlapped: "STALE: the routes changed since that revision; inspect usb again"
        case .sharedRule: "another connected device matches the same rule: use match port"
        case .reconnected: "STALE: the device was connected again (its id changed); inspect usb again"
        case .silentDrivers: "a driver doesn't answer, so the devices with this serial number can't all be checked: try again later"
        case .rule(.twinsWithoutPorts): "devices share this serial number and not every one can be told apart by its port"
        case .rule(.serialShared): "another connected device has the same serial number: use match port"
        case .rule(.noKey): "the device can't be told apart by that match"
        case .saveFailed: "the routes couldn't be saved"
        case .withdrawn: "not done: the job was cancelled, or HanaLima can't save its MCP state"
        }
    }
}
