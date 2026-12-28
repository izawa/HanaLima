import AppKit
import LimaKit
import UniformTypeIdentifiers

/// Exporting a stopped VM to a file and importing one as a new VM (`VMArchive`).
extension AppModel {
    /// Why `name` can't be exported now (the person's words), or nil.
    func exportBlocker(_ name: String) -> String? {
        guard let inst = instance(named: name) else { return "" }
        switch VMArchive.exportProblem(inst) {
        case .unsupportedType: return String(localized: "書き出せるのは、HanaLima のドライバーか Lima の vz で動く仮想マシンだけです。")
        case .unsupportedArch, .unsupportedOS: return String(localized: "書き出せるのは、Apple シリコン用の Linux のゲストだけです。")
        case .faultDisk: return FaultDiskPolicy.export.reason
        case .board: return BoardRefusal.export.reason
        case .additionalDisks: return String(localized: "追加ディスクをつないだ仮想マシンは書き出せません。追加ディスクを外すと書き出せます。")
        default: break
        }
        if inst.isRunning { return String(localized: "停止すると書き出せます。") }
        if inst.status != .stopped { return String(localized: "停止している仮想マシンだけを書き出せます。") }
        if isBusy(name) { return String(localized: "処理中は書き出せません。") }
        if pendingInstall(name) != nil { return String(localized: "OS のインストールが終わると書き出せます。") }
        if metadata[name]?.pendingIsolation == true { return String(localized: "一度起動して停止し、最初の準備が済むと書き出せます。") }
        if isHibernated(name) { return String(localized: "休止中は書き出せません。起動して再開してから停止するか、保存した状態を捨ててください。") }
        if sharedDiskOwners[name] != nil { return String(localized: "ほかの仮想マシンとディスクを共有しているあいだは書き出せません。") }
        if case .unrecognized = diskPlacement(of: inst) { return Self.unrecognizedDiskText }
        if case .missing = diskPlacement(of: inst) { return String(localized: "ディスクのある外付けドライブを接続すると書き出せます。") }
        return nil
    }

