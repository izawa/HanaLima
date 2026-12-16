import LimaKit
import SwiftUI

/// Exporting a stopped VM to one file: what goes into it, what doesn't, and what the receiver gets.
struct ExportInstanceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let name: String
    @State private var manifest: VMArchive.Manifest?
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Text("「\(name)」を書き出す").font(.headline)
                    Text("ディスクと起動の設定を 1 つのファイルにまとめます。このファイルを、この Mac か別の Mac の HanaLima で読み込むと、新しい仮想マシンになります。「\(name)」は変わりません。")
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let manifest {
                    Section("ファイルに入るもの") {
                        LabeledContent("ディスク", value: String(localized: "\(Formatting.fileSize(manifest.diskAllocated))（容量 \(Formatting.bytes(manifest.diskCapacity))）"))
                        LabeledContent("CPU とメモリ", value: String(localized: "\(manifest.cpus) コア、\(Formatting.bytes(manifest.memory))"))
                        LabeledContent("ゲストのユーザー", value: manifest.user.name)
                        Text("ファイルは圧縮するので、ディスクの使用量より小さくなります。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("渡す前に確かめること") {
                    Label("ディスクの中身は、そのまま相手に渡ります。ゲストに置いた鍵、トークン、履歴、消したファイルの一部も含まれます。暗号化はしません。",
                          systemImage: "exclamationmark.triangle")
                    Label("この Mac の Lima の公開鍵がゲストに残ります。読み込んだ仮想マシンにこの Mac から届けば、この Mac の利用者は SSH で入れます。",
                          systemImage: "key")
                }
                .font(.callout)
                Section("ファイルに入らないもの") {
                    Label(omittedText, systemImage: "minus.circle")
                }
                .font(.callout)
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let reason = model.exportBlocker(name) ?? problem, !reason.isEmpty {
                    Text(reason).font(.caption).foregroundStyle(.red)
                }
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("書き出し先を選ぶ…") {
                    dismiss()
                    model.chooseExportDestination(for: name)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(manifest == nil || model.exportBlocker(name) != nil)
            }
            .padding()
        }
        .frame(width: 560, height: 560)
        .task {
            do { manifest = try await model.exportManifest(name) } catch { problem = AppModel.archiveText(error) }
        }
    }

    private var omittedText: String {
        String(localized: "ネットワークの NIC（NIC 0 を除く）、固定 IP、共有フォルダ、ポート転送、プロビジョニング、スナップショット、メモ、グループ、ログイン時の自動起動、削除の禁止は入りません。読み込んだあとで設定し直します。")
    }
}

/// Importing an exported file as a new VM: its name, what the file says, and what to set up again.
struct ImportInstanceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: ImportRequest
    @State private var name = ""

    var body: some View {
        let m = request.manifest
        VStack(spacing: 0) {
            Form {
                Section {
                    Text("仮想マシンを読み込む").font(.headline)
                    Text("「\(request.archive.lastPathComponent)」から新しい仮想マシンを作ります。読み込んだあと、起動はしません。")
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    TextField("名前", text: $name, prompt: Text(suggestedName))
                    if let nameError {
                        Text(nameError).font(.caption).foregroundStyle(.red)
                    }
                }
                Section("ファイルの内容") {
                    LabeledContent("書き出したときの名前", value: m.name)
                    LabeledContent("書き出した日時", value: m.exportedAt.formatted(date: .abbreviated, time: .shortened))
                    if let os = m.observedOS ?? m.creationImage { LabeledContent("OS", value: os) }
                    LabeledContent("仮想化方式", value: m.vmType == "hanalima" ? String(localized: "HanaLima のドライバー") : "Lima vz")
                    LabeledContent("CPU とメモリ", value: String(localized: "\(m.cpus) コア、\(Formatting.bytes(m.memory))"))
                    LabeledContent("ディスク", value: String(localized: "\(Formatting.fileSize(m.diskAllocated))（容量 \(Formatting.bytes(m.diskCapacity))）"))
                    LabeledContent("ゲストのユーザー", value: m.user.name)
                    LabeledContent("書き出した環境", value: String(localized: "HanaLima \(m.producer.hanalima)、Lima \(m.producer.lima)、macOS \(m.producer.macOS)"))
                }
                Section("読み込む前に確かめること") {
                    Label("信頼できる相手から受け取ったファイルだけを読み込んでください。ディスクの中のソフトウェアは、起動するとそのまま動きます。",
                          systemImage: "exclamationmark.triangle")
                    Label("書き出した Mac の公開鍵とゲストの SSH のホスト鍵が、ゲストに残っています。書き出した Mac からこの仮想マシンに届けば、その利用者は SSH で入れます。要らなければ、起動したあとでゲストの authorized_keys から消してください。",
                          systemImage: "key")
                    if !m.usernet {
                        Label("NIC 0 の無い（隔離した）仮想マシンです。読み込んだあとも NIC 0 は付きません。", systemImage: "lock.shield")
                    }
                    if let omitted = omittedText(m.omitted) {
                        Label(omitted, systemImage: "minus.circle")
                    }
                }
                .font(.callout)
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("読み込む") {
                    model.importVM(request, as: effectiveName)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(nameError != nil)
            }
            .padding()
        }
        .frame(width: 560, height: 640)
    }

    private var suggestedName: String { model.suggestedImportName(request.manifest) }
    private var effectiveName: String { name.isEmpty ? suggestedName : name }
    private var nameError: String? { model.importNameProblem(effectiveName) }

    /// The settings the exported VM had that didn't travel, or nil if it had none of them.
    private func omittedText(_ o: VMArchive.Manifest.Omitted) -> String? {
        var parts: [String] = []
        if o.networks > 0 { parts.append(String(localized: "NIC \(o.networks) 個")) }
        if o.mounts > 0 { parts.append(String(localized: "共有フォルダ \(o.mounts) 個")) }
        if o.portForwards > 0 { parts.append(String(localized: "ポート転送 \(o.portForwards) 個")) }
        if o.provision > 0 { parts.append(String(localized: "プロビジョニング \(o.provision) 個")) }
        if o.snapshots > 0 { parts.append(String(localized: "スナップショット \(o.snapshots) 個")) }
        guard !parts.isEmpty else { return nil }
        return String(localized: "元の仮想マシンにあった次の設定は入っていません: \(parts.formatted(.list(type: .and)))。要るものは、読み込んだあとで設定し直してください。")
    }
}
