import LimaKit
import SwiftUI

struct InstanceDetailView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case overview = "概要"
        case console = "コンソール"
        case config = "設定"
        case snapshots = "スナップ"   // segments are equal width; a long label overflows the toolbar
        case fault = "障害"
        case board = "基板"
        case log = "ログ"
        var id: String { rawValue }

        /// rawValue stays Japanese: it's the identifier (also used by HANALIMA_SNAPSHOT_TAB).
        var title: String {
            switch self {
            case .overview: String(localized: "概要")
            case .console: String(localized: "コンソール")
            case .config: String(localized: "設定")
            case .snapshots: String(localized: "スナップ")
            case .fault: String(localized: "障害")
            case .board: String(localized: "基板")
            case .log: String(localized: "ログ")
            }
        }
    }

    @Environment(AppModel.self) private var model
    let name: String
    @State private var tab: Tab = Self.initialTab

    private static var initialTab: Tab {
        #if DEBUG
        if let name = DebugSnapshot.requestedTab, let t = Tab(rawValue: name) { return t }
        #endif
        return .overview
    }
    @State private var logSource = LogTab.initialSource
    @State private var confirmDelete = false
    @State private var dropTargeted = false

    private var showsFaultTab: Bool {
        guard #available(macOS 27, *) else { return false }
        return model.faultDiskStates[name]?.attached == true || model.faultDiskID(name) != nil
            || !model.faultEvents(name, limit: 1).isEmpty || !model.faultCuts(name).isEmpty || !model.faultImages(name).isEmpty
    }

    private var showsBoardTab: Bool {
        guard #available(macOS 27, *) else { return false }
        return model.instance(named: name)?.hasBoard == true
    }

    var body: some View {
        let instance = model.instance(named: name)
        let tabs = Tab.allCases.filter { $0 == .fault ? instance != nil && showsFaultTab : $0 != .board || showsBoardTab }
        // Keep the picker selection valid even before onChange runs.
        let selection = Binding(get: { tabs.contains(tab) ? tab : .overview }, set: { tab = $0 })
        VStack(spacing: 0) {
            if let trouble = model.bootTrouble(name) {
                // In place of the start's progress, which would only show that Lima waits.
                BootTroubleBanner(name: name, trouble: trouble) { showLog(.boot) }
            } else if let op = model.operations[name], op.isRunning || op.error != nil {
                OperationBanner(name: name, operation: op) { showLog(.operation) }
            }
            if let instance, !model.isBusy(name) {
                if model.bootTrouble(name) == nil, let phase = model.bootNotice(name) {
                    BootNoticeBanner(instance: instance, phase: phase) { showLog(.boot) }
                }
                InstanceNoticeBanner(instance: instance)
            }
            Group {
                if let instance {
                    switch selection.wrappedValue {
                    case .overview: OverviewTab(instance: instance)
                    case .console: ConsoleTab(instance: instance)
                    case .config: ConfigTab(instance: instance)
                    case .snapshots: SnapshotTab(instance: instance)
                    case .fault: FaultTab(instance: instance)
                    case .board: BoardTab(instance: instance).id(name)
                    case .log: LogTab(name: name, source: $logSource)
                    }
                } else {
                    // Still being created: only the log is meaningful.
                    LogTab(name: name, source: $logSource)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay { if dropTargeted { DropTargetOverlay(name: name) } }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty, instance != nil else { return false }
            model.requestSend(to: name, sources: files)
            return true
        } isTargeted: { dropTargeted = $0 }
        .onChange(of: tabs) { _, tabs in
            if !tabs.contains(tab) { tab = .overview }
        }
        .onChange(of: model.consoleRequest, initial: true) { _, request in
            guard request == name else { return }
            tab = .console
            model.consoleRequest = nil
        }
        .navigationTitle(name)
        .navigationSubtitle(model.statusText(of: name))
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("表示", selection: selection) {
                    ForEach(tabs) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()   // otherwise it fills the toolbar and pushes the actions into overflow
                .disabled(instance == nil)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                toolbarActions(instance)
            }
        }
        .confirmationDialog(deleteTitle(instance), isPresented: $confirmDelete) {
            Button(instance?.isRunning == true ? "強制停止して削除" : "削除", role: .destructive) {
                model.delete(name, force: instance?.isRunning == true)
            }
        } message: {
            if let owner = model.sharedDiskOwners[name] {
                Text("仮想マシンの設定などが削除されます。ディスクは「\(owner)」のものなので削除しません。この操作は取り消せません。")
            } else {
            switch instance.map({ model.diskPlacement(of: $0) }) ?? .local {
            case .local:
                Text("仮想マシンのディスクを含むすべてのデータが削除されます。この操作は取り消せません。")
            case .external(let url):
                Text("仮想マシンのディスクを含むすべてのデータが削除されます。外部の保存先 \(url.deletingLastPathComponent().path) にあるディスクも削除します。この操作は取り消せません。")
            case .missing(let url):
                Text("仮想マシンの設定などが削除されます。外付けドライブが接続されていないため、\(url.deletingLastPathComponent().path) にあるディスクは残ります（あとで手作業で削除してください）。この操作は取り消せません。")
            case .unrecognized(let url):
                Text("仮想マシンの設定などが削除されます。\(url.deletingLastPathComponent().path) にあるディスクは、登録したものと違うため残ります。この操作は取り消せません。")
            }
            }
        }
    }

    private func showLog(_ source: LogTab.Source) {
        logSource = source
        tab = .log
    }

    @ViewBuilder
    private func toolbarActions(_ instance: LimaInstance?) -> some View {
        let busy = model.isBusy(name)
        if instance?.isRunning == true {
            if instance?.usesHanaLimaDriver == true {
                if model.isPaused(name) {
                    Button { model.resume(name) } label: { Label("再開", systemImage: "playpause.fill") }
                        .help("一時停止した仮想マシンを再開")
                        .disabled(busy)
                } else {
                    Button { model.pause(name) } label: { Label("一時停止", systemImage: "pause.fill") }
                        .help(model.pauseBlocker(name) ?? String(localized: "メモリの内容を保ったまま、仮想マシンを止める"))
                        .disabled(model.pauseBlocker(name) != nil)
                }
                Button { model.hibernate(name) } label: { Label("休止", systemImage: "moon.zzz.fill") }
                    .help(model.hibernateBlocker(name) ?? String(localized: "メモリの内容を Mac に保存して電源を切る。次の起動でその状態から再開する"))
                    .disabled(model.hibernateBlocker(name) != nil)
            }
            Button { model.stop(name) } label: { Label("停止", systemImage: "stop.fill") }
                .help("停止")
                .disabled(busy)
            Button { model.restart(name) } label: { Label("再起動", systemImage: "arrow.clockwise") }
                .help("再起動")
                .disabled(busy)
        } else {
            Button { model.start(name) } label: {
                Label(model.isHibernated(name) ? "再開" : "起動", systemImage: "play.fill")
            }
                .help(model.isHibernated(name) ? String(localized: "休止したときの状態から再開") : String(localized: "起動"))
                .disabled(busy || instance == nil)
        }
        Button { model.copyRequest = CopyRequest(source: name) } label: {
            Label("複製", systemImage: "plus.square.on.square")
        }
        .help(model.copyBlocker(name) ?? String(localized: "この仮想マシンを複製"))
        .disabled(model.copyBlocker(name) != nil)
        Button { model.renameRequest = RenameRequest(name: name) } label: {
            Label("名前を変更", systemImage: "pencil")
        }
        .help(model.renameBlocker(name) ?? String(localized: "この仮想マシンの名前を変更"))
        .disabled(model.renameBlocker(name) != nil)
        Button { model.rescueRequest = RescueRequest(name: name) } label: {
            Label("救出起動", systemImage: "cross.case")
        }
        .help(model.rescueBlocker(name) ?? String(localized: "SSH で届かない仮想マシンを、HanaLima が画面付きで起動して直す"))
        .disabled(model.rescueBlocker(name) != nil)
        Button(role: .destructive) { confirmDelete = true } label: {
            Label("削除", systemImage: "trash")
        }
        .help(instance?.protected == true ? String(localized: "削除を禁止しています。概要タブで外せます。") : String(localized: "削除"))
        .disabled(busy || instance == nil || instance?.protected == true)
    }

    private func deleteTitle(_ instance: LimaInstance?) -> String {
        instance?.isRunning == true
            ? String(localized: "実行中の「\(name)」を強制停止して削除しますか？")
            : String(localized: "「\(name)」を削除しますか？")
    }
}

