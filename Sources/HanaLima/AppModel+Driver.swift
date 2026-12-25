import AppKit
import LimaKit

extension AppModel {
    // MARK: - Pause (docs/11, stage 1)

    func isPaused(_ name: String) -> Bool { pausedInstances.contains(name) }

    /// Why a VM can't be paused now, or nil. Only `hanalima` VMs (Lima's vz has no way to
    /// pause), and only once ready: the driver refuses before SSH is set up anyway.
    func pauseBlocker(_ name: String) -> String? {
        guard let instance = instance(named: name), instance.isRunning else { return String(localized: "実行中ではありません。") }
        if !instance.usesHanaLimaDriver { return String(localized: "一時停止できるのは、HanaLima のドライバーで動く仮想マシンだけです。") }
        if !isReady(name) { return String(localized: "起動の完了を待っています。") }
        if isBusy(name) { return String(localized: "処理中は一時停止できません。") }
        if usbBoards[name] != nil { return String(localized: "USB の基板を使う仮想マシンは一時停止できません。") }
        return nil
    }

    func pause(_ name: String) { Task { await sendPauseOpShowingErrors(.pause, kind: .pause, to: name) } }
    func resume(_ name: String) { Task { await sendPauseOpShowingErrors(.resume, kind: .resume, to: name) } }

    private func sendPauseOpShowingErrors(_ op: DriverControl.Op, kind: Operation.Kind, to name: String) async {
        if let error = await sendPauseOp(op, kind: kind, to: name) {
            alert = AlertMessage(title: String(localized: "\(name) の\(kind.label)に失敗しました"), message: error)
        }
    }

    /// Asks the driver to pause or resume; returns the error, or nil.
    func sendPauseOp(_ op: DriverControl.Op, kind: Operation.Kind, to name: String) async -> String? {
        guard let instance = instance(named: name), instance.usesHanaLimaDriver else { return "not a hanalima VM" }
        guard !isBusy(name) else { return "busy with another operation" }
        let dir = instance.instanceDir
        operations[name] = Operation(kind: kind)
        pauseEpochs[name, default: 0] += 1
        var failure: String?
        do {
            let response = try await Task.detached { try DriverControl.send(DriverControl.Request(op: op), instanceDir: dir) }.value
            if ["paused", "pausing"].contains(response.state) { pausedInstances.insert(name) } else { pausedInstances.remove(name) }
        } catch {
            failure = "\(error)"
        }
        // Pause and resume take milliseconds; nothing to keep on screen.
        operations[name] = nil
        pauseEpochs[name, default: 0] += 1
        return failure
    }

    /// Whether the driver has the guest paused; nil without an answer (a timeout, the driver
    /// restarting). Pausing and resuming last milliseconds; neither answers the guest.
    nonisolated static func driverPaused(instanceDir: URL) -> Bool? {
        let response = try? DriverControl.send(.init(op: .status), instanceDir: instanceDir, timeout: 2)
        return response?.state.map(pausedState)
    }

    private nonisolated static func pausedState(_ state: String) -> Bool {
        ["paused", "pausing", "resuming"].contains(state)
    }

    /// One status request per driver covers both pause and the disk attached on this boot.
    func refreshPausedInstances(_ list: [LimaInstance]) async {
        let targets = list.filter { $0.isRunning && $0.usesHanaLimaDriver }
        let names = Set(targets.map(\.name))
        if !pausedInstances.isSubset(of: names) { pausedInstances.formIntersection(names) }
        for name in faultDiskStates.keys where !names.contains(name) {
            faultDiskStates[name] = nil
            faultPollIDs[name] = nil
        }
        await withTaskGroup(of: Void.self) { group in
            for vm in targets { group.addTask { await self.refreshDriverStatus(vm) } }
        }
    }

    /// Asks one running VM's driver now, and its fault disk if it has one; returns its answer.
    @concurrent @discardableResult
    nonisolated func refreshDriverStatus(_ vm: LimaInstance) async -> DriverControl.Response? {
        let epoch = await pauseEpochs[vm.name, default: 0]
        let response = try? DriverControl.send(.init(op: .status), instanceDir: vm.instanceDir, timeout: 2)
        await applyDriverStatus(response, to: vm, pauseEpoch: epoch)
        return response
    }

    private func applyDriverStatus(_ response: DriverControl.Response?, to vm: LimaInstance, pauseEpoch: Int) async {
        let name = vm.name
        guard let current = instance(named: name), current.isRunning, current.usesHanaLimaDriver,
              current.driverPID == vm.driverPID else { return }
        guard let response else {
            if faultDiskStates[name]?.unreachable != true {
                faultDiskStates[name, default: FaultDiskRuntime()].unreachable = true
            }
            return
        }
        // A pause or resume started or finished meanwhile knows better than this answer.
        if let state = response.state, pauseEpochs[name, default: 0] == pauseEpoch, !isBusy(name),
           Self.pausedState(state) != isPaused(name) {
            if Self.pausedState(state) { pausedInstances.insert(name) } else { pausedInstances.remove(name) }
        }
        if response.faultDisk == true {
            if faultDiskStates[name]?.attached != true { faultDiskStates[name] = FaultDiskRuntime(attached: true) }
            await pollFaultDisk(name)
        } else {
            faultPollIDs[name] = nil
            let state = FaultDiskRuntime(attached: response.faultDisk)
            if faultDiskStates[name] != state { faultDiskStates[name] = state }
        }
    }

    /// Shows the window of a VM on HanaLima's own driver (`vmType: hanalima`), which the driver
    /// process keeps even when it's been closed. Lima's vz can't reopen its window.
    func openScreen(_ instance: LimaInstance) {
        let dir = instance.instanceDir
        let pid = instance.driverPID
        Task {
            do {
                _ = try await Task.detached { try DriverControl.send(DriverControl.Request(op: .openScreen), instanceDir: dir) }.value
                // The driver activates itself; from the active app this makes it reliable.
                if let pid { NSRunningApplication(processIdentifier: pid_t(pid))?.activate() }
            } catch {
                alert = AlertMessage(title: String(localized: "画面を開けませんでした"), message: "\(error)")
            }
        }
    }
}
