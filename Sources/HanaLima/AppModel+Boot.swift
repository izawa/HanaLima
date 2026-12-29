import Foundation
import LimaKit

/// How a boot went, for a VM that is up. `limactl start` fails when it has waited long enough,
/// though the VM goes on booting, and when some check failed for good (`BootRecord`). Nothing is
/// kept but what Lima's log says now, so a VM that gets ready later needs no correction.
extension AppModel {
    /// Off the main actor: a boot that logs a lot is read through at every refresh until it is over.
    nonisolated static func readBoots(_ list: [LimaInstance]) async -> [String: BootRecord] {
        await Task.detached {
            Dictionary(uniqueKeysWithValues: list.filter(\.isRunning).compactMap { vm in
                BootRecord(instanceDir: vm.instanceDir).map { (vm.name, $0) }
            })
        }.value
    }

    /// How the boot of a running VM went, or nil if there is nothing to say about it.
    func bootIssue(_ name: String) -> BootRecord.Phase? {
        guard instance(named: name)?.isRunning == true, let phase = boots[name]?.phase else { return nil }
        switch phase {
        case .booting: return isReady(name) ? nil : phase
        case .degraded: return phase
        case .running: return nil
        }
    }

    /// Running, and Lima is still checking whether it is ready.
    func isBooting(_ name: String) -> Bool {
        if case .booting? = bootIssue(name) { true } else { false }
    }

    /// The issue for the VM's page, unless its notice was closed (only "some checks failed" can be).
    func bootNotice(_ name: String) -> BootRecord.Phase? {
        closedBootNotices[name] != nil && closedBootNotices[name] == boots[name]?.startedAt ? nil : bootIssue(name)
    }

    func closeBootNotice(_ name: String) {
        closedBootNotices[name] = boots[name]?.startedAt
    }

    /// Whether the VM is up all the same after `kind` ended with an error: its boot is the one
    /// `kind` began (a failed restart can leave the previous one running), and it is still going
    /// or some check failed. An error after a good boot (its Ansible step) is shown as an error,
    /// unless it is Lima's own wait that ended just before the VM got ready.
    func cameUp(after kind: Operation.Kind, on name: String, error: String) async -> Bool {
        guard [.start, .restart].contains(kind), let began = operations[name]?.startedAt,
              await refreshAndReadList()?.first(where: { $0.name == name })?.isRunning == true,
              let boot = boots[name], boot.startedAt >= began else { return false }
        return boot.phase != .running || error.contains("did not receive an event with the `running` status")
    }

    /// For a group run's row: the VM whose start "failed" is up. By what is true now, and for the
    /// VM the step was for, under whatever name it has.
    func bootSummary(of step: GroupPlan.Step) -> String? {
        switch metadata.first(where: { $0.value.id == step.id }).flatMap({ bootIssue($0.key) }) {
        case .booting: String(localized: "仮想マシンは動いていますが、準備完了をまだ確かめられません。")
        case .degraded: String(localized: "仮想マシンは起動しましたが、一部を確かめられませんでした。")
        case .running, nil: nil
        }
    }

    /// The same for an MCP client, with what to do next. Nothing from the log itself: reading that
    /// needs an approval for a user's VM, and job results are kept on disk (docs/14).
    func bootNoteForAgent(_ name: String) -> String? {
        switch bootIssue(name) {
        case .booting: "the VM is running and still booting; don't start it again: inspect it until ready, or read vm boot_logs"
        case .degraded: "the VM is running, but a boot check failed; see vm boot_logs"
        case .running, nil: nil
        }
    }
}