/// Progress or failure of the current limactl command, with the latest log line.
private struct OperationBanner: View {
    @Environment(AppModel.self) private var model
    let name: String
    let operation: Operation
    let showLog: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if operation.isRunning {
                ProgressView().controlSize(.small)
                Text(operation.kind.progressLabel)
                    .fontWeight(.medium)
                if let dl = operation.download {
                    DownloadProgressView(progress: dl)
                } else if let fraction = operation.fraction {
                    ProgressView(value: fraction).frame(width: 180)
                    Text(verbatim: "\(Int(fraction * 100))%").monospacedDigit().fontWeight(.medium)
                    Spacer(minLength: 8)
                    Button("中止") { model.cancelDiskMove(name) }
                        .help(operation.kind == .importVM ? String(localized: "読み込みを中止します。仮想マシンは作られません。")
                              : String(localized: "移動を中止します。元のディスクはそのまま残ります。"))
                } else {
                    Text(operation.log.last?.displayText ?? "")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if operation.kind == .export {
                        Spacer(minLength: 8)
                        Button("中止") { model.cancelDiskMove(name) }
                            .help("書き出しを中止します。書きかけのファイルは残りません。")
                    }
                }
            } else if let error = operation.error {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Text("\(operation.kind.label)に失敗: \(error)")
                    .lineLimit(2)
                    .textSelection(.enabled)
                Spacer()
                if [.start, .restart].contains(operation.kind), model.instance(named: name)?.status == .stopped, !model.isHibernated(name),
                   !model.isLeftToBuild(name) {
                    Button("起動し直す") { model.start(name, allowPending: model.pendingInstall(name) != nil) }
                }
                if !operation.log.isEmpty { Button("ログを見る", action: showLog) }
                Button("閉じる") { model.clearOperation(name) }
                    .buttonStyle(.borderless)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// The VM's boot died or seems stuck, while Lima still waits for it (BootTrouble).
private struct BootTroubleBanner: View {
    @Environment(AppModel.self) private var model
    let name: String
    let trouble: BootTrouble
    let showLog: () -> Void

    var body: some View {
        NoticeBanner(icon: trouble == .died ? "exclamationmark.triangle.fill" : "hourglass",
                     color: trouble == .died ? .red : .orange, text: text) {
            if model.isLeftToBuild(name) {
                Button("停止") { model.endBoot(name, startAgain: false) }
            } else {
                Button("起動し直す") { model.endBoot(name, startAgain: true) }
            }
            if trouble == .stalled, let instance = model.instance(named: name), instance.usesHanaLimaDriver, instance.hasDisplay {
                Button("画面を開く") { model.openScreen(instance) }
            }
            // Of a boot that died, the log doesn't say more.
            if trouble == .stalled { Button("ログを見る", action: showLog) }
        }
    }

    private var text: String {
        var text = switch trouble {
        case .died: String(localized: "起動の途中で仮想マシンが止まりました。")
        case .stalled: String(localized: "起動が進んでいないようです。1 つ目の CPU だけが動き続け、ディスクを読んでいません。そのまま待つこともできます。")
        }
        if trouble == .stalled, model.instance(named: name)?.usesHanaLimaDriver == false {
            text += "\n" + String(localized: "起動メニューで選択を待っているときも、この表示になります。")
        }
        if model.isLeftToBuild(name) {
            text += "\n" + String(localized: "AI による構築の途中です。停止したあと、構築をやり直してもらってください。")
        }
        return text
    }
}

/// The VM is up, but Lima hasn't found it ready, or found some of it not working (BootRecord).
private struct BootNoticeBanner: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance
    let phase: BootRecord.Phase
    let showLog: () -> Void

    var body: some View {
        switch phase {
        case .booting(let requirement):
            NoticeBanner(icon: "hourglass", color: .orange, text: bootingText(requirement)) {
                Button("ログを見る", action: showLog)
                if instance.usesHanaLimaDriver, instance.hasDisplay {
                    Button("画面を開く") { model.openScreen(instance) }
                }
                Button("停止") { model.stop(instance.name) }
            }
        case .degraded(let errors):
            NoticeBanner(icon: "exclamationmark.triangle.fill", color: .orange,
                         text: [String(localized: "起動しましたが、一部を確かめられませんでした。使えない機能があるかもしれません。"), errors.first]
                            .compactMap { $0 }.joined(separator: "\n")) {
                Button("ログを見る", action: showLog)
                Button("閉じる") { model.closeBootNotice(instance.name) }
            }
        case .running:
            EmptyView()
        }
    }

    private func bootingText(_ requirement: WatchEvent.RequirementProgress?) -> String {
        guard let what = requirement?.description, let step = requirement?.step, let total = requirement?.total else {
            return String(localized: "仮想マシンは動いています。準備完了をまだ確かめられません。処理が続いていれば、止めずに待てます。")
        }
        return String(localized: "仮想マシンは動いています。準備完了をまだ確かめられません。処理が続いていれば、止めずに待てます。\nいま確かめていること: \(what)（\(step)/\(total)）")
    }
}

/// What the VM needs now (a missing disk drive, a changed or deleted network), with the fix.
private struct InstanceNoticeBanner: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance

