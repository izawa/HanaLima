import AppKit
import LimaKit
import UniformTypeIdentifiers

/// The per-block records of power cuts (docs/28): files in the VM's folder, read and handled by
/// the app also while the VM is stopped.
extension AppModel {
    /// The newest first. Lists the folder; the records themselves aren't read.
    func faultCuts(_ name: String) -> [FaultCutStore.File] {
        _ = faultFilesChanged
        return instance(named: name).map { FaultCutStore.list(instanceDir: $0.instanceDir) } ?? []
    }

    /// Of the disk after power cuts, the newest first.
    func faultImages(_ name: String) -> [FaultCutImage.File] {
        _ = faultFilesChanged
        return instance(named: name).map { FaultCutImage.list(instanceDir: $0.instanceDir) } ?? []
    }

    /// The caller has confirmed.
    func deleteFaultImage(_ name: String, _ id: UUID) {
        guard let dir = instance(named: name)?.instanceDir else { return }
        defer { faultFilesChanged += 1 }
        do {
            try FaultCutImage.delete(instanceDir: dir, id: id)
        } catch {
            alert = AlertMessage(title: String(localized: "電源断直後のディスクを削除できませんでした"), message: diskErrorMessage(error))
        }
    }

    @concurrent nonisolated static func loadFaultCut(_ dir: URL, _ id: UUID) async throws -> FaultCutStore.Loaded {
        try FaultCutStore.load(instanceDir: dir, id: id)
    }

    /// Whether the event log names this file with this hash; an imported one has no event.
    @concurrent nonisolated static func faultCutInHistory(_ dir: URL, _ id: UUID, _ loaded: FaultCutStore.Loaded) async -> Bool {
        loaded.origin == .imported
            || DiskFaultEvent.read(instanceDir: dir, limit: .max).contains { $0.cutInfo?.recordID == id && $0.cutInfo?.sha256 == loaded.sha256 }
    }

    /// Why the record can't be replayed on `name` now, or nil.
    func faultReplayBlocker(_ name: String, _ id: UUID, _ loaded: FaultCutStore.Loaded) -> String? {
        guard let vm = instance(named: name), vm.isRunning else { return String(localized: "仮想マシンを起動すると、この記録で再試験できます。") }
        guard let status = armableStatus(name), let diskID = status.badSectors?.diskID,
              let bytes = FaultDiskImage.list(instanceDir: vm.instanceDir).first(where: { $0.id == diskID })?.bytes else {
            return String(localized: "今は障害を予約できません。")
        }
        guard status.recordsCuts else { return Self.noRecordMessage }
        do {
            try loaded.record.replay(as: id).checkReplay(loaded, diskID: diskID, capacitySectors: UInt64(bytes) / UInt64(FaultDiskRequest.sectorSize))
            return nil
        } catch { return diskErrorMessage(error) }
    }

    func exportFaultCut(_ name: String, _ id: UUID) {
        guard let dir = instance(named: name)?.instanceDir else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "power-cut-\(id.uuidString.lowercased().prefix(8)).json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try FaultCutStore.export(instanceDir: dir, id: id, to: url)
        } catch {
            alert = AlertMessage(title: String(localized: "電源断の詳細を書き出せませんでした"), message: diskErrorMessage(error))
        }
    }

    func importFaultCut(_ name: String) {
        guard let dir = instance(named: name)?.instanceDir else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        defer { faultFilesChanged += 1 }
        do {
            _ = try FaultCutStore.import(url, instanceDir: dir)
        } catch {
            alert = AlertMessage(title: String(localized: "電源断の詳細を取り込めませんでした"), message: diskErrorMessage(error))
        }
    }

    /// The caller has confirmed.
    func deleteFaultCut(_ name: String, _ id: UUID) {
        guard let dir = instance(named: name)?.instanceDir else { return }
        defer { faultFilesChanged += 1 }
        do {
            try FaultCutStore.delete(instanceDir: dir, id: id)
        } catch {
            alert = AlertMessage(title: String(localized: "電源断の詳細を削除できませんでした"), message: diskErrorMessage(error))
        }
    }
}

extension FaultReplayProblem {
    var message: String {
        switch self {
        case .calledOff: String(localized: "見送った電源断の記録では再試験できません。")
        case .amountUnknown: String(localized: "書き戻しに失敗し、残った量が分からない記録では再試験できません。")
        case .empty: String(localized: "候補のない記録では再試験できません。")
        case .otherTrigger: String(localized: "発動の条件が記録と違います。")
        case .otherFlush: String(localized: "フラッシュの扱いが記録と違います。")
        case .otherCapacity: String(localized: "ディスクの容量が記録と違います。")
        case .otherDisk: String(localized: "別のディスクの記録です。使うには、書き出してから取り込んでください。")
        }
    }
}
