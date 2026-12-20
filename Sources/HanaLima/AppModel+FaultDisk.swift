import Foundation
import LimaKit

/// The fault-injecting disk (docs/27): the app side. The settings tab creates, detaches,
/// re-attaches and deletes the raw file; the 障害 tab arms and clears faults through the driver's
/// control socket.
extension AppModel {
    /// What the app knows about one VM's fault disk right now (`faultDiskStates[name]`).
    struct FaultDiskRuntime: Equatable, Sendable {
        /// The driver's `status.faultDisk`: true attached this boot, false not, nil an old driver.
        var attached: Bool?
        /// The last `faultStatus`, nil before the first answer.
        var status: FaultDiskStatus?
        /// The last poll got no answer (the driver is busy or gone); `status` is then stale.
        var unreachable = false
    }

    /// A power cut waiting for the person's confirmation (the 障害 tab shows a dialog).
    struct FaultArmPrompt: Identifiable, Sendable {
        let id = UUID()
        let name: String
        let runID: String
        let requestID: String
        let fault: DiskFaultSpec
    }

    /// The fault disk's UUID in the VM's effective configuration, or nil. HanaLima's driver only.
    func faultDiskID(_ name: String) -> UUID? { instance(named: name)?.faultDiskID }

    /// Only offer files that neither configuration references.
    func detachedFaultDisks(_ vm: LimaInstance, raw: JSONValue) -> [FaultDiskImage.Entry] {
        guard vm.usesHanaLimaDriver, let effective = vm.config else { return [] }
        let referenced = FaultDiskImage.referencedIDs(raw: raw, effective: effective)
        return FaultDiskImage.list(instanceDir: vm.instanceDir).filter { !referenced.contains($0.id) }
    }

    /// Why the settings section can't change the fault disk now, or nil.
    func faultDiskChangeBlocker(_ name: String) -> String? {
        guard #available(macOS 27, *) else { return String(localized: "障害を入れられるディスクには macOS 27 以降が必要です。") }
        guard let vm = instance(named: name), vm.usesHanaLimaDriver else {
            return String(localized: "障害を入れられるディスクを使うには、HanaLima のドライバーを選んでください。")
        }
        if isBusy(name) { return String(localized: "処理中はディスクを変更できません。") }
        if isHibernated(name) { return String(localized: "休止中はディスクを変更できません。再開してから停止するか、保存した状態を捨ててください。") }
        if vm.status != .stopped { return String(localized: "仮想マシンを停止するとディスクを変更できます。") }
        if isDisposable(name) { return String(localized: "使い捨てモードをオフにすると、障害を入れられるディスクを使えます。") }
        return nil
    }

    private enum FaultDiskChange {
        case create(Int64), detach, attach(UUID), delete(UUID)
    }

    func createFaultDisk(_ name: String, bytes: Int64) { changeFaultDisk(name, .create(bytes)) }
    func detachFaultDisk(_ name: String) { changeFaultDisk(name, .detach) }
    func attachFaultDisk(_ name: String, id: UUID) { changeFaultDisk(name, .attach(id)) }
    /// Deletes a detached raw file. The caller has confirmed.
    func deleteFaultDisk(_ name: String, id: UUID) { changeFaultDisk(name, .delete(id)) }