    var body: some View {
        let deleted = model.deletedNetworkSockets(of: instance).map(AppModel.networkName(ofSocket:))
        let changed = (model.restartNeeded[instance.name] ?? []).subtracting(deleted).sorted()
        if model.isHibernated(instance.name) {
            NoticeBanner(icon: "moon.zzz.fill", color: .indigo,
                   text: String(localized: "休止中です。起動すると、休止したときの状態から再開します。")) {
                Button("保存した状態を捨てる…") { model.confirmDiscardSavedState(instance.name) }
                    .disabled(model.isBusy(instance.name))
            }
        } else if let pending = model.pendingInstall(instance.name) {
            NoticeBanner(icon: "opticaldisc", color: .orange,
                   text: String(localized: "まだ OS が入っていません。インストーラーの ISO（\(pending.isoURL.lastPathComponent)）から OS を入れると、仮想マシンとして使えるようになります。")) {
                Button("インストーラーを開く") { model.installRequest = InstallRequest(name: instance.name) }
                    .disabled(model.isBusy(instance.name) && model.installSession?.name != instance.name)
            }
        } else if model.metadata[instance.name]?.pendingIsolation == true {
            NoticeBanner(icon: "lock.shield", color: .orange,
                   text: String(localized: "隔離の準備中: 最初の起動だけ NIC 0（Lima のユーザーモード NAT）を付けます。最初の起動が終わったあとに停止すると自動で外れ、次の起動から隔離されます。")) {
                EmptyView()
            }
        } else if let owner = model.sharedDiskOwners[instance.name] {
            NoticeBanner(icon: "externaldrive.badge.exclamationmark", color: .red,
                   text: String(localized: "この仮想マシンのディスクは「\(owner)」と同じファイルです（limactl clone でコピーした仮想マシンなど）。起動すると「\(owner)」のディスクを書き換えるため、起動できません。")) {
                Button("ディスクを独立させる") { model.separateDisk(instance.name) }
                    .disabled(instance.isRunning || model.isBusy(instance.name))
            }
        } else if case .missing(let url) = model.diskPlacement(of: instance) {
            NoticeBanner(icon: "externaldrive.badge.xmark", color: .red,
                   text: String(localized: "ディスクの保存先 \(url.deletingLastPathComponent().path) が見つかりません。外付けドライブを接続してください。")) {
                EmptyView()
            }
        } else if case .unrecognized(let url) = model.diskPlacement(of: instance) {
            NoticeBanner(icon: "externaldrive.badge.questionmark", color: .red,
                   text: String(localized: "\(url.deletingLastPathComponent().path) にあるディスクは、この仮想マシンのものとして登録したディスクと違います。確かめるまで起動できません。「設定」タブの「ディスクの保存場所」を見てください。")) {
                EmptyView()
            }
        } else if !deleted.isEmpty {
            NoticeBanner(icon: "exclamationmark.triangle.fill", color: .red,
                   text: String(localized: "NIC が、削除したネットワーク \(quoted(deleted)) を指しています。このままでは起動できません。")) {
                Button(instance.isRunning ? "NIC を外して再起動" : "NIC を外す") {
                    // A running disposable VM asks first (its run's changes go), then about the NICs.
                    if instance.isRunning, model.isDisposable(instance.name) { model.restart(instance.name) }
                    else { model.removeDeletedNICs(instance.name, thenStart: instance.isRunning) }
                }
            }
        } else if instance.isRunning, !changed.isEmpty {
            let stale = changed.filter { model.staleHelpers.contains($0) }
            NoticeBanner(icon: "arrow.triangle.2.circlepath", color: .orange,
                   text: stale.count == changed.count
                   ? String(localized: "ネットワーク \(quoted(stale)) のヘルパーが古いバージョンのまま動いています（仮想マシンが接続している間は入れ替えられません）。再起動すると新しいバージョンに切り替わり、保存した設定を読めるようになります。")
                   : String(localized: "ネットワーク \(quoted(changed)) の設定を変更しました。再起動すると新しい設定で通信します。")) {
                Button("再起動") { model.restart(instance.name) }
            }
        }
    }