    /// What `name`'s file would say as the VM is now. Throws why it can't be exported.
    /// `busy`: the export itself asks, with the VM already marked busy.
    func exportManifest(_ name: String, busy: Bool = false) async throws -> VMArchive.Manifest {
        guard busy || exportBlocker(name) == nil, let inst = instance(named: name), let client else { throw VMArchive.Problem.diskMissing }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let producer = VMArchive.Manifest.Producer(
            hanalima: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            lima: (try? await client.version()) ?? "",
            macOS: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
        return try VMArchive.manifest(for: inst, record: metadata[name], producer: producer,
                                      snapshots: DiskSnapshot.list(instanceDir: inst.instanceDir).count)
    }

    /// Asks where to save, then writes `name` there. The VM is busy meanwhile.
    func chooseExportDestination(for name: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(name).\(VMArchive.fileExtension)"
        panel.allowedContentTypes = [Self.archiveType]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        export(name, to: url)
    }

    static var archiveType: UTType { UTType(filenameExtension: VMArchive.fileExtension) ?? .data }

    func export(_ name: String, to destination: URL) {
        guard exportBlocker(name) == nil, let inst = instance(named: name) else { return }
        let dir = inst.instanceDir
        let chosen = VMArchive.Place(destination)  // what the save panel asked about
        operations[name] = Operation(kind: .export)
        diskMoveTasks[name] = Task {
            do {
                // As the VM is now, not as it was when the sheet opened.
                let manifest = try await exportManifest(name, busy: true)
                try await VMArchive.export(instanceDir: dir, manifest: manifest, to: destination, chosen: chosen) { written in
                    let text = String(localized: "\(Formatting.fileSize(written)) を書き出しました")
                    Task { @MainActor in self.operations[name]?.log = [LogEntry(level: .info, message: text)] }
                }
                operations[name] = nil
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch is CancellationError {
                operations[name] = nil
            } catch {
                operations[name] = nil
                alert = AlertMessage(title: String(localized: "\(name) の書き出しに失敗しました"), message: Self.archiveText(error))
            }
            diskMoveTasks[name] = nil
        }
    }

    /// Asks for a file, reads what it says, and opens the import sheet.
    func chooseImportFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.archiveType]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                importRequest = ImportRequest(archive: url, manifest: try await VMArchive.readManifest(archive: url))
            } catch {
                alert = AlertMessage(title: String(localized: "このファイルは読み込めません"), message: Self.archiveText(error))
            }
        }
    }

    /// The manifest's name, then "-2", "-3"… not taken by any VM.
    func suggestedImportName(_ manifest: VMArchive.Manifest) -> String {
        let taken = Set(sidebarNames.map { $0.lowercased() })
        if !taken.contains(manifest.name.lowercased()) { return manifest.name }
        var i = 2
        while taken.contains("\(manifest.name)-\(i)".lowercased()) { i += 1 }
        return "\(manifest.name)-\(i)"
    }

    /// Why `name` can't be the imported VM's name, or nil.
    func importNameProblem(_ name: String) -> String? {
        if !CreateOptions.isValidName(name) {
            return String(localized: "英数字と . _ - が使えます（記号は連続不可、先頭と末尾は英数字）。")
        }
        if sidebarNames.contains(where: { $0.lowercased() == name.lowercased() }) { return String(localized: "「\(name)」は既に存在します。") }
        return nil
    }

    /// Imports `request`'s file as the new VM `name`: shown in the sidebar while it unpacks, and
    /// gone again if it fails or is cancelled.
    func importVM(_ request: ImportRequest, as name: String) {
        guard let client, importNameProblem(name) == nil, !isBusy(name) else { return }
        var op = Operation(kind: .importVM)
        op.fraction = 0
        operations[name] = op
        selection = .instance(name)
        diskMoveTasks[name] = Task {
            do {
                let home = try await client.limaHome()
                let version = try await client.version()
                if !request.manifest.usernet {
                    // Asked of Lima itself: this Mac's override.yaml may change the driver or the table.
                    let filled = try await client.filledConfig(VMArchive.limaYAML(request.manifest))
                    guard VMArchive.keepsIsolation(filledYAML: filled) else { throw VMArchive.Problem.isolationOverridden }
                }
                _ = try await VMArchive.importVM(archive: request.archive, manifest: request.manifest, name: name,
                                                 limaHome: home, limaVersion: version) { fraction in
                    Task { @MainActor in self.operations[name]?.fraction = fraction }
                }
                operations[name] = nil
                await refresh()
            } catch is CancellationError {
                operations[name] = nil
            } catch {
                operations[name] = nil
                alert = AlertMessage(title: String(localized: "\(name) の読み込みに失敗しました"), message: Self.archiveText(error))
            }
            diskMoveTasks[name] = nil
            if instance(named: name) == nil, selection == .instance(name) { selection = nil }
        }
    }

    /// Work folders of an import that a quit or a crash cut short. Once, at launch.
    func removeStaleImports() {
        guard let client else { return }
        Task {
            guard let home = try? await client.limaHome() else { return }
            await Task.detached { VMArchive.removeStaleWork(limaHome: home) }.value
        }
    }

    static func archiveText(_ error: Error) -> String {
        guard let problem = error as? VMArchive.Problem else { return error.localizedDescription }
        switch problem {
        case .unsupportedType, .unsupportedArch, .unsupportedOS, .additionalDisks:
            return String(localized: "この仮想マシンの構成は書き出せません。")
        case .faultDisk: return FaultDiskPolicy.export.reason
        case .board: return BoardRefusal.export.reason
        case .noGuestUser: return String(localized: "ゲストのユーザーの設定を読めませんでした。")
        case .diskMissing: return String(localized: "ディスクのファイルが見つかりません。")
        case .neverStarted: return String(localized: "一度起動して停止すると書き出せます。")
        case .unsupportedDisk: return String(localized: "ASIF 形式のディスクの仮想マシンは書き出せません。")
        case .destinationExists: return String(localized: "書き出しているあいだに、書き出し先に同じ名前のファイルができました。上書きせずにやめました。")
        case .changedWhileExporting:
            return String(localized: "書き出しているあいだにディスクが変わりました。仮想マシンを止めたまま、もう一度書き出してください。")
        case .notAnArchive: return String(localized: "HanaLima が書き出したファイルではありません。")
        case .newerFormat(let version):
            return String(localized: "新しい形式（バージョン \(version)）のファイルです。HanaLima を新しいバージョンにすると読み込めます。")
        case .badManifest(let field): return String(localized: "ファイルの中の設定に、受け付けられない値があります（\(field)）。")
        case .wrongContents(let what): return String(localized: "ファイルの中身が、設定の記述と合いません（\(what)）。")
        case .notEnoughSpace(let needed):
            return String(localized: "空き容量が足りません。\(Formatting.fileSize(needed)) の空きが要ります。")
        case .tooLarge: return String(localized: "ファイルを展開すると、設定に書かれた大きさを超えます。読み込みをやめました。")
        case .nameTaken: return String(localized: "同じ名前の仮想マシンかフォルダがあります。")
        case .isolationOverridden:
            return String(localized: "この Mac の Lima の設定（_config/override.yaml）が、仮想化方式か vmOpts.hanalima を置き換えるので、NIC 0 の無い仮想マシンは、NIC 0 の無いまま読み込めません。その設定を直してから読み込んでください。")
        case .damaged: return String(localized: "ファイルが壊れています。書き出した側でもう一度書き出すか、写し直してください。")
        case .nameTooLong: return String(localized: "名前が長すぎます。短い名前にしてください。")
        case .changedSinceRead: return String(localized: "内容を表示したあとで、ファイルが変わりました。もう一度ファイルを選んでください。")
        case .tar(let text): return text.isEmpty ? String(localized: "ファイルを処理できませんでした。") : text
        }
    }
}

struct ExportRequest: Identifiable, Equatable {
    let name: String
    var id: String { name }
}

struct ImportRequest: Identifiable, Equatable {
    let archive: URL
    let manifest: VMArchive.Manifest
    var id: URL { archive }
}
