import AppKit
import LimaKit
import SwiftUI

/// Sends one Mac file or folder to a guest folder, or fetches one guest item into a Mac folder
/// (docs/22 A). The form checks the paths and what is already there, asks before overwriting
/// or following links, then turns into the copy's output.
struct TransferSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: TransferRequest

    @State private var hostURL: URL?
    @State private var guestPath = ""
    @State private var error: String?
    @State private var checking = false
    @State private var confirmation: Confirmation?
    @State private var run: ScriptRun?
    /// The checks before the copy; cancelled when the sheet goes away so nothing starts after.
    @State private var checkTask: Task<Void, Never>?

    /// What the user has to accept before a send starts (a fetch never overwrites).
    struct Confirmation {
        let plan: TransferPlan
        let overwrites: Bool
        let links: [String]
        let moreLinks: Bool
    }

    private var isSend: Bool { request.direction == .send }
    /// A fetch an MCP client asked for: its guest path is fixed, and pressing fetch allows it.
    private var agentPlan: VMJobs.Plan? { request.agentPlan }

    var body: some View {
        if let run {
            ScriptRunSheet(run: run)
        } else {
            form
        }
    }

    private var form: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    if isSend {
                        hostRow(String(localized: "送るもの"), placeholder: String(localized: "ファイルかフォルダを選択"))
                        TextField("送り先（ゲスト）", text: $guestPath)
                            .font(.body.monospaced())
                    } else if agentPlan != nil {
                        LabeledContent("取り出すファイル（ゲスト）") {
                            Text(verbatim: guestPath).font(.body.monospaced()).textSelection(.enabled)
                        }
                        hostRow(String(localized: "保存先（Mac）"), placeholder: String(localized: "フォルダを選択"))
                    } else {
                        TextField("取り出すもの（ゲスト）", text: $guestPath, prompt: Text(verbatim: "/var/log/nginx"))
                            .font(.body.monospaced())
                        hostRow(String(localized: "保存先（Mac）"), placeholder: String(localized: "フォルダを選択"))
                    }
                    LabeledContent("できあがるパス") {
                        Text(plan?.destination ?? "—").font(.callout.monospaced()).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                } header: {
                    if agentPlan != nil {
                        Text("AI が「\(request.instance)」からファイルの取り出しを求めています").font(.headline)
                    } else {
                        Text(isSend ? "「\(request.instance)」へ送る" : "「\(request.instance)」から取り出す").font(.headline)
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if agentPlan != nil {
                            Text("MCP クライアントからの依頼です。保存先のフォルダを選んで「取り出す」を押すと、このファイルを 1 つ Mac に写します（フォルダは写しません）。保存先のパスは AI に伝えません。")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(isSend ? "ゲストのパスは「/」か「~/」で始めます。"
                                 : "ファイルかフォルダを 1 つ指定します。ゲストのパスは「/」か「~/」で始めます。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let error {
                            Text(error).font(.callout).foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(checking)
            Divider()
            HStack {
                Spacer()
                if checking { ProgressView().controlSize(.small) }
                if let agentPlan {
                    Button("許可しない", role: .cancel) { model.agentHost.vmJobs.deny(agentPlan) }.keyboardShortcut(.cancelAction)
                } else {
                    Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                }
                Group {
                    if let agentPlan {
                        Button("取り出す") { check() }.approvalPause(agentPlan.jobID)
                    } else {
                        Button(isSend ? "送る" : "取り出す") { check() }.keyboardShortcut(.defaultAction)
                    }
                }
                    .disabled(checking || hostURL == nil || guestPath.isEmpty)
            }
            .padding()
        }
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            // An AI's fetch: the person picks the folder every time (no default).
            hostURL = isSend ? request.source
                : agentPlan != nil ? nil : FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            guestPath = isSend ? FileTransfer.defaultGuestFolder : agentPlan?.fetchPath ?? ""
        }
        .onDisappear { checkTask?.cancel() }
        .onChange(of: guestPath) { error = nil }
        .onChange(of: hostURL) { error = nil }
        .alert(confirmationTitle, isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
               presenting: confirmation) { c in
            Button("キャンセル", role: .cancel) {}
            Button(confirmButton(c)) { begin(c.plan) }
        } message: { c in
            Text(confirmationMessage(c))
        }
    }

    private func hostRow(_ label: String, placeholder: String) -> some View {
        LabeledContent(label) {
            HStack {
                if let hostURL {
                    Label(hostURL.path, systemImage: isFolder(hostURL) ? "folder" : "doc")
                        .lineLimit(1).truncationMode(.middle)
                } else {
                    Text(placeholder).foregroundStyle(.secondary)
                }
                Button("選択…") { choose() }
            }
        }
    }

    private func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = isSend
        panel.canCreateDirectories = !isSend
        panel.allowsMultipleSelection = false
        panel.directoryURL = isSend ? hostURL?.deletingLastPathComponent() : hostURL
        if panel.runModal() == .OK, let url = panel.url { hostURL = url }
    }

    /// The plan the form describes, when its fields make one.
    private var plan: TransferPlan? {
        guard let hostURL, FileTransfer.isValidGuestPath(guestPath) else { return nil }
        let name = isSend ? hostURL.lastPathComponent : FileTransfer.guestName(guestPath)
        guard let name, !name.isEmpty else { return nil }
        return TransferPlan(instance: request.instance, direction: request.direction,
                            hostURL: hostURL, guestPath: guestPath, name: name)
    }

    /// Checks the fields and what is already at the destination, then asks or starts.
    private func check() {
        guard let hostURL else { return }
        guard FileTransfer.isValidHostPath(hostURL.path) else {
            error = String(localized: "名前に「:」を含む場所は使えません（limactl が仮想マシンの名前と読み違えます）。")
            return
        }
        guard FileTransfer.isValidGuestPath(guestPath) else {
            error = String(localized: "ゲストのパスは「/」か「~/」で始めてください。")
            return
        }
        if !isSend, FileTransfer.hasPatternCharacters(guestPath) {
            error = String(localized: "取り出すパスに「*」「?」「[」とバックスラッシュは使えません（scp がゲストで読み替えます）。")
            return
        }
        guard let plan else {
            error = String(localized: "取り出すファイルかフォルダの名前まで指定してください。")
            return
        }
        if isSend, !FileTransfer.hostItemExists(hostURL) {
            error = String(localized: "送るものが見つかりません。")
            return
        }
        if !isSend {
            guard isFolder(hostURL) else {
                error = String(localized: "保存先のフォルダが見つかりません。")
                return
            }
            // No overwriting on the Mac: scp would write through a link there, or onto the source.
            guard !FileTransfer.hostItemExists(hostURL.appendingPathComponent(plan.name)) else {
                error = String(localized: "保存先に「\(plan.name)」がすでにあります。別の保存先を選ぶか、先に移動してください。")
                return
            }
        }
        if let agentPlan, !model.agentHost.vmJobs.isFetchTargetCurrent(agentPlan) {
            model.agentHost.vmJobs.refuseFetch(agentPlan, "the VM was replaced, or the request ended, before the fetch")
            return
        }
        checking = true
        checkTask = Task {
            defer { checking = false }
            guard let client = model.client else { return }
            let shares = model.foldersGuestsCanWrite
            let search = Task.detached { [isSend] in isSend ? FileTransfer.reaches(shares, from: hostURL) : FileTransfer.isInside(shares, folder: hostURL) }
            let reaches = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
            guard !Task.isCancelled else { return }
            if reaches {
                error = isSend
                    ? String(localized: "実行中の仮想マシンが書き込める共有フォルダが関わるので、送れません（送っているあいだに、ゲストが別のファイルにすり替えられます）。共有していないフォルダに複製してから送ってください。")
                    : String(localized: "実行中の仮想マシンが書き込める共有フォルダには保存できません（ゲストが保存先をすり替えられます）。別の保存先を選んでください。")
                return
            }
            let probe: FileTransfer.GuestProbe
            do {
                probe = try await client.probeGuest(in: plan.instance, path: plan.guestPath, itemName: isSend ? plan.name : nil)
            } catch {
                if !Task.isCancelled { self.error = String(localized: "ゲストを確かめられませんでした: \(error.localizedDescription)") }
                return
            }
            guard !Task.isCancelled else { return }
            if let agentPlan, !model.agentHost.vmJobs.isFetchTargetCurrent(agentPlan) {
                model.agentHost.vmJobs.refuseFetch(agentPlan, "the VM was replaced, or the request ended, before the fetch")
                return
            }
            if let message = refusal(probe, plan) {
                // An AI's fetch: the person can't change the path, so the request ends with why.
                if let agentPlan {
                    model.agentHost.vmJobs.refuseFetch(agentPlan, probe.state == .missing ? "no such file in the guest"
                                                       : "the file is in a folder shared with the Mac (read it there)")
                    model.alert = AppModel.AlertMessage(title: String(localized: "AI の依頼のファイルを取り出せません"), message: message)
                    return
                }
                error = message
                return
            }
            var links: (paths: [String], more: Bool) = ([], false)
            if isSend {
                let scan = Task.detached { FileTransfer.symlinks(in: plan.hostURL) }
                links = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            }
            guard !Task.isCancelled else { return }
            let overwrites = probe.state == .exists
            if overwrites || !links.paths.isEmpty {
                confirmation = Confirmation(plan: plan, overwrites: overwrites, links: links.paths, moreLinks: links.more)
            } else {
                begin(plan)
            }
        }
    }

    /// Why the guest's answer stops the copy, if it does.
    private func refusal(_ probe: FileTransfer.GuestProbe, _ plan: TransferPlan) -> String? {
        switch probe.state {
        case .folderMissing: return String(localized: "ゲストにフォルダ「\(plan.guestPath)」がありません。")
        case .missing: return String(localized: "ゲストに「\(plan.guestPath)」がありません。")
        case .link: return String(localized: "ゲストの「\(plan.destination)」はシンボリックリンクです。リンク先に書き込まないように、別の送り先を選んでください。")
        case .free, .exists, .found: break
        }
        let mounts = model.shareMountPoints(plan.instance)
        let real = probe.realPath ?? ""
        let touches = isSend
            // A send may merge into an existing folder, so a share below it counts too.
            ? FileTransfer.touchesShare(FileTransfer.guestDestination(folder: real, name: plan.name), mountPoints: mounts, orContains: true)
            : FileTransfer.touchesShare(real, mountPoints: mounts, orContains: true)
        if touches {
            return String(localized: "Mac と共有しているフォルダが関わるので、ここでは扱いません。共有フォルダの中身は Finder で直接コピーしてください。")
        }
        return nil
    }

    private func begin(_ plan: TransferPlan) {
        if let agentPlan {
            // Allowed here; the copy's output takes this sheet's place.
            if case .failure(.invalid(let message)) = model.agentHost.vmJobs.startFetch(agentPlan, plan) { error = message }
            return
        }
        if let started = model.startTransfer(plan) {
            run = started
        } else {
            error = model.transferBlocker(plan.instance) ?? String(localized: "開始できませんでした。")
        }
    }

    private var confirmationTitle: String {
        guard let c = confirmation else { return "" }
        if c.overwrites {
            return String(localized: "「\(c.plan.destination)」はゲストにすでにあります。上書きしますか？")
        }
        return String(localized: "シンボリックリンクの先の中身を送ります。送りますか？")
    }

    private func confirmButton(_ c: Confirmation) -> String {
        if c.overwrites { return String(localized: "上書きして送る") }
        return String(localized: "送る")
    }

    private func confirmationMessage(_ c: Confirmation) -> String {
        var parts: [String] = []
        if c.overwrites {
            parts.append(String(localized: "同じ名前のファイルは置き換わります。フォルダの場合、送り先にだけあるファイルは残ります。"))
        }
        if !c.links.isEmpty {
            let count = c.moreLinks ? String(localized: "\(c.links.count) 個以上") : String(localized: "\(c.links.count) 個")
            parts.append(String(localized: "送るフォルダにシンボリックリンクが \(count) あります。リンクではなく、リンク先の中身を送ります。")
                         + "\n" + c.links.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }
}