    private func quoted(_ names: [String]) -> String { AppModel.quotedNames(names) }
}

/// One notice above the tabs, with its fix.
private struct NoticeBanner<Action: View>: View {
    let icon: String
    let color: Color
    let text: String
    @ViewBuilder let action: Action

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            Text(verbatim: text).lineLimit(3).help(text).textSelection(.enabled)
            Spacer(minLength: 8)
            action
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(color.opacity(0.1))
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct DownloadProgressView: View {
    let progress: DownloadProgress

    var body: some View {
        HStack(spacing: 8) {
            Text("ダウンロード中: \(progress.fileName)")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(progress.remote.absoluteString)
                .layoutPriority(-1)  // the file name gives way first, the numbers stay whole
            if let fraction = progress.fraction, let percent = progress.percent {
                ProgressView(value: fraction).frame(width: 140)
                Text(verbatim: "\(percent)%").monospacedDigit().fontWeight(.medium)
            }
            Text(detailText).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).fixedSize()
        }
    }

    /// "412 MB / 902 MB · 11.8 MB/秒 · 残り 約 42 秒"
    private var detailText: String {
        var parts = [Formatting.fileSize(progress.received)]
        if let total = progress.total { parts[0] += " / " + Formatting.fileSize(total) }
        if let speed = progress.bytesPerSecond, speed > 0 {
            parts.append(String(localized: "\(Formatting.fileSize(Int64(speed)))/秒"))
        }
        if let seconds = progress.secondsRemaining {
            parts.append(String(localized: "残り 約 \(Formatting.remaining(seconds))"))
        }
        return parts.joined(separator: " · ")
    }
}

/// Shown over the VM's view while files are dragged onto it.
private struct DropTargetOverlay: View {
    @Environment(AppModel.self) private var model
    let name: String

    var body: some View {
        let blocker = model.transferBlocker(name)
        RoundedRectangle(cornerRadius: 12)
            .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
            .foregroundStyle(blocker == nil ? Color.accentColor : Color.secondary)
            .background(RoundedRectangle(cornerRadius: 12).fill(.background.opacity(0.85)))
            .overlay {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc").font(.largeTitle)
                    Text("「\(name)」へ送る").font(.title3)
                    if let blocker { Text(blocker).font(.callout).foregroundStyle(.secondary) }
                }
                .foregroundStyle(blocker == nil ? Color.accentColor : Color.secondary)
            }
            .padding(12)
            .allowsHitTesting(false)
    }
}
