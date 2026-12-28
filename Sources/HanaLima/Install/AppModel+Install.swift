import Foundation
import LimaKit

extension AppModel {
    /// The isolation preset's second step: a VM created with usernet for its first boot (so the
    /// guest could install the vsock SSH relay) has finished booting and stopped, so usernet
    /// comes off now and the next start is isolated. One created without starting, or whose
    /// start failed, keeps usernet; a hibernated one too, as its saved state needs the same devices.
    func applyPendingIsolation() {
        for inst in instances where isIsolationPending(inst.name) && !isBusy(inst.name) {
            let name = inst.name
            if !inst.usesUsernet {  // `startStream` has removed it
                clearPendingIsolation(name)
            } else if isIsolationDue(inst) {
                edit(name, set: [Self.isolateExpression]) { [weak self] ok in
                    if ok { self?.clearPendingIsolation(name) }
                }
            }
        }
    }

    nonisolated private static let isolateExpression = ".vmOpts.hanalima.usernet = false"

    private func clearPendingIsolation(_ name: String) {
        guard var meta = metadata[name] else { return }
        meta.pendingIsolation = nil
        try? meta.save()
        metadata[name] = meta
    }

    /// NIC 0 is there for the first boot only and hasn't been removed yet.
    func isIsolationPending(_ name: String) -> Bool { metadata[name]?.pendingIsolation == true }

    /// The first boot is over: NIC 0 must be gone before the VM starts again.
    func isIsolationDue(_ inst: LimaInstance) -> Bool {
        isIsolationPending(inst.name) && inst.usesUsernet && inst.status == .stopped
            && !SavedState.exists(instanceDir: inst.instanceDir) && WatchEvent.lastStartFinishedBooting(instanceDir: inst.instanceDir)
    }

    /// `limactl start`, after removing NIC 0 if that is due: a start right after the stop would
    /// otherwise come before `applyPendingIsolation`. The VM doesn't start if removing it fails.
    func startStream(_ name: String, client: LimaClient) -> AsyncThrowingStream<LogEntry, Error> {
        Self.sequence(startSteps(name, client: client))
    }

    /// Each command runs when its step is called, not before.
    func startSteps(_ name: String, client: LimaClient) -> [@Sendable () -> AsyncThrowingStream<LogEntry, Error>] {
        let start: @Sendable () -> AsyncThrowingStream<LogEntry, Error> = { client.start(name) }
        guard let dir = instance(named: name)?.instanceDir, isIsolationPending(name) else { return [start] }
        return [{
            // Looked up as the step runs, not in the listing, which may still say Running.
            SavedState.exists(instanceDir: dir) || !WatchEvent.lastStartFinishedBooting(instanceDir: dir)
                ? AsyncThrowingStream { $0.finish() } : client.edit(name, set: [Self.isolateExpression])
        }, start]
    }

    /// Why `name` can't be restarted, or nil: a restart would boot it with NIC 0 again.
    func restartBlocker(_ name: String) -> String? {
        isIsolationPending(name)
            ? String(localized: "隔離の準備中は再起動できません。停止して NIC 0 が外れてから、起動してください。") : nil
    }

    /// Whether changing `vmType` from `current` would leave HanaLima's driver with `usernet: false`
    /// in place or on its way. Lima's vz ignores it, so the VM would get NIC 0.
    func refusesLeavingDriver(_ name: String, vmType: String?, replacing current: String?, usernet: Bool?) -> Bool {
        instance(named: name)?.usesHanaLimaDriver == true && (usernet == false || isIsolationPending(name))
            && LimaInstance.leavesHanaLimaDriver(vmType, replacing: current)
    }
    static func isolatedDriverReason(pending: Bool) -> String {
        pending ? String(localized: "隔離の準備中は、仮想化方式を変更できません（VZ（Lima）では NIC 0 を外せません）。")
            : String(localized: "隔離した仮想マシンの仮想化方式は変更できません（VZ（Lima）では NIC 0 を外せません）。変更するには、先に NIC 0 を付けて保存してください。")
    }

    /// A hosted boot (installer or rescue) left running by a previous run of the app: the
    /// driver's process is still there, so show it as a session again rather than start another.
    func reattachHostedBoots() {
        for inst in instances where installSession?.name != inst.name && rescueSession?.name != inst.name {
            let dir = URL(filePath: inst.dir, directoryHint: .isDirectory)
            guard let hosted = HostedProcess.attach(instanceDir: dir) else { continue }
            let cpus = inst.cpus ?? 2, memory = UInt64(inst.memory ?? 4 << 30)
            if let pending = pendingInstall(inst.name), installSession == nil {
                installSession = InstallSession(name: inst.name, instanceDir: dir, iso: pending.isoURL, cpus: cpus, memoryBytes: memory, attached: hosted)
                operations[inst.name] = Operation(kind: .install)
                watchHosted(hosted, name: inst.name) { [weak self] in self?.installSessionChanged() }
            } else if rescueSession == nil {
                rescueSession = RescueSession(name: inst.name, instanceDir: dir, cpus: cpus, memoryBytes: memory, attached: hosted)
                operations[inst.name] = Operation(kind: .rescue)
                watchHosted(hosted, name: inst.name) { [weak self] in self?.rescueSessionChanged() }
            }
        }
    }
}
