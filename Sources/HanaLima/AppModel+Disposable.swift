import Foundation
import LimaKit

/// Disposable mode (docs/22 B, `Disposable`): HanaLima's driver boots the VM on clones of its
/// disk and deletes them at stop. What the app adds: who may turn it on, the stop confirmation,
/// and the operations that would write the base disk or keep a session (hibernate, rescue,
/// snapshot restore, moving the disk), which are refused while it is on.
extension AppModel {
    /// The setting as Lima reports it; it means something only on HanaLima's driver.
    func isDisposable(_ name: String) -> Bool {
        guard let instance = instance(named: name), instance.usesHanaLimaDriver else { return false }
        return instance.config?["vmOpts"]?["hanalima"]?["disposable"]?.boolValue == true
    }

    /// Why `name` can't be made disposable with `config` (the Settings form, unsaved), or nil.
    func disposableBlocker(_ name: String, config: InstanceConfig) -> String? {
        guard let instance = instance(named: name) else { return "" }
        if FaultDiskPolicy.disposable.refused(with: instance.faultDiskID) { return FaultDiskPolicy.disposable.reason }
        if instance.hasBoard { return BoardRefusal.disposable.reason }
        let dir = URL(filePath: instance.dir, directoryHint: .isDirectory)
        if !config.additionalDisks.isEmpty {
            return String(localized: "追加ディスクがある仮想マシンは使い捨てにできません。外してからオンにしてください。")
        }
        if case .local = diskPlacement(of: instance) {} else {
            return String(localized: "ディスクを外付けに移した仮想マシンは使い捨てにできません。内蔵ディスクに戻してからオンにしてください。")
        }
        if isHibernated(name) {
            return String(localized: "休止の状態が残っています。再開するか、保存した状態を捨ててからオンにしてください。")
        }
        let record = InstanceMetadata.load(instanceDir: dir)
        // The base is what the first boot (cloud-init, the isolation switch) left; without it every
        // boot would be a first one. The OS read at ready (docs/20) marks a boot that got there:
        // the EFI store alone is made before the guest even starts.
        if record?.pendingInstall != nil || record?.pendingIsolation == true || record?.lastObservedOS == nil
            || !FileManager.default.fileExists(atPath: dir.appending(path: "vz-efi").path) {
            return String(localized: "一度起動して、最初の起動の準備が終わってからオンにしてください。")
        }
        return nil
    }

    /// Asks before a stop or restart that throws a disposable VM's changes away. Returns true if
    /// it asked (the caller stops there).
    func askIfDisposable(_ name: String, restart: Bool) -> Bool {
        guard isDisposable(name), instance(named: name)?.isRunning == true else { return false }
        pendingDisposableStop = ConflictPrompt(
            name: name, restart: restart,
            message: String(localized: "使い捨ての仮想マシンです。止めると、この起動でゲストに加えた変更は消えます。残したいファイルは、先に Mac へ取り出してください。"))
        return true
    }

    func confirmDisposableStop(_ prompt: ConflictPrompt) {
        if prompt.restart { restart(prompt.name, discardConfirmed: true) } else { stop(prompt.name, discardConfirmed: true) }
    }
}