    private func changeFaultDisk(_ name: String, _ change: FaultDiskChange) {
        guard let client, let vm = instance(named: name), faultDiskChangeBlocker(name) == nil else { return }
        operations[name] = Operation(kind: .edit)
        Task {
            defer { operations[name]?.isRunning = false }
            do {
                // Check again before touching files, especially after a delete confirmation.
                guard let current = try await client.list().first(where: { $0.name == name }),
                      current.dir == vm.dir, current.usesHanaLimaDriver, current.status == .stopped,
                      let effective = current.config, current.faultDiskID == vm.faultDiskID, !isHibernated(name) else {
                    throw DiskChangeError(String(localized: "仮想マシンの状態が変わりました。設定を確認してください。"))
                }
                let raw = try JSONValue.parseYAML(client.configYAML(of: current))
                let original = InstanceConfig(raw: raw, effective: effective)
                guard original.disposable != true else { throw DiskChangeError(FaultDiskPolicy.disposable.reason) }
                let dir = current.instanceDir
                var updated = original
                var created: UUID?
                switch change {
                case .delete(let id):
                    guard !FaultDiskImage.referencedIDs(raw: raw, effective: effective).contains(id) else {
                        throw DiskChangeError(String(localized: "仮想マシンの状態が変わりました。設定を確認してください。"))
                    }
                    try FaultDiskImage.delete(instanceDir: dir, id: id)
                    return
                case .create(let bytes):
                    guard current.faultDiskID == nil else { return }
                    created = try FaultDiskImage.create(instanceDir: dir, bytes: bytes)
                    updated.faultDiskID = created
                case .detach:
                    guard current.faultDiskID != nil else { return }
                    updated.faultDiskID = nil
                case .attach(let id):
                    guard current.faultDiskID == nil else { return }
                    guard let entry = FaultDiskImage.list(instanceDir: dir).first(where: { $0.id == id }),
                          entry.bytes > 0, entry.bytes.isMultiple(of: Int64(FaultDiskRequest.sectorSize)) else {
                        throw DiskChangeError(String(localized: "ファイルを確認してください。空のファイルや、容量が 512 バイトの倍数でないファイルは使えません。"))
                    }
                    updated.faultDiskID = id
                }
                do {
                    for try await entry in client.edit(name, set: updated.setExpressions(comparedTo: original)) {
                        appendLog(entry, to: name)
                    }
                } catch {
                    if let created { try FaultDiskImage.delete(instanceDir: dir, id: created) }
                    throw error
                }
                // After a successful edit, lima.yaml can reference the new disk even under an override.
                guard let actual = await refreshAndReadList()?.first(where: { $0.name == name }),
                      actual.dir == current.dir, actual.usesHanaLimaDriver, let config = actual.config else {
                    throw DiskChangeError(String(localized: "変更後の設定を確認できませんでした。ディスクのファイルは残しました。再読み込みして設定を確認してください。"))
                }
                let value = config["vmOpts"]?["hanalima"]?["faultDisk"]
                guard actual.faultDiskID == updated.faultDiskID, updated.faultDiskID != nil || value == nil else {
                    throw DiskChangeError(String(localized: "ディスクの変更が反映されませんでした。Lima の _config/override.yaml を確認してください。"))
                }
            } catch {
                operations[name]?.error = error.localizedDescription
                alert = AlertMessage(title: String(localized: "\(name) のディスクの変更を確認できませんでした"), message: error.localizedDescription)
                await refresh()
            }
        }
    }

