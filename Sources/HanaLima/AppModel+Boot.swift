import Foundation
import LimaKit

/// How a boot went, for a VM that is up. `limactl start` fails when it has waited long enough,
/// though the VM goes on booting, and when some check failed for good (`BootRecord`). Nothing is
/// kept but what Lima's log says now, so a VM that gets ready later needs no correction.
extension AppModel {
    /// Off the main actor: a boot that logs a lot is read through at every refresh until it is over.
    nonisolated static func readBoots(_ list: [LimaInstance], last: [String: BootRecord]) async -> [String: BootRecord] {
        await Task.detached {
            Dictionary(uniqueKeysWithValues: list.filter(\.isRunning).compactMap { vm in
                BootRecord(instanceDir: vm.instanceDir, last: last[vm.name]).map { (vm.name, $0) }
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
              let boot = boots[name], boot.startedAt >= began, bootTrouble(name) != .died else { return false }
        return boot.phase != .running || error.contains("did not receive an event with the `running` status")
    }

    /// For a group run's row: the VM whose start "failed" is up. By what is true now, and for the
    /// VM the step was for, under whatever name it has.
    func bootSummary(of step: GroupPlan.Step) -> String? {
        guard let name = metadata.first(where: { $0.value.id == step.id })?.key else { return nil }
        // Why it failed follows, and its page has the button.
        if bootTrouble(name) == .died { return String(localized: "起動の途中で仮想マシンが止まりました。") }
        return switch bootIssue(name) {
        case .booting: String(localized: "仮想マシンは動いていますが、準備完了をまだ確かめられません。")
        case .degraded: String(localized: "仮想マシンは起動しましたが、一部を確かめられませんでした。")
        case .running, nil: nil
        }
    }

    /// The same for an MCP client, with what to do next. Nothing from the log itself: reading that
    /// needs an approval for a user's VM, and job results are kept on disk (docs/14).
    func bootNoteForAgent(_ name: String) -> String? {
        if let op = operations[name], !op.isRunning, op.guestStopped, op.error != nil {
            return "the VM stopped while booting; " + (isLeftToBuild(name) ? "run the build again" : "it can be started again")
        }
        let trouble = bootTrouble(name)
        if trouble != nil, isLeftToBuild(name) {
            return (trouble == .died ? "the VM died while booting" : "the boot seems stuck (one CPU spins, no disk reads)")
                + "; ask the user to stop it with the notice on its page in HanaLima, then run the build again"
        }
        switch trouble {
        case .died: return "the VM died while booting, though Lima still lists it as running; a normal stop doesn't work: ask the user to use the notice on its page in HanaLima"
        case .stalled: return "the boot seems stuck (one CPU spins, no disk reads); ask the user to look at the VM's page in HanaLima, where it can be started over"
        case nil: break
        }
        return switch bootIssue(name) {
        case .booting: "the VM is running and still booting; don't start it again: inspect it until ready, or read vm boot_logs"
        case .degraded: "the VM is running, but a boot check failed; see vm boot_logs"
        case .running, nil: nil
        }
    }
}

/// One boot's readings (`stallWatches`).
struct BootWatch {
    let startedAt: Date
    /// Resumed from a saved state: its CPUs' times say nothing about how far it got.
    let resumed: Bool
    var stall: StallWatch
}

/// Asks before a VM that seems stuck, but runs, is force-stopped.
struct BootEndPrompt: Identifiable {
    let id = UUID()
    let name: String
    let boot: Date
    let startAgain: Bool
    let message: String
}

/// A boot that died or seems stuck: Lima waits up to 10 minutes and says nothing, so the VM's page
/// does, with a way to start over (docs/04). Never by itself.
extension AppModel {
    enum BootVitals: Sendable {
        case died
        case sample(StallWatch.Sample?)
    }

    /// The boots known to have died: their log needn't be read again.
    var deadBoots: [String: Date] {
        stallWatches.mapValues(\.startedAt).filter { bootTroubles[$0.key] == .died }
    }

    /// Of the Linux VMs still booting on VZ.
    nonisolated static func readVitals(_ list: [LimaInstance], boots: [String: BootRecord],
                                       dead: [String: Date]) async -> [String: BootVitals] {
        let booting = list.filter { vm in
            guard vm.isRunning, vm.usesVirtualization, (vm.config?["os"]?.stringValue ?? "Linux") == "Linux",
                  case .booting? = boots[vm.name]?.phase else { return false }
            return true
        }
        guard !booting.isEmpty else { return [:] }
        return await Task.detached {
            Dictionary(uniqueKeysWithValues: booting.map { vm in
                (vm.name, !vm.usesHanaLimaDriver && (dead[vm.name].map { $0 == boots[vm.name]?.startedAt } == true
                                                    || BootTrouble.vzDied(instanceDir: vm.instanceDir))
                    ? .died : .sample(StallWatch.Sample(instanceDir: vm.instanceDir)))
            })
        }.value
    }

    func updateBootTroubles(_ vitals: [String: BootVitals], of list: [LimaInstance]) {
        var troubles: [String: BootTrouble] = [:]
        var watches: [String: BootWatch] = [:]
        for (name, now) in vitals {
            guard let boot = boots[name] else { continue }
            var watch = stallWatches[name].flatMap { $0.startedAt == boot.startedAt ? $0 : nil }
                ?? BootWatch(startedAt: boot.startedAt, resumed: isHibernated(name),
                             stall: StallWatch(tellsBootMenu: list.first { $0.name == name }?.usesHanaLimaDriver == true, clockDivisor: clock(name).divisor))
            switch now {
            case .died: troubles[name] = .died
            case .sample(let sample):
                watch.stall.add(isPaused(name) ? nil : sample, at: .now)
                if watch.stall.isStalled, !watch.resumed { troubles[name] = .stalled }
            }
            watches[name] = watch
        }
        stallWatches = watches
        if troubles != bootTroubles { bootTroubles = troubles }
    }

    /// What is wrong with a boot that isn't over, unless it is being ended already.
    func bootTrouble(_ name: String) -> BootTrouble? {
        isBooting(name) && !bootEndRequests.contains(name) && canEndBoot(name) ? bootTroubles[name] : nil
    }

    /// Whether only an MCP build may start `name`: it is doing so, or left it with NIC 0, which
    /// the build is to remove after the first boot.
    func isLeftToBuild(_ name: String) -> Bool {
        guard let id = metadata[name]?.id else { return false }
        if agentBuildBoots.contains(id) { return true }
        guard let made = agentHost.agentState.ownedVMs[id] else { return false }
        return made.reach?.usernet == false && made.bootstrapped != true && instance(named: name)?.usesUsernet == true
    }

    /// Only a start may be waiting for it: nothing else is to be cut short.
    private func canEndBoot(_ name: String) -> Bool {
        guard let op = operations[name], op.isRunning else { return true }
        return [.start, .restart].contains(op.kind)
    }

    /// Ends the boot, by force: Lima doesn't hear a normal stop before SSH is up. Asks first if
    /// the VM may still be running.
    func endBoot(_ name: String, startAgain: Bool) {
        guard let trouble = bootTrouble(name), let boot = boots[name]?.startedAt else { return }
        guard trouble == .stalled else {
            Task { await endBootNow(name, boot: boot, startAgain: startAgain) }
            return
        }
        var message = String(localized: "起動が続いている場合は、強制停止すると、保存していない変更が失われたり、ディスク上のファイルが壊れたりすることがあります。")
        if isDisposable(name) { message += "\n" + String(localized: "使い捨ての仮想マシンなので、この起動でゲストに加えた変更は消えます。") }
        pendingBootEnd = BootEndPrompt(name: name, boot: boot, startAgain: startAgain, message: message)
    }

    func confirmBootEnd(_ prompt: BootEndPrompt) {
        Task { await endBootNow(prompt.name, boot: prompt.boot, startAgain: prompt.startAgain) }
    }

    private func endBootNow(_ name: String, boot: Date, startAgain: Bool) async {
        guard let client, bootEndRequests.insert(name).inserted else { return }
        defer { bootEndRequests.remove(name) }
        // It may have got on, or be another VM, by the time the question was answered.
        let id = metadata[name]?.id
        guard await refreshAndReadList() != nil, let id, holds(name, id), boots[name]?.startedAt == boot, isBooting(name), bootTroubles[name] != nil, canEndBoot(name) else {
            // A start that has just failed by itself has said why.
            if alert == nil { alert = AlertMessage(title: String(localized: "「\(name)」を止めませんでした"),
                                 message: String(localized: "起動が進んだか、状態を確かめられませんでした。")) }
            return
        }
        endingBoots.insert(name)
        let failure = await forceStop(name, boot: boot, client: client)
        endingBoots.remove(name)
        // launchd starts a VM it had started (at login) again by itself.
        if startAgain, let now = boots[name]?.startedAt, now != boot, instance(named: name)?.isRunning == true { return }
        if let failure {
            alert = AlertMessage(title: String(localized: "「\(name)」を停止できませんでした"), message: failure)
        } else if startAgain, holds(name, id) {
            // Through the usual checks. An install still pending was past them: this was Lima's own start.
            start(name, allowPending: pendingInstall(name) != nil)
        }
    }

    /// Force-stops `name`, also while `limactl start` waits for it, and waits until that has ended.
    private func forceStop(_ name: String, boot: Date, client: LimaClient) async -> String? {
        if !isBusy(name) {
            if let error = await perform(.stop, on: name, client.stop(name, force: true)) { return error }
        } else {
            do {
                for try await entry in client.stop(name, force: true) { appendLog(entry, to: name) }
            } catch { return error.localizedDescription }
        }
        for _ in 0..<30 {
            let now = await refreshAndReadList()?.first { $0.name == name }
            if now?.status == .stopped, !isBusy(name) { return nil }
            if now?.isRunning == true, let new = boots[name]?.startedAt, new != boot { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return String(localized: "停止したことを確かめられなかったので、起動し直していません。")
    }
}
