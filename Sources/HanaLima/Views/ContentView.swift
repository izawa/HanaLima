import LimaKit
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var showCreate = false
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    private var faultArmTitle: String {
        guard let prompt = model.pendingFaultArm else { return "" }
        switch prompt.fault.trigger {
        case .immediate: return String(localized: "今すぐ「\(prompt.name)」の電源を切りますか？")
        case .afterWrites(let count):
            return String(localized: "「\(prompt.name)」で書き込みが \(count) 回成功したら電源を切りますか？")
        case .afterFlushes(let count):
            return String(localized: "「\(prompt.name)」でフラッシュが \(count) 回成功したら電源を切りますか？")
        }
    }

    private static let powerCutWarning = String(localized: "電源断が発動すると、障害を入れたディスクでフラッシュしていない書き込みが失われ、仮想マシン全体が強制停止されます。起動ディスクにまだ書き込まれていない変更も失われることがあります。")
    private static let lyingPowerCutWarning = String(localized: "電源断を予約した時点から、障害を入れたディスクはゲストのフラッシュに成功と答えますが、書き込みをファイルに書き戻しません。電源断が発動すると、そのときキャッシュに残っている書き込みは、ゲストが保存済みと判断したものも含めて失われ、仮想マシン全体が強制停止されます。起動ディスクにまだ書き込まれていない変更も失われることがあります。")

    /// `step`: the scenario step that cuts the power. A flush lied about earlier and not yet
    /// written back is lost by any power cut, lying or not.
    private func powerCutWarning(_ name: String, lie: DiskFaultSpec.LieOnFlush?, step: Int? = nil) -> String {
        var parts: [String] = []
        if lie != nil, let step { parts.append(String(localized: "フラッシュへの嘘は、手順 \(step) が始まった時点から始まります。")) }
        parts.append(lie == nil ? Self.powerCutWarning : Self.lyingPowerCutWarning)
        if let lie, lie.keepPercent > 0, let seed = lie.seed {
            parts.append(String(localized: "ただし、4 KiB のブロックごとに \(lie.keepPercent) % の確率で、そのブロックの書き込みが残ります。乱数の種は \(String(seed)) です。実際に残る割合は \(lie.keepPercent) % とは限りません。"))
        }
        if model.faultDiskStates[name]?.status?.liedSinceSync == true {
            parts.append((lie?.keepPercent ?? 0) > 0
                ? String(localized: "前に嘘をついたフラッシュの書き込みが、まだファイルに保存されていません。電源断が発動したときにキャッシュに残っていれば、それらにも同じ割合と種が当てはまります。")
                : String(localized: "前に嘘をついたフラッシュの書き込みが、まだファイルに保存されていません。電源断が発動したときにキャッシュに残っていれば、それらも失われます。"))
        }
        return parts.joined(separator: "\n\n")
    }

    private var faultScenarioTitle: String {
        guard let prompt = model.pendingFaultScenario else { return "" }
        return prompt.endsInPowerCut
            ? String(localized: "「\(prompt.name)」で、最後に電源を切るシナリオを開始しますか？")
            : String(localized: "「\(prompt.name)」で、壊れたセクタを足すシナリオを開始しますか？")
    }

    private func faultScenarioMessage(_ prompt: AppModel.FaultScenarioPrompt) -> String {
        var parts: [String] = []
        let entries = prompt.entries
        if !entries.isEmpty {
            let lines = entries.map { String(localized: "手順 \($0.step): \(String($0.entry.sectors)) セクタ") }
            parts.append(lines.joined(separator: "\n"))
            parts.append(String(localized: "足した壊れたセクタは、シナリオが終わっても、中止しても、仮想マシンを再起動しても残ります。「壊れたセクタ」で削除できます。"))
        }
        if !prompt.files.isEmpty {
            parts.append(String(localized: "ファイルから選んだものは、開始の時点のセクタに入ります。そのあとファイルを移したり削除したりすると、同じセクタを使う別のファイルに障害が起きることがあります。開始の直前にファイルをもう一度調べ、変わっていれば開始しません。"))
        }
        if prompt.endsInPowerCut {
            parts.append(powerCutWarning(prompt.name, lie: prompt.draft.lieOnFlush, step: prompt.draft.steps.count))
        }
        return parts.joined(separator: "\n\n")
    }

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.availability {
            case .checking:
                ProgressView("limactl を確認しています…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .missing:
                SetupView()
            case .failed(let message):
                SetupView(errorMessage: message)
            case .ready:
                NavigationSplitView {
                    SidebarView(showCreate: $showCreate)
                        .navigationSplitViewColumnWidth(min: 220, ideal: 250)
                        // On its own view: SwiftUI shows only one .alert per view.
                        .alert("削除したネットワークを指す NIC があります",
                               isPresented: Binding(get: { model.pendingDeletedNetworkStart != nil },
                                                    set: { if !$0 { model.pendingDeletedNetworkStart = nil } }),
                               presenting: model.pendingDeletedNetworkStart) { prompt in
                            Button(prompt.restart ? "NIC を外して再起動" : "NIC を外して起動") {
                                model.removeDeletedNICs(prompt.name, thenStart: true)
                            }
                            Button("キャンセル", role: .cancel) {}
                        } message: { prompt in
                            Text(prompt.message)
                        }
                } detail: {
                    Group {
                    switch model.selection {
                    case .instance(let name):
                        InstanceDetailView(name: name)
                            .id(name)
                    case .group(let name):
                        GroupDetailView(name: name)
                            .id(name)
                    case .disks:
                        DiskListView()
                    case .storage:
                        StorageView()
                    case .networks:
                        NetworkListView()
                    case .usb:
                        USBRoutingView()
                    case nil:
                        ContentUnavailableView {
                            Label("仮想マシンがありません", systemImage: "server.rack")
                        } description: {
                            Text("左下の ＋ から新しい仮想マシンを作成できます。")
                        } actions: {
                            Button("新規仮想マシン…") { showCreate = true }
                        }
                    }
                    }
                    // On its own view: SwiftUI shows only one .alert per view.
                    .alert(model.pendingDiscard?.thenStart == true ? "保存した状態から再開できません" : "保存した状態を捨てますか？",
                           isPresented: Binding(get: { model.pendingDiscard != nil },
                                                set: { if !$0 { model.pendingDiscard = nil } }),
                           presenting: model.pendingDiscard) { prompt in
                        Button(prompt.thenStart ? "保存した状態を捨てて起動" : "捨てる", role: .destructive) {
                            model.discardSavedState(prompt.name, thenStart: prompt.thenStart)
                        }
                        Button("キャンセル", role: .cancel) {}
                    } message: { prompt in
                        Text(prompt.message)
                    }
                }
                // Kept on a different view than the error alert below: SwiftUI shows only one of
                // several .alert modifiers attached to the same view.
                .alert("socket_vmnet と HanaLima の仮想ネットワークを同時に使います",
                       isPresented: Binding(get: { model.pendingConflictStart != nil },
                                            set: { if !$0 { model.pendingConflictStart = nil } }),
                       presenting: model.pendingConflictStart) { prompt in
                    Button(prompt.restart ? "このまま再起動" : "このまま起動") {
                        model.confirmConflictStart(prompt)
                    }
                    Button("キャンセル", role: .cancel) {}
                } message: { prompt in
                    Text(prompt.message)
                }
                .background {
                    // Its own view, for the same reason as above.
                    Color.clear.alert(Text(verbatim: model.pendingDisposableStop.map {
                                          $0.restart ? String(localized: "「\($0.name)」を再起動しますか？") : String(localized: "「\($0.name)」を停止しますか？")
                                      } ?? ""),
                                      isPresented: Binding(get: { model.pendingDisposableStop != nil },
                                                           set: { if !$0 { model.pendingDisposableStop = nil } }),
                                      presenting: model.pendingDisposableStop) { prompt in
                        Button(prompt.restart ? "再起動" : "停止") { model.confirmDisposableStop(prompt) }
                        Button("キャンセル", role: .cancel) {}
                    } message: { prompt in
                        Text(prompt.message)
                    }
                    Color.clear.alert(faultArmTitle,
                                      isPresented: Binding(get: { model.pendingFaultArm != nil },
                                                           set: { if !$0 { model.pendingFaultArm = nil } }),
                                      presenting: model.pendingFaultArm) { prompt in
                        Button("キャンセル", role: .cancel) {}
                        Button(prompt.fault.trigger == .immediate ? "電源を切る" : "電源断を予約", role: .destructive) {
                            model.confirmFaultArm(prompt)
                        }
                    } message: { prompt in
                        Text(powerCutWarning(prompt.name, lie: prompt.fault.lieOnFlush))
                    }
                    Color.clear.alert(faultScenarioTitle,
                                      isPresented: Binding(get: { model.pendingFaultScenario != nil },
                                                           set: { if !$0 { model.pendingFaultScenario = nil } }),
                                      presenting: model.pendingFaultScenario) { prompt in
                        Button("キャンセル", role: .cancel) {}
                        Button("シナリオを開始", role: .destructive) { model.confirmFaultScenario(prompt) }
                    } message: { prompt in
                        Text(faultScenarioMessage(prompt))
                    }
                }
            }
        }
        .sheet(isPresented: $showCreate) {
            CreateInstanceSheet()
        }
        .sheet(item: $model.copyRequest) { CopyInstanceSheet(source: $0.source, snapshot: $0.snapshot) }
        .sheet(item: $model.renameRequest) { RenameInstanceSheet(name: $0.name) }
        .sheet(item: $model.exportRequest) { ExportInstanceSheet(name: $0.name) }
        .sheet(item: $model.importRequest) { ImportInstanceSheet(request: $0) }
        .sheet(item: $model.transferRequest) { TransferSheet(request: $0) }
        .sheet(item: $model.groupRunRequest) { GroupRunSheet(request: $0) }
        .sheet(isPresented: Binding(get: { !model.agentHost.vmJobs.awaitingApproval.isEmpty || model.agentHost.vmJobs.fetchRun != nil },
                                    set: { if !$0 { model.agentHost.vmJobs.fetchRun = nil } })) {
            // Requests first, so one doesn't expire behind a long copy (which runs on meanwhile).
            if let plan = model.agentHost.vmJobs.awaitingApproval.first {
                if plan.action == .fetchFile {
                    TransferSheet(request: TransferRequest(instance: plan.steps.first?.name ?? "", direction: .fetch, agentPlan: plan)).id(plan.jobID)
                } else {
                    AgentApprovalSheet(plan: plan).id(plan.jobID)
                }
            } else if let run = model.agentHost.vmJobs.fetchRun {
                ScriptRunSheet(run: run).id(run.id)
            }
        }
        .sheet(item: Binding(get: { model.agentHost.buildJobs.awaitingApproval.first }, set: { _ in })) {
            BuildApprovalSheet(request: $0)
        }
        .sheet(item: Binding(get: { model.agentHost.deviceJobs.awaitingApproval.first }, set: { _ in })) {
            DeviceApprovalSheet(request: $0)
        }
        .onChange(of: model.installRequest) { _, request in
            guard let request else { return }
            model.installRequest = nil
            if model.beginInstall(request.name) != nil { openWindow(id: "installer") }
        }
        .onChange(of: model.rescueRequest) { _, request in
            guard let request else { return }
            model.rescueRequest = nil
            if model.beginRescue(request.name) != nil { openWindow(id: "rescue") }
        }
        // A request made before limactl was found waits until it is.
        .onChange(of: model.createRequested && model.client != nil, initial: true) { _, ready in
            guard ready else { return }
            model.createRequested = false
            showCreate = true
        }
        #if DEBUG
        .task {
            if DebugSnapshot.env["HANALIMA_SNAPSHOT_CREATE"] != nil { model.createRequested = true }
            if DebugSnapshot.env["HANALIMA_SNAPSHOT_SETTINGS"] == "1" { openSettings() }
            if DebugSnapshot.env["HANALIMA_SNAPSHOT_UPDATE"] == "1" { openWindow(id: "update") }
            if DebugSnapshot.env["HANALIMA_SNAPSHOT_GUIDE"] == "1" { openWindow(id: "assistant-guide") }
            if let action = DebugSnapshot.env["HANALIMA_SNAPSHOT_GROUPRUN"].flatMap(GroupAction.init(rawValue:)),
               case .group(let group)? = DebugSnapshot.requestedSelection {
                try? await Task.sleep(for: .seconds(1.5))  // the list must be loaded
                model.requestGroupRun(action, group: group)
            }
            if let direction = DebugSnapshot.env["HANALIMA_SNAPSHOT_TRANSFER"],
               case .instance(let name)? = DebugSnapshot.requestedSelection {
                try? await Task.sleep(for: .seconds(1))  // the list must be loaded
                model.transferRequest = TransferRequest(instance: name, direction: direction == "fetch" ? .fetch : .send,
                                                        source: FileManager.default.homeDirectoryForCurrentUser)
            }
            if let source = DebugSnapshot.env["HANALIMA_SNAPSHOT_COPY"] {
                try? await Task.sleep(for: .seconds(1))  // the list must be loaded
                model.copyRequest = CopyRequest(source: source)
            }
            if let source = DebugSnapshot.env["HANALIMA_SNAPSHOT_EXPORT"] {
                try? await Task.sleep(for: .seconds(1))  // the list must be loaded
                if let file = DebugSnapshot.env["HANALIMA_SNAPSHOT_EXPORT_TO"] {
                    model.export(source, to: URL(filePath: file))  // without the panels
                } else {
                    model.exportRequest = ExportRequest(name: source)
                }
            }
            if let file = DebugSnapshot.env["HANALIMA_SNAPSHOT_IMPORT"] {
                let url = URL(filePath: file)
                if let manifest = try? await VMArchive.readManifest(archive: url) {
                    let request = ImportRequest(archive: url, manifest: manifest)
                    if let name = DebugSnapshot.env["HANALIMA_SNAPSHOT_IMPORT_AS"] {
                        try? await Task.sleep(for: .seconds(1))
                        model.importVM(request, as: name)  // without the sheet
                    } else {
                        model.importRequest = request
                    }
                }
            }
        }
        #endif
        .alert(item: $model.alert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message))
        }
    }
}

/// Shown when limactl can't be found or doesn't run.
struct SetupView: View {
    @Environment(AppModel.self) private var model
    var errorMessage: String?

    var body: some View {
        ContentUnavailableView {
            Label("limactl が見つかりません", systemImage: "exclamationmark.triangle")
        } description: {
            VStack(spacing: 8) {
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                } else {
                    Text("Lima をインストールしてください。")
                }
                Text("brew install lima lima-additional-guestagents")
                    .font(.body.monospaced())
                    .textSelection(.enabled)
            }
        } actions: {
            Button("再確認") { Task { await model.retryBootstrap() } }
        }
    }
}
