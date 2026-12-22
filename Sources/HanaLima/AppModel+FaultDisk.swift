import AgentKit
import Darwin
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
        /// The record `fault` replays, as shown to the person.
        let replay: FaultCutStore.Loaded?
    }

    /// A scenario waiting for the person's confirmation: it cuts the power or adds bad sectors.
    /// The steps keep their entry IDs, so a resend adds nothing twice.
    struct FaultScenarioPrompt: Identifiable, Sendable {
        let id = UUID()
        let name: String
        let start: FaultScenarioStart
        let draft: FaultScenarioDraft
        /// The guest files as first looked at; looked at again before sending.
        /// Keyed by the path's UTF-8 bytes (`FaultScenarioDraft.filePaths`).
        let files: [Data: GuestFileExtents]
        let disk: BadSectorDisk?
        /// See `FaultArmPrompt.replay`.
        let replay: FaultCutStore.Loaded?

        var endsInPowerCut: Bool { draft.endsInPowerCut }
        /// Each bad-sector step's number, counting from 1, and its entry.
        var entries: [(step: Int, entry: BadSectorEntry)] {
            start.scenario.steps.enumerated().compactMap {
                if case .addBadSectors(let entry) = $1 { ($0 + 1, entry) } else { nil }
            }
        }
    }

    struct FaultScenarioProbe {
        let id = UUID()
        let name: String
        /// Started by a job (MCP), not from the draft in the 障害 tab.
        let forJob: Bool
        var cancel: (@MainActor () -> Void)? = nil
    }

    /// Whether a scenario can be started now: no look at guest files and no confirmation pending.
    var canStartFaultScenario: Bool { faultScenarioProbe == nil && pendingFaultScenario == nil }

    /// The fault disk's UUID in the VM's effective configuration, or nil. HanaLima's driver only.
    func faultDiskID(_ name: String) -> UUID? { instance(named: name)?.faultDiskID }

    struct DetachedFaultDisk: Identifiable {
        let id: UUID
        let bytes: Int64
        let badSectorEntries: Int?
    }

    /// Only offer files that neither configuration references.
    func detachedFaultDisks(_ vm: LimaInstance, raw: JSONValue) -> [DetachedFaultDisk] {
        guard vm.usesHanaLimaDriver, let effective = vm.config else { return [] }
        let referenced = FaultDiskImage.referencedIDs(raw: raw, effective: effective)
        return FaultDiskImage.list(instanceDir: vm.instanceDir).compactMap { disk in
            guard !referenced.contains(disk.id) else { return nil }
            let count = try? BadSectorStore.load(instanceDir: vm.instanceDir, id: disk.id,
                                                 capacitySectors: disk.capacitySectors).entries.count
            return DetachedFaultDisk(id: disk.id, bytes: disk.bytes, badSectorEntries: count)
        }
    }

    private func deleteFaultDiskFiles(instanceDir: URL, id: UUID) throws {
        let fd = try BadSectorStore.lockRawFile(instanceDir: instanceDir, id: id)
        defer { close(fd) }
        try FaultDiskImage.delete(instanceDir: instanceDir, id: id)
        try BadSectorStore.delete(instanceDir: instanceDir, id: id)
    }

    func diskErrorMessage(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == EWOULDBLOCK {
            return String(localized: "ほかのプロセスがこのディスクを使っています。")
        }
        if let failure = error as? BadSectorTable.Failure { return failure.description }
        if let failure = error as? FaultCutRecord.Failure { return failure.description }
        if let problem = error as? FaultReplayProblem { return problem.message }
        if let failure = error as? DriverControl.Failure {
            if failure.isRefusal, failure.description == "unknown request" { return Self.badSectorDriverRequired }
            return failure.description
        }
        return error.localizedDescription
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

    enum FaultDiskChange {
        case create(Int64), detach, attach(UUID), delete(UUID)
        /// A new disk with the bytes of a power cut's image, in place of the one attached.
        case createFromImage(UUID)
    }

    func createFaultDisk(_ name: String, bytes: Int64) { changeFaultDisk(name, .create(bytes)) }
    func createFaultDisk(_ name: String, from image: UUID) { changeFaultDisk(name, .createFromImage(image)) }
    func detachFaultDisk(_ name: String) { changeFaultDisk(name, .detach) }
    func attachFaultDisk(_ name: String, id: UUID) { changeFaultDisk(name, .attach(id)) }
    /// Deletes a detached raw file. The caller has confirmed.
    func deleteFaultDisk(_ name: String, id: UUID) { changeFaultDisk(name, .delete(id)) }

    private func changeFaultDisk(_ name: String, _ change: FaultDiskChange) {
        guard client != nil, faultDiskChangeBlocker(name) == nil else { return }
        // Immediate: the VM is marked busy before this returns.
        Task.immediate {
            do {
                try await changeFaultDiskNow(name, change)
            } catch {
                alert = AlertMessage(title: String(localized: "\(name) のディスクの変更を確認できませんでした"), message: error.localizedDescription)
            }
        }
    }

    /// The change itself, marking the VM busy meanwhile. Throws what to tell the person.
    func changeFaultDiskNow(_ name: String, _ change: FaultDiskChange) async throws {
        if let blocker = faultDiskChangeBlocker(name) { throw DiskChangeError(blocker) }
        guard let client, let vm = instance(named: name) else { throw DiskChangeError(String(localized: "limactl が見つかりません。")) }
        operations[name] = Operation(kind: .edit)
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
                try deleteFaultDiskFiles(instanceDir: dir, id: id)
                return
            case .create(let bytes):
                guard current.faultDiskID == nil else { return }
                created = try FaultDiskImage.create(instanceDir: dir, bytes: bytes)
                updated.faultDiskID = created
            case .createFromImage(let image):
                created = try FaultCutImage.createDisk(instanceDir: dir, from: image)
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
                // limactl can fail after it wrote lima.yaml: never delete a disk that is named there.
                if let created, let now = try? JSONValue.parseYAML(client.configYAML(of: current)),
                   !FaultDiskImage.referencedIDs(raw: now, effective: effective).contains(created) {
                    try deleteFaultDiskFiles(instanceDir: dir, id: created)
                }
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
            let message = diskErrorMessage(error)
            operations[name]?.error = message
            await refresh()
            throw DiskChangeError(message)
        }
    }

    private struct DiskChangeError: LocalizedError {
        let errorDescription: String?
        /// Why a guest file couldn't be used, when known (MCP words it in English).
        let file: GuestFileExtents.Failure?
        init(_ message: String, file: GuestFileExtents.Failure? = nil) { errorDescription = message; self.file = file }
    }

    /// A scenario step's guest file that can't be used.
    struct ScenarioFileError: LocalizedError {
        let step: Int
        let path: String
        let reason: GuestFileExtents.Failure?
        let errorDescription: String?
    }

    /// Starts or stops the 1-second `faultStatus` poll for the VM whose 障害 tab is shown.
    func watchFaultDisk(_ name: String?) {
        faultWatchTask?.cancel()
        faultWatchTask = nil
        badSectorDisk = nil
        badSectorLoadError = nil
        guard let name else { return }
        faultWatchTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                await self?.pollFaultDisk(name)
                if !Task.isCancelled { await self?.refreshBadSectors(name) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    @concurrent nonisolated static func sendFaultRequest(_ request: DriverControl.Request, to dir: URL) async throws -> DriverControl.Response {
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

    // MARK: - inspect

    /// The fault disks for MCP's `inspect`, asking the drivers of running VMs now: every VM with
    /// one, or of `names` those that exist (`diskID` nil and not attached: it has none).
    func faultInspections(_ names: [String], comparing records: [UUID] = []) async -> [FaultInspection] {
        let vms = names.isEmpty ? instances.filter { $0.faultDiskID != nil || faultDiskStates[$0.name]?.attached == true }
            : names.compactMap(instance(named:))
        return await withTaskGroup(of: (Int, FaultInspection).self) { group in
            for (index, vm) in vms.enumerated() {
                group.addTask { (index, await Self.faultInspection(vm, withEvents: !names.isEmpty, comparing: records)) }
            }
            var found: [(Int, FaultInspection)] = []
            for await one in group { found.append(one) }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    @concurrent private nonisolated static func faultInspection(_ vm: LimaInstance, withEvents: Bool, comparing records: [UUID]) async -> FaultInspection {
        let dir = vm.instanceDir
        var state = FaultInspection.State.noAnswer
        var table: BadSectorTable?
        if vm.status == .stopped {
            state = .stopped
        } else if !vm.usesHanaLimaDriver {
            state = .notAttached
        } else if vm.isRunning {
            do {
                let reply = try DriverControl.send(.init(op: .faultSectors), instanceDir: dir, timeout: 2)
                if let status = reply.faultStatus { state = .attached(status) }
                table = reply.badSectors
            } catch let failure as DriverControl.Failure where failure.isRefusal {
                state = .refused(failure.description, status: try? DriverControl.send(.init(op: .status), instanceDir: dir, timeout: 2), diskID: vm.faultDiskID)
            } catch {}
        }
        // The table in use names its disk; the settings may have moved on since this run started.
        let disk = (table?.diskID ?? vm.faultDiskID).flatMap { id in
            FaultDiskImage.list(instanceDir: dir).first { $0.id == id }
        }
        if state == .stopped || state == .notAttached, let disk {
            table = try? BadSectorStore.load(instanceDir: dir, id: disk.id, capacitySectors: disk.capacitySectors)
        }
        var events: [DiskFaultEvent]? = withEvents ? DiskFaultEvent.read(instanceDir: dir, limit: 100) : []
        if withEvents, events == [], DiskFaultEvent.hasLog(instanceDir: dir) { events = nil }
        var inspection = FaultInspection(name: vm.name, diskID: vm.faultDiskID, bytes: disk?.bytes, state: state, table: table, events: events)
        if withEvents { inspection.records = FaultCutStore.list(instanceDir: dir) }
        if records.count == 2 {
            inspection.comparison = Result {
                let (a, b) = (try FaultCutStore.load(instanceDir: dir, id: records[0]).record, try FaultCutStore.load(instanceDir: dir, id: records[1]).record)
                return .init(try a.compared(to: b), sameDisk: a.diskID == b.diskID)
            }
        }
        return inspection
    }

    // MARK: - Bad sectors

    static var badSectorDriverRequired: String {
        String(localized: "壊れたセクタを設定するには、この HanaLima から仮想マシンを再起動してください。")
    }

    /// A sheet or confirmation keeps the exact disk and revision the user saw.
    struct BadSectorDisk: Identifiable, Sendable {
        let id = UUID()
        let name: String
        let dir: URL
        let runID: String?
        let capacitySectors: UInt64
        let table: BadSectorTable

        func sameDisk(as other: BadSectorDisk) -> Bool {
            name == other.name && dir == other.dir && runID == other.runID && table.diskID == other.table.diskID
        }

        func matches(_ vm: LimaInstance, status: FaultDiskStatus?) -> Bool {
            guard vm.name == name, vm.instanceDir == dir else { return false }
            if let runID { return vm.isRunning && status?.runID == runID }
            return !vm.isRunning && vm.faultDiskID == table.diskID
        }
    }

    enum BadSectorChange {
        case add(BadSectorEntry), remove(UUID), removeAll
    }

    func badSectorState(_ name: String) -> BadSectorAccess.VMState {
        guard let vm = instance(named: name) else { return .unreachable }
        if isBusy(name) { return .busy }
        if vm.status == .stopped { return .stopped }
        guard vm.isRunning else { return .busy }
        guard let runtime = faultDiskStates[name], runtime.attached == true, !runtime.unreachable,
              let status = runtime.status, status.badSectors != nil else { return .unreachable }
        // A scenario's steps were checked against the table as it was; the driver refuses edits too.
        if status.phase == .cut || status.scenario.map({ $0.result == nil }) == true { return .busy }
        return isPaused(name) ? .paused : .running
    }

    private func sectorCapacity(_ dir: URL, id: UUID) throws -> UInt64 {
        guard let disk = FaultDiskImage.list(instanceDir: dir).first(where: { $0.id == id }),
              disk.bytes > 0, disk.bytes.isMultiple(of: Int64(FaultDiskRequest.sectorSize)) else {
            throw DiskChangeError(String(localized: "ディスクの容量を確認できませんでした。"))
        }
        return disk.capacitySectors
    }

    func loadBadSectors(_ vm: LimaInstance, runID: String?) async throws -> BadSectorDisk {
        let dir = vm.instanceDir
        let table: BadSectorTable
        let capacity: UInt64
        if let runID {
            let reply = try await Self.sendFaultRequest(.init(op: .faultSectors), to: dir)
            guard reply.faultStatus?.runID == runID, let current = reply.badSectors else {
                throw DiskChangeError(String(localized: "今はディスクの状態を読み取れません。"))
            }
            // The effective config may have been overridden since this boot.
            table = current
            capacity = try sectorCapacity(dir, id: table.diskID)
        } else {
            guard vm.status == .stopped, let id = vm.faultDiskID else {
                throw DiskChangeError(String(localized: "仮想マシンの状態が変わりました。設定を確認してください。"))
            }
            capacity = try sectorCapacity(dir, id: id)
            table = try BadSectorStore.load(instanceDir: dir, id: id, capacitySectors: capacity)
        }
        return BadSectorDisk(name: vm.name, dir: dir, runID: runID, capacitySectors: capacity, table: table)
    }

    /// Only the visible tab needs the full table. The sidebar polls the summary alone.
    private func refreshBadSectors(_ name: String) async {
        guard let vm = instance(named: name) else { return }
        let runtime = faultDiskStates[name]
        let status = runtime?.status
        if badSectorDisk?.matches(vm, status: status) == false {
            badSectorDisk = nil
            badSectorLoadError = nil
        }
        if vm.isRunning {
            guard runtime?.attached == true, runtime?.unreachable == false,
                  let summary = status?.badSectors,
                  badSectorLoadError != nil || summary.revision != badSectorDisk?.table.revision else { return }
        } else {
            guard vm.status == .stopped, vm.faultDiskID != nil,
                  badSectorDisk == nil || badSectorLoadError != nil else { return }
        }

        let previous = badSectorDisk?.id
        do {
            let disk = try await loadBadSectors(vm, runID: vm.isRunning ? status?.runID : nil)
            guard !Task.isCancelled, previous == badSectorDisk?.id, let current = instance(named: name),
                  disk.matches(current, status: faultDiskStates[name]?.status) else { return }
            badSectorDisk = disk
            badSectorLoadError = nil
        } catch {
            guard !Task.isCancelled, previous == badSectorDisk?.id else { return }
            badSectorLoadError = diskErrorMessage(error)
        }
    }

    func editBadSectors(_ disk: BadSectorDisk, _ change: BadSectorChange) {
        let name = disk.name
        guard let vm = instance(named: name), badSectorDisk?.sameDisk(as: disk) == true, badSectorLoadError == nil,
              canEditBadSectors(disk, change) else { return }
        // Immediate: the VM is marked busy before this returns.
        Task.immediate {
            do {
                _ = try await editBadSectorsNow(disk, change)
            } catch {
                let message = error is SectorTableChanged ? await reloadChangedSectors(vm, disk: disk) : diskErrorMessage(error)
                alert = AlertMessage(title: String(localized: "\(name) の壊れたセクタの変更を確認できませんでした"), message: message)
            }
            if disk.runID != nil { await pollFaultDisk(name) }
        }
    }

    private func canEditBadSectors(_ disk: BadSectorDisk, _ change: BadSectorChange) -> Bool {
        guard let vm = instance(named: disk.name), disk.matches(vm, status: faultDiskStates[disk.name]?.status) else { return false }
        let state = badSectorState(disk.name)
        if case .add = change { return BadSectorAccess.canAdd(state) }
        return BadSectorAccess.canRemove(state)
    }

    /// The edit itself, of the table and revision in `disk`, marking the VM busy meanwhile.
    /// Throws `SectorTableChanged` when the table has moved on.
    func editBadSectorsNow(_ disk: BadSectorDisk, _ change: BadSectorChange) async throws -> BadSectorTable {
        let name = disk.name
        guard canEditBadSectors(disk, change) else {
            throw DiskChangeError(String(localized: "仮想マシンの状態が変わりました。設定を確認してください。"))
        }
        operations[name] = Operation(kind: .edit)
        defer { operations[name]?.isRunning = false }
        let updated = try await applySectorEdit(disk, change)
        // Reopening the tab during client.list() can load the pre-edit table again.
        if let shown = badSectorDisk, shown.sameDisk(as: disk), shown.table.revision == disk.table.revision {
            badSectorDisk = BadSectorDisk(name: name, dir: disk.dir, runID: disk.runID,
                                          capacitySectors: disk.capacitySectors, table: updated)
            badSectorLoadError = nil
        }
        return updated
    }

    private func applySectorEdit(_ disk: BadSectorDisk, _ change: BadSectorChange) async throws -> BadSectorTable {
        guard let runID = disk.runID else { return try await editStoppedSectors(disk, change) }
        var add: BadSectorEntry?
        var remove: UUID?
        var removeAll: Bool?
        switch change {
        case .add(let entry): add = entry
        case .remove(let id): remove = id
        case .removeAll: removeAll = true
        }
        let edit = FaultSectorsEdit(runID: runID, requestID: UUID().uuidString, diskID: disk.table.diskID,
                                    expectedRevision: disk.table.revision, add: add, remove: remove, removeAll: removeAll)
        do {
            return try await sendSectorEdit(edit, to: disk.dir)
        } catch let failure as DriverControl.Failure where failure.isRefusal
            && failure.description.contains("the bad-sector table has changed") {
            throw SectorTableChanged()
        }
    }

    struct SectorTableChanged: Error {}

    private func editStoppedSectors(_ disk: BadSectorDisk, _ change: BadSectorChange) async throws -> BadSectorTable {
        let id = disk.table.diskID
        guard let client, let current = try await client.list().first(where: { $0.name == disk.name }),
              current.status == .stopped, current.instanceDir == disk.dir, current.faultDiskID == id else {
            throw DiskChangeError(String(localized: "仮想マシンの状態が変わりました。設定を確認してください。"))
        }
        let capacity = try sectorCapacity(disk.dir, id: id)
        return try BadSectorStore.edit(instanceDir: disk.dir, id: id, capacitySectors: capacity) { table in
            guard table.revision == disk.table.revision else { throw SectorTableChanged() }
            switch change {
            case .add(let entry): try table.add(entry, capacitySectors: capacity)
            case .remove(let id): try table.remove(id: id)
            case .removeAll: table.removeAll()
            }
        }
    }

    private func reloadChangedSectors(_ vm: LimaInstance, disk: BadSectorDisk) async -> String {
        do {
            let latest = try await loadBadSectors(vm, runID: disk.runID)
            if badSectorDisk?.id == disk.id {
                badSectorDisk = latest
                badSectorLoadError = nil
            }
            return String(localized: "表が変わったので読み直しました。もう一度操作してください。")
        } catch {
            if badSectorDisk?.id == disk.id { badSectorLoadError = diskErrorMessage(error) }
            return diskErrorMessage(error)
        }
    }

    private func sendSectorEdit(_ edit: FaultSectorsEdit, to dir: URL) async throws -> BadSectorTable {
        let request = DriverControl.Request(op: .faultEditSectors, faultEditSectors: edit)
        let response: DriverControl.Response
        do {
            response = try await Self.sendFaultRequest(request, to: dir)
        } catch let failure as DriverControl.Failure where failure.isRefusal {
            throw failure
        } catch {
            guard let status = try? await Self.sendFaultRequest(.init(op: .faultStatus), to: dir).faultStatus,
                  status.runID == edit.runID else { throw error }
            response = try await Self.sendFaultRequest(request, to: dir)
        }
        guard let table = response.badSectors, table.diskID == edit.diskID else {
            throw DiskChangeError(String(localized: "表を読めません"))
        }
        return table
    }

    // MARK: - Picking bad sectors from a guest file

    /// Why a guest file can't be looked at now, nil when it can.
    func guestFileBlocker(_ disk: BadSectorDisk) -> String? {
        guard disk.runID != nil else {
            return String(localized: "ゲストのファイルから選ぶには、仮想マシンを起動してください。")
        }
        guard badSectorState(disk.name) == .running, isReady(disk.name) else {
            return String(localized: "仮想マシンの準備ができてから選べます。")
        }
        // The same run of the same VM: a restart or a VM made again under the name is another guest.
        guard let vm = instance(named: disk.name), disk.matches(vm, status: faultDiskStates[disk.name]?.status) else {
            return String(localized: "仮想マシンが再起動したか、作り直されました。もう一度やり直してください。")
        }
        return Self.guestFileFaultBlocker(faultDiskStates[disk.name]?.status)
    }

    /// Looking at the file is I/O on the fault disk: it would advance a timed fault or hang.
    private static func guestFileFaultBlocker(_ status: FaultDiskStatus?) -> String? {
        guard status?.phase == .idle, status?.scenario.map({ $0.result != nil }) ?? true else {
            return String(localized: "時間の障害を予約しているか発動しているあいだは、ゲストのファイルから選べません。")
        }
        return nil
    }

    /// Where `path` lies on the fault disk, read in the guest as the login user.
    func probeGuestFile(_ disk: BadSectorDisk, path: String) async throws -> GuestFileExtents {
        if let blocker = guestFileBlocker(disk) { throw DiskChangeError(blocker) }
        guard let client else { throw DiskChangeError(String(localized: "limactl が見つかりません。")) }
        guard let script = GuestFileExtents.script(path: path, serial: FaultDiskRequest.serial(for: disk.table.diskID)) else {
            throw DiskChangeError(Self.message(.malformed))
        }
        let stream = client.runScript(in: disk.name, script: script, asRoot: false)
        let lines = try await withThrowingTaskGroup(of: [String]?.self) { group in
            group.addTask {
                var lines: [String] = []
                for try await line in stream {
                    guard case .stdout(let text) = line else { continue }
                    lines.append(text)
                    if lines.count > GuestFileExtents.maxLines { break }
                }
                return lines
            }
            group.addTask {
                try await Task.sleep(for: .seconds(10))
                return nil
            }
            let first = try await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let lines else { throw DiskChangeError(String(localized: "ゲストからの応答が 10 秒以内にありませんでした。")) }
        do {
            return try GuestFileExtents.parse(lines)
        } catch {
            throw DiskChangeError(Self.message(error), file: error)
        }
    }

    /// Looks at the file again and adds the entry only if the file and the picked sectors are
    /// unchanged (the guest may have rewritten or moved it since the sheet showed it).
    func addGuestFileSectors(_ disk: BadSectorDisk, kind: BadSectorEntry.Kind, path: String, seen: GuestFileExtents,
                             offset: UInt64, length: UInt64) async throws {
        let fresh = try await probeGuestFile(disk, path: path)
        let ranges = try Self.ranges(seen, offset: offset, length: length)
        guard fresh.sameFile(as: seen), (try? Self.ranges(fresh, offset: offset, length: length)) == ranges else {
            throw DiskChangeError(String(localized: "ファイルが変わりました。もう一度調べてください。"))
        }
        // The sheet may have been cancelled, or a timed fault armed, while the guest answered.
        try Task.checkCancellation()
        if let blocker = guestFileBlocker(disk) { throw DiskChangeError(blocker) }
        editBadSectors(disk, .add(BadSectorEntry(kind: kind, ranges: ranges,
                                                 label: Self.guestFileLabel(path, offset: offset, length: length, size: seen.size))))
    }

    /// The path, and the bytes when not the whole file, cut to the label limit.
    static func guestFileLabel(_ path: String, offset: UInt64, length: UInt64, size: UInt64) -> String {
        let whole = offset == 0 && length >= size
        let label = whole ? path
            : String(localized: "\(path)（\(Int(offset)) バイト目から \(Int(min(length, size - offset))) バイト）")
        var kept = ""
        for character in label {
            guard kept.utf8.count + character.utf8.count <= BadSectorEntry.maxLabelBytes else { break }
            kept.append(character)
        }
        return kept
    }

    static func ranges(_ file: GuestFileExtents, offset: UInt64, length: UInt64) throws -> [SectorRange] {
        do {
            return try file.ranges(offset: offset, length: length)
        } catch {
            throw DiskChangeError(message(error), file: error)
        }
    }

    static func message(_ failure: GuestFileExtents.Failure) -> String {
        switch failure {
        case .relativePath: String(localized: "パスは「/」で始めてください。")
        case .notFound: String(localized: "ファイルが見つかりません。")
        case .notRegular: String(localized: "ふつうのファイルではありません。")
        case .permission: String(localized: "ゲストのログインユーザーでは読めないファイルです。")
        case .noFaultDisk: String(localized: "ゲストに障害を入れられるディスクが見つかりません。")
        case .notOnFaultDisk: String(localized: "障害を入れられるディスクの上のファイルではありません。")
        case .unsupportedFilesystem(let type):
            String(localized: "ファイルシステム \(type) には対応していません。ext4 のファイルだけを選べます。")
        case .noFilefrag: String(localized: "ゲストに filefrag がありません（e2fsprogs に含まれます）。")
        case .malformed: String(localized: "ゲストからの出力を読み取れませんでした。")
        case .emptySelection: String(localized: "選んだ部分がファイルの範囲の外です。")
        case .notAllocated(.notPlaced?):
            String(localized: "選んだ部分の置き場所がまだ決まっていません。ゲストで sync を実行してから、もう一度調べてください。")
        case .notAllocated(.unwritten?): String(localized: "選んだ部分は確保されただけで、まだ書き込まれていません。")
        case .notAllocated(.notOwn?): String(localized: "選んだ部分は、共有・圧縮・暗号化・インラインのいずれかで、ファイルの中身がそのままセクタに入っていないため選べません。")
        case .notAllocated(nil): String(localized: "選んだ部分に、ディスクのセクタが割り当てられていない穴があります。")
        case .tooManyRanges: String(localized: "選んだ部分は断片が多すぎます。範囲を狭めてください。")
        }
    }

    private static func message(_ error: Error) -> String {
        (error as? GuestFileExtents.Failure).map(message) ?? error.localizedDescription
    }

    // MARK: - Timed faults

    /// Arms `fault`. A power cut is not sent: it is stored in `pendingFaultArm` for confirmation.
    /// `seen`: the record it replays, as the person looked at it.
    func armFault(_ name: String, _ fault: DiskFaultSpec, seen: FaultCutStore.Loaded? = nil) {
        guard let status = armableStatus(name), let vm = instance(named: name) else { return }
        guard fault.kind == .powerCut else {
            return confirmFaultArm(FaultArmPrompt(name: name, runID: status.runID, requestID: UUID().uuidString, fault: fault, replay: nil))
        }
        Task {
            do {
                let replay = try await checkPowerCut(fault, vm, status, seen: seen)
                guard armableStatus(name)?.runID == status.runID else { return }
                pendingFaultArm = FaultArmPrompt(name: name, runID: status.runID, requestID: UUID().uuidString, fault: fault, replay: replay)
            } catch {
                alert = AlertMessage(title: String(localized: "\(name) に障害を入れられません"), message: diskErrorMessage(error))
            }
        }
    }

    /// What the driver checks before arming, checked before the person is asked. Returns the record
    /// `fault` replays; its hash goes to the driver, so it replays what the person saw. `seen`: the
    /// record as the person has already seen it; another one now is refused.
    func checkPowerCut(_ fault: DiskFaultSpec?, _ vm: LimaInstance, _ status: FaultDiskStatus,
                       seen: FaultCutStore.Loaded? = nil) async throws -> FaultCutStore.Loaded? {
        guard let fault else { return nil }
        // Older drivers refuse the keys; say why before sending.
        guard !fault.liesOnFlush || status.lieOnFlushVersion != nil else { throw DiskChangeError(Self.noLieMessage) }
        guard fault.recordCut == true else { return nil }
        guard status.recordsCuts, let diskID = status.badSectors?.diskID else { throw DiskChangeError(Self.noRecordMessage) }
        let dir = vm.instanceDir, capacity = try sectorCapacity(dir, id: diskID)
        if fault.keepImage == true {
            do { try FaultCutImage.checkCloning(instanceDir: dir) } catch {
                throw DiskChangeError(String(localized: "仮想マシンのフォルダに、ディスクの複製を作れません（APFS のクローンが必要です）。「電源断直後のディスクを残す」をオフにしてください。"))
            }
        }
        try fault.checkBlocks(capacitySectors: capacity)
        guard let replay = fault.replayCut else { return nil }
        let source = try await Self.loadFaultCut(dir, replay.source)
        guard seen == nil || seen?.sha256 == source.sha256 else {
            throw DiskChangeError(String(localized: "再試験する記録が、確認したあとで変わりました。もう一度やり直してください。"))
        }
        try fault.checkReplay(source, diskID: diskID, capacitySectors: capacity)
        return source
    }

    static var noLieMessage: String {
        String(localized: "この仮想マシンを動かしているドライバーは、フラッシュに嘘をつく電源断に対応していません。この HanaLima から仮想マシンを起動し直してください。")
    }

    static var noRecordMessage: String {
        String(localized: "この仮想マシンを動かしているドライバーは、電源断の記録に対応していません。この HanaLima から仮想マシンを起動し直してください。")
    }

    func armableStatus(_ name: String) -> FaultDiskStatus? {
        // Not while its guest files are looked at: a held request would stall the look.
        guard !isPaused(name), !isBusy(name), faultScenarioProbe?.name != name, instance(named: name)?.isRunning == true,
              let state = faultDiskStates[name], state.attached == true, !state.unreachable,
              let status = state.status, status.phase == .idle, status.pending == 0,
              status.scenario?.result != nil || status.scenario == nil else { return nil }
        return status
    }

    func confirmFaultArm(_ prompt: FaultArmPrompt) {
        if pendingFaultArm?.id == prompt.id { pendingFaultArm = nil }
        let name = prompt.name
        guard armableStatus(name)?.runID == prompt.runID, let dir = instance(named: name)?.instanceDir else { return }
        let arm = FaultDiskArm(runID: prompt.runID, requestID: prompt.requestID, fault: prompt.fault, replaySHA256: prompt.replay?.sha256)
        Task {
            do {
                try await sendFaultArm(arm, to: name, dir: dir)
            } catch {
                alert = AlertMessage(title: String(localized: "\(name) の障害の予約を確認できませんでした"), message: "\(error)")
            }
            await pollFaultDisk(name)
        }
    }

    // MARK: - Scenarios (docs/27 chapter 11)

    /// Starts `draft`. One that cuts the power or adds bad sectors waits in `pendingFaultScenario`
    /// for confirmation; guest files are looked at first (docs/27 chapter 12), and again on confirming.
    func startFaultScenario(_ name: String, _ draft: FaultScenarioDraft) {
        guard canStartFaultScenario, let status = armableStatus(name), let vm = instance(named: name) else { return }
        runFaultScenarioProbe(name) { [self] in
            do {
                let prompt = try await prepareFaultScenario(vm, draft, status: status)
                if draft.addsBadSectors || draft.endsInPowerCut {
                    pendingFaultScenario = prompt
                } else {
                    startCheckedFaultScenario(prompt)
                }
            } catch where error is CancellationError || Task.isCancelled {
                // The person cancelled: a look cut short reports its own error.
            } catch {
                alert = AlertMessage(title: String(localized: "\(name) のシナリオを開始できません"), message: scenarioErrorMessage(error))
            }
        }
    }

    /// `draft` as it would be sent to the run `status` is of: its guest files looked at and its
    /// bad sectors checked against the table. Sends nothing. `approved`: the record to replay, if
    /// the person has already seen it.
    func prepareFaultScenario(_ vm: LimaInstance, _ draft: FaultScenarioDraft, status: FaultDiskStatus,
                              approved: FaultCutStore.Loaded? = nil) async throws -> FaultScenarioPrompt {
        let replay = try await checkPowerCut(draft.powerCut, vm, status, seen: approved)
        let disk = draft.addsBadSectors ? try await loadBadSectors(vm, runID: status.runID) : nil
        let files = try await probeScenarioFiles(draft, disk)
        let scenario = try resolve(draft, files)
        if let disk { try scenario.checkTable(disk.table, capacitySectors: disk.capacitySectors) }
        let start = FaultScenarioStart(runID: status.runID, requestID: UUID().uuidString, scenario: scenario,
                                       diskID: disk?.table.diskID, expectedRevision: disk?.table.revision,
                                       replaySHA256: replay?.sha256)
        _ = try DriverControl.encode(.init(op: .faultScenarioStart, faultScenario: start))
        try Task.checkCancellation()
        return FaultScenarioPrompt(name: vm.name, start: start, draft: draft, files: files, disk: disk, replay: replay)
    }

    /// The task clears its own mark only: after a cancel, a new look may already have started.
    private func runFaultScenarioProbe(_ name: String, forJob: Bool = false, _ body: @escaping @MainActor () async -> Void) {
        var probe = FaultScenarioProbe(name: name, forJob: forJob)
        let id = probe.id
        let task = Task {
            await body()
            if faultScenarioProbe?.id == id { faultScenarioProbe = nil }
        }
        probe.cancel = { task.cancel() }
        faultScenarioProbe = probe
    }

    /// The same look, waited for (MCP); nil when another one is running or waits for the person.
    /// The person can cancel it in the 障害 tab: `CancellationError`.
    func withFaultScenarioProbe<T: Sendable>(_ name: String, _ body: @escaping @MainActor () async throws -> T) async throws -> T? {
        guard canStartFaultScenario else { return nil }
        return try await withCheckedThrowingContinuation { done in
            runFaultScenarioProbe(name, forJob: true) {
                do {
                    let value = try await body()
                    try Task.checkCancellation()
                    done.resume(returning: value)
                } catch {
                    done.resume(throwing: Task.isCancelled ? CancellationError() : error)
                }
            }
        }
    }

    /// Also drops a confirmation waiting for the old text: it would add other sectors.
    func cancelFaultScenarioProbe(_ name: String) {
        if pendingFaultScenario?.name == name { pendingFaultScenario = nil }
        guard let probe = faultScenarioProbe, probe.name == name else { return }
        probe.cancel?()
        faultScenarioProbe = nil
    }

    func confirmFaultScenario(_ prompt: FaultScenarioPrompt) {
        if pendingFaultScenario?.id == prompt.id { pendingFaultScenario = nil }
        let name = prompt.name
        guard faultScenarioProbe == nil, instance(named: name) != nil else { return }
        guard !prompt.files.isEmpty else {
            startCheckedFaultScenario(prompt)
            return
        }
        runFaultScenarioProbe(name) { [self] in
            do {
                try await recheckScenarioFiles(prompt)
                startCheckedFaultScenario(prompt)
            } catch where error is CancellationError || Task.isCancelled {
                // The person cancelled: a look cut short reports its own error.
            } catch {
                alert = AlertMessage(title: String(localized: "\(name) のシナリオを開始できません"), message: scenarioErrorMessage(error))
            }
        }
    }

    /// The sectors the person agreed to, or nothing: a changed file is not followed.
    func recheckScenarioFiles(_ prompt: FaultScenarioPrompt) async throws {
        let fresh = try await probeScenarioFiles(prompt.draft, prompt.disk)
        let changed = prompt.files.contains { path, seen in fresh[path].map { !$0.sameFile(as: seen) } ?? true }
        guard !changed, try resolve(prompt.draft, fresh).steps.map(\.sectors) == prompt.start.scenario.steps.map(\.sectors) else {
            throw DiskChangeError(String(localized: "ファイルが変わりました。もう一度「開始」を押してください。"))
        }
        try Task.checkCancellation()
    }

    /// Each path once, in order.
    private func probeScenarioFiles(_ draft: FaultScenarioDraft, _ disk: BadSectorDisk?) async throws -> [Data: GuestFileExtents] {
        var files: [Data: GuestFileExtents] = [:]
        guard let disk else { return files }
        for (step, path) in draft.fileSteps {
            try Task.checkCancellation()
            // The driver's state now, from this request: another client may have armed a fault
            // since the last poll, and a poll's answer can be dropped for a later one.
            guard let status = try? await Self.sendFaultRequest(.init(op: .faultStatus), to: disk.dir).faultStatus else {
                throw DiskChangeError(String(localized: "今はディスクの状態を読み取れません。"))
            }
            guard status.runID == disk.runID else {
                throw DiskChangeError(String(localized: "仮想マシンが再起動したか、作り直されました。もう一度やり直してください。"))
            }
            if let blocker = Self.guestFileFaultBlocker(status) { throw DiskChangeError(blocker) }
            // The request above can't be cancelled: a cancel during it must not start a look.
            try Task.checkCancellation()
            do {
                files[Data(path.utf8)] = try await probeGuestFile(disk, path: path)
            } catch where !(error is CancellationError) && !Task.isCancelled {
                throw fileError(step: step, path: path, error)
            }
        }
        return files
    }

    private func fileError(step: Int, path: String, _ error: Error) -> ScenarioFileError {
        ScenarioFileError(step: step, path: path, reason: (error as? DiskChangeError)?.file,
                          errorDescription: FaultScenario.Problem.invalid(step: step, "\(path): \(scenarioErrorMessage(error))").message)
    }

    private func scenarioErrorMessage(_ error: Error) -> String {
        (error as? FaultScenario.Problem)?.message ?? diskErrorMessage(error)
    }

    private func resolve(_ draft: FaultScenarioDraft, _ files: [Data: GuestFileExtents]) throws -> FaultScenario {
        // `resolved` keeps only the text of an error and the step it was in.
        var failed: (path: String, error: Error)?
        do {
            return try draft.resolved { kind, selection in
                guard let file = files[Data(selection.path.utf8)] else { throw DiskChangeError(String(localized: "ファイルを調べられませんでした。")) }
                let length = selection.length ?? .max
                do {
                    return BadSectorEntry(kind: kind, ranges: try Self.ranges(file, offset: selection.offset, length: length),
                                          label: Self.guestFileLabel(selection.path, offset: selection.offset, length: length, size: file.size))
                } catch {
                    failed = (selection.path, error)
                    throw error
                }
            }
        } catch {
            if let failed, case .invalid(let step, _) = error { throw fileError(step: step, path: failed.path, failed.error) }
            throw error
        }
    }

    /// A task of its own: cancelling the look must not cut the send short.
    private func startCheckedFaultScenario(_ prompt: FaultScenarioPrompt) {
        let name = prompt.name
        // The driver can't see the app's operations (a file transfer started during the look).
        guard !isBusy(name) else {
            alert = AlertMessage(title: String(localized: "\(name) のシナリオを開始できません"),
                                 message: String(localized: "ほかの処理の最中です。"))
            return
        }
        guard let dir = instance(named: name)?.instanceDir else { return }
        Task {
            do {
                try await sendFaultScenario(prompt.start, to: dir)
            } catch {
                alert = AlertMessage(title: String(localized: "\(name) のシナリオの開始を確認できませんでした"),
                                     message: (error as? DiskChangeError)?.errorDescription ?? "\(error)")
            }
            await pollFaultDisk(name)
        }
    }

    /// The driver checks the run, the phase and the table again and gives its reason.
    func sendFaultScenario(_ start: FaultScenarioStart, to dir: URL) async throws {
        let request = DriverControl.Request(op: .faultScenarioStart, faultScenario: start)
        do {
            // The request ID makes a resend count once, so a lost reply can be retried.
            do {
                _ = try await Self.sendFaultRequest(request, to: dir)
            } catch let failure as DriverControl.Failure where failure.isRefusal {
                throw failure
            } catch {
                _ = try await Self.sendFaultRequest(request, to: dir)
            }
        } catch let failure as DriverControl.Failure where failure.isRefusal && failure.description == "unknown request" {
            // A driver started before scenarios, still running after the app was updated.
            throw DiskChangeError(String(localized: "シナリオには新しいドライバーが必要です。この HanaLima から仮想マシンを再起動してください。"))
        }
    }

    func cancelFaultScenario(_ name: String) {
        guard let vm = instance(named: name), vm.isRunning, let status = faultDiskStates[name]?.status,
              let scenario = status.scenario, scenario.result == nil else { return }
        let clear = FaultDiskClear(runID: status.runID, scenarioID: scenario.id)
        Task {
            do {
                _ = try await Self.sendFaultRequest(.init(op: .faultClear, faultClear: clear), to: vm.instanceDir)
            } catch {
                alert = AlertMessage(title: String(localized: "\(name) のシナリオの中止を確認できませんでした"), message: "\(error)")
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
            guard status.phase != .idle || armableStatus(name)?.runID == arm.runID else { throw error }
            // The same ID: a driver that got it the first time only repeats its answer.
            _ = try await Self.sendFaultRequest(request, to: dir)
        }
    }

    func clearFault(_ name: String) {
        // A held I/O can be blocking a running script or transfer. Never take its operation slot.
        guard let vm = instance(named: name), vm.isRunning, let state = faultDiskStates[name],
              state.attached == true, let status = state.status else { return }
        let clear = FaultDiskClear(runID: status.runID, armRequestID: status.armRequestID)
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

private extension FaultDiskImage.Entry {
    var capacitySectors: UInt64 { UInt64(bytes) / UInt64(FaultDiskRequest.sectorSize) }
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

private extension FaultScenario.Step {
    /// What a resend must keep: the sectors of a bad-sector step, ignoring the entry ID.
    var sectors: [SectorRange]? {
        if case .addBadSectors(let entry) = self { entry.ranges } else { nil }
    }
}