    private struct DiskChangeError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// Starts or stops the 1-second `faultStatus` poll for the VM whose 障害 tab is shown.
    func watchFaultDisk(_ name: String?) {
        faultWatchTask?.cancel()
        faultWatchTask = nil
        guard let name else { return }
        faultWatchTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                await self?.pollFaultDisk(name)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    @concurrent private nonisolated static func sendFaultRequest(_ request: DriverControl.Request, to dir: URL) async throws -> DriverControl.Response {
        try DriverControl.send(request, instanceDir: dir, timeout: 2)
    }

    /// The tab and list can poll together; a slow answer cannot overwrite a later one.
    func pollFaultDisk(_ name: String) async {
        guard let vm = instance(named: name), vm.isRunning, faultDiskStates[name]?.attached == true else { return }
        let token = UUID()
        faultPollIDs[name] = token
        let status = try? await Self.sendFaultRequest(.init(op: .faultStatus), to: vm.instanceDir).faultStatus
        guard faultPollIDs[name] == token, !Task.isCancelled, var state = faultDiskStates[name] else { return }
        if let status { state.status = status }
        state.unreachable = status == nil
        if state != faultDiskStates[name] { faultDiskStates[name] = state }
    }

    /// Arms `fault`. A power cut is not sent: it is stored in `pendingFaultArm` for confirmation.
    func armFault(_ name: String, _ fault: DiskFaultSpec) {
        guard let status = armableStatus(name) else { return }
        let prompt = FaultArmPrompt(name: name, runID: status.runID, requestID: UUID().uuidString, fault: fault)
        if fault.kind == .powerCut {
            pendingFaultArm = prompt
        } else {
            confirmFaultArm(prompt)
        }
    }

    func armableStatus(_ name: String) -> FaultDiskStatus? {
        guard !isPaused(name), !isBusy(name), instance(named: name)?.isRunning == true,
              let state = faultDiskStates[name], state.attached == true, !state.unreachable,
              let status = state.status, status.phase == .idle else { return nil }
        return status
    }

    func confirmFaultArm(_ prompt: FaultArmPrompt) {
        if pendingFaultArm?.id == prompt.id { pendingFaultArm = nil }
        let name = prompt.name
        guard armableStatus(name)?.runID == prompt.runID, let dir = instance(named: name)?.instanceDir else { return }
        let arm = FaultDiskArm(runID: prompt.runID, requestID: prompt.requestID, fault: prompt.fault)
        Task {
            do {
                try await sendFaultArm(arm, to: name, dir: dir)
            } catch {
                alert = AlertMessage(title: String(localized: "\(name) の障害の予約を確認できませんでした"), message: "\(error)")
            }
            await pollFaultDisk(name)
        }
    }

    private func sendFaultArm(_ arm: FaultDiskArm, to name: String, dir: URL) async throws {
        let request = DriverControl.Request(op: .faultArm, faultArm: arm)
        do {
            _ = try await Self.sendFaultRequest(request, to: dir)
        } catch let failure as DriverControl.Failure where failure.isRefusal {
            throw failure
        } catch {
            // A lost reply may mean the fault has already fired. Never retry on a different boot.
            guard let status = try? await Self.sendFaultRequest(.init(op: .faultStatus), to: dir).faultStatus,
                  status.runID == arm.runID else { throw error }
            if status.phase != .idle {
                guard status.fault == (try? arm.fault.validated()) else { throw error }
                return
            }
            guard armableStatus(name)?.runID == arm.runID else { throw error }
            _ = try await Self.sendFaultRequest(request, to: dir)
        }
    }

    func clearFault(_ name: String) {
        // A held I/O can be blocking a running script or transfer. Never take its operation slot.
        guard let vm = instance(named: name), vm.isRunning, let state = faultDiskStates[name],
              state.attached == true, let status = state.status else { return }
        let clear = FaultDiskClear(runID: status.runID)
        Task {
            do {
                // A repeated clear could cancel a different fault on the same boot.
                _ = try await Self.sendFaultRequest(.init(op: .faultClear, faultClear: clear), to: vm.instanceDir)
            } catch {
                alert = AlertMessage(title: String(localized: "\(name) の障害の解除を確認できませんでした"), message: "\(error)")
            }
            await pollFaultDisk(name)
        }
    }

    /// The newest events first, at most `limit`.
    func faultEvents(_ name: String, limit: Int = 50) -> [DiskFaultEvent] {
        guard let dir = instance(named: name)?.instanceDir else { return [] }
        return DiskFaultEvent.read(instanceDir: dir, limit: limit)
    }
}

extension FaultDiskPolicy {
    var reason: String {
        switch self {
        case .hibernate: String(localized: "障害を入れられるディスクを付けた仮想マシンは休止できません。")
        case .snapshotCreate, .snapshotApply, .copyFromSnapshot:
            String(localized: "障害を入れられるディスクはスナップショットに含まれません。作成、復元、スナップショットからの複製をするには、このディスクを外してください。")
        case .snapshotDelete: ""
        case .export: String(localized: "障害を入れられるディスクを外すと、仮想マシンを書き出せます。")
        case .disposable: String(localized: "障害を入れられるディスクには変更が残るため、使い捨てモードと併用できません。")
        case .switchDriver: String(localized: "仮想化方式を変更するには、障害を入れられるディスクを外してください。")
        }
    }
}
