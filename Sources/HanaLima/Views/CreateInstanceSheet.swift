import LimaKit
import NetworkKit
import SwiftUI

struct CreateInstanceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var template = "ubuntu-lts"
    @State private var source: Source = Self.initialSource
    @State private var isoURL: URL?

    /// Where the OS comes from: one of Lima's templates (a cloud image), or an installer ISO
    /// that HanaLima runs itself into a blank disk (docs/07).
    private enum Source: Hashable {
        case template, iso
    }

    private static var initialSource: Source {
        #if DEBUG
        if DebugSnapshot.env["HANALIMA_SNAPSHOT_CREATE"] == "iso" { return .iso }
        #endif
        return .template
    }
    /// HanaLima's own driver by default (docs/09); VZ and QEMU stay a click away.
    @State private var vmType: CreateOptions.VMType = AppModel.hasDriver ? .hanalima : .vz
    @State private var cpus = min(4, HostInfo.cpuCount)
    @State private var memoryGiB = min(4, HostInfo.memoryGiB)
    @State private var diskGiB = 100
    @State private var extraNIC: ExtraNIC = .none
    /// HanaLima's driver only: no Lima user-mode network on NIC 0 (`vmOpts.hanalima.usernet: false`).
    @State private var isolated = false
    /// The isolation preset: the driver, no NIC 0, no home share, and only guest-only networks
    /// as NIC 1 (one toggle for the whole arrangement).
    @State private var isolationPreset = false
    /// With the preset: keep NIC 0 for the first boot so the guest can fetch the vsock SSH
    /// relay (Alpine, older systemd); HanaLima removes it after the first stop.
    @State private var prepareFirstBoot = false
    #if DEBUG
    /// `HANALIMA_SNAPSHOT_CREATE=isolated` opens the sheet with the isolation preset on.
    private static var initialIsolationPreset: Bool { DebugSnapshot.env["HANALIMA_SNAPSHOT_CREATE"] == "isolated" }
    #else
    private static var initialIsolationPreset: Bool { false }
    #endif

    /// The optional second NIC offered at creation time (more can be added in Settings).
    private enum ExtraNIC: Hashable {
        case none
        case vzNAT
        case virtual(String)
    }
    @State private var rosetta = false
    /// QEMU only: the guest's CPU, the Mac's own unless another is chosen (then emulated).
    @State private var arch = CreateOptions.Arch.host
    @State private var startAfterCreate = true
    /// The group the new VM goes into (docs/12); "" for none.
    @State private var group = ""
    @State private var shareHome = true
    @State private var workFolder: URL?
    @State private var workFolderWritable = true
    @State private var diskOnOtherDrive = false
    @State private var diskFolder: URL? = ExternalFolderPicker.lastFolder

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("基本") {
                    TextField("名前", text: $name, prompt: Text(suggestedName))
                    if let nameError {
                        Text(nameError).font(.caption).foregroundStyle(.red)
                    }
                    if !model.groupLayout.groups.isEmpty {
                        Picker("グループ", selection: $group) {
                            Text("なし").tag("")
                            ForEach(model.groupLayout.groups.map(\.name), id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Picker("作成元", selection: $source) {
                        Text("テンプレート").tag(Source.template)
                        Text("インストーラーの ISO").tag(Source.iso)
                    }
                    .pickerStyle(.segmented)
                    if source == .template {
                        Picker("テンプレート", selection: $template) {
                            if templateGroups.isEmpty {
                                Text(verbatim: "Ubuntu LTS").tag("ubuntu-lts")
                            }
                            ForEach(templateGroups) { group in
                                Section(group.title) {
                                    ForEach(group.templates) { Text($0.displayName).tag($0.name) }
                                }
                            }
                        }
                        LabeledContent("Lima のテンプレート") {
                            Text(verbatim: "template:\(template)").monospaced().textSelection(.enabled)
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    } else {
                        LabeledContent("ISO") {
                            HStack {
                                Text(isoURL?.lastPathComponent ?? String(localized: "未選択"))
                                    .foregroundStyle(isoURL == nil ? .secondary : .primary)
                                    .lineLimit(1).truncationMode(.middle)
                                    .help(isoURL?.path ?? "")
                                Button("選択…") { chooseISO() }
                            }
                        }
                        Text("Linux のインストーラー（arm64）の ISO から、空のディスクに OS を入れます。作成したあと、インストーラーの画面が開きます。インストールが終わると、ほかの仮想マシンと同じように使えます。Ubuntu Server 26.04 で確認済みです。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Picker("仮想化方式", selection: $vmType) {
                        if AppModel.hasDriver {
                            Text("HanaLima のドライバー（VZ）").tag(CreateOptions.VMType.hanalima)
                        }
                        Text("VZ（Lima）").tag(CreateOptions.VMType.vz)
                        Text("QEMU").tag(CreateOptions.VMType.qemu)
                    }
                    .disabled(source == .iso)
                    if vmType == .qemu {
                        Picker("アーキテクチャ", selection: $arch) {
                            ForEach(CreateOptions.Arch.allCases) { a in
                                Text(a == .host ? "\(a.rawValue)（この Mac と同じ）" : "\(a.rawValue)（エミュレーション）").tag(a)
                            }
                        }
                        if arch != .host {
                            Text("CPU をソフトウェアで再現するので、起動に数分かかり、処理の速さも数分の 1 から十数分の 1 になります。Homebrew の QEMU が要ります（brew install qemu）。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if vmType == .hanalima {
                        Text("Lima の VZ の代わりに HanaLima 自身が Virtualization.framework で動かします。画面を閉じて開き直せ、コンソールタブでシリアルコンソールが使え、隔離した仮想マシンも作れます。ターミナルの limactl からも使えます（HanaLima がドライバーを Lima の置き場所に写します）。HanaLima を入れていない Mac では起動できません。VZ に戻すのは設定タブで 1 手順です。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("ハードウェア") {
                    Stepper(value: $cpus, in: 1...HostInfo.cpuCount) {
                        LabeledContent("仮想 CPU") { Text("\(cpus) コア") }
                    }
                    Stepper(value: $memoryGiB, in: 1...HostInfo.memoryGiB) {
                        LabeledContent("メモリ", value: "\(memoryGiB) GiB")
                    }
                    if memoryGiB > HostInfo.memoryGiB / 2 {
                        Text("ホストの物理メモリ (\(HostInfo.memoryGiB) GiB) の半分を超えています。")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Stepper(value: $diskGiB, in: 10...4096, step: 10) {
                        LabeledContent("ディスク", value: "\(diskGiB) GiB")
                    }
                    Text("ディスクはスパースファイルなので、実際に使用した分だけホストの容量を消費します。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("ネットワーク") {
                    if vmType == .hanalima {
                        Toggle(isOn: Binding(get: { !isolated }, set: { isolated = !$0 })) {
                            Text("NIC 0: Lima のユーザーモード NAT")
                            Text(isolated
                                 ? "外します（隔離）。仮想マシンから届くのは NIC 1 の先だけです。NIC 1 がなければ何にも届かず、ホストオンリーならそのサブネットだけ、NAT のネットワークを選べばそこからは出られます。Mac の 127.0.0.1 には届きません。SSH とゲストエージェントは vsock を通ります。systemd 256 以降のゲスト（Ubuntu 24.10 以降、Fedora 41 以降）はそのまま届きます。Alpine や古い systemd のゲストは、先に NIC 0 を付けて一度起動してください（HanaLima が socat を入れて vsock の経路を作ります）。網のない VM では apt・dnf が使えないので、プロビジョニングは入れません。"
                                 : "Lima と同じ、インターネットと Mac の 127.0.0.1 に届く NIC です。外すと、仮想マシンをホストから切り離せます。")
                        }
                    } else {
                        LabeledContent("NIC 0") { Text("ユーザーモード NAT（常に有効）") }
                    }
                    Picker("NIC 1", selection: $extraNIC) {
                        Text("なし").tag(ExtraNIC.none)
                        ForEach(model.virtualNetworks.filter { !isolationPreset || $0.servesGuestDHCP }) { n in
                            Text(n.menuDescription)
                                .tag(ExtraNIC.virtual(n.name))
                        }
                        if vmType == .vz || (vmType == .hanalima && !isolated) {
                            Text("vzNAT（NAT・サブネット指定不可）").tag(ExtraNIC.vzNAT)
                        }
                    }
                    Text(model.virtualNetworks.isEmpty
                         ? "サイドバーの「仮想ネットワーク」でネットワークを作ると、ここで選べるようになります。"
                         : "ホストや他の VM から到達できる IP アドレスが割り当てられます。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Picker("保存場所", selection: $diskOnOtherDrive) {
                        Text("この Mac").tag(false)
                        Text("外付けドライブなど").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .disabled(source == .iso)
                    if diskOnOtherDrive {
                        ExternalFolderPicker(folder: $diskFolder, check: diskCheck)
                    }
                } header: {
                    Text("ディスク")
                } footer: {
                    Text(source == .iso
                         ? "ISO からの作成では、ディスクはまず Mac の中に作ります。インストールが終わったあと、「設定」タブから外付けドライブなどへ移せます。"
                         : diskOnOtherDrive
                         ? "作成したあと、最初の起動の前にディスクを移します（作成の途中は、いったん Mac の中に作ります）。ドライブを外しているあいだは起動できません。"
                         : "一時的に使う仮想マシンなら、ディスクを外付けドライブに置いて Mac の空き容量を節約できます。あとから「設定」タブで移すこともできます。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Toggle("ホームフォルダを共有（読み取り専用）", isOn: $shareHome)
                    if !shareHome {
                        LabeledContent("作業フォルダ") {
                            HStack {
                                Text(workFolder.map { $0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }
                                     ?? String(localized: "なし"))
                                    .foregroundStyle(workFolder == nil ? .secondary : .primary)
                                    .lineLimit(1).truncationMode(.middle)
                                    .help(workFolder?.path ?? "")
                                if workFolder != nil {
                                    Button("外す") { workFolder = nil }
                                }
                                Button("選択…") { chooseWorkFolder() }
                            }
                        }
                        if workFolder != nil {
                            Toggle("仮想マシンからの書き込みを許可", isOn: $workFolderWritable)
                        }
                        if let workFolderError {
                            Text(workFolderError).font(.caption).foregroundStyle(.red)
                        }
                    }
                } header: {
                    Text("Mac との共有")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                    Text(shareHome
                         ? "仮想マシンから Mac のホームフォルダ（~/.ssh などの認証情報を含む）を読めます。AI のエージェントなど、信頼しきれないものを動かすならオフにしてください。"
                         : workFolder == nil
                         ? "Mac のファイルは仮想マシンから見えません。作業フォルダを選ぶと、そのフォルダだけを共有します（あとから「設定」タブの共有フォルダでも追加できます）。"
                         : "仮想マシンから見えるのは作業フォルダだけで、仮想マシンの中でも同じパスにあります。ホームフォルダのほかの場所は見えません。")
                        .font(.caption).foregroundStyle(.secondary)
                    if !shareHome && !isolated {
                        // Lima's user-mode network can't be turned off except by HanaLima's own
                        // driver; its gateway reaches the Mac's loopback (see docs/06).
                        Text(vmType == .hanalima
                             ? "ファイルは見えなくなりますが、ネットワークは別です。仮想マシンからは、インターネットや LAN のほか、Mac の 127.0.0.1 で動いているサービスにも届きます。切り離すには、上の「NIC 0」を外してください。"
                             : "ファイルは見えなくなりますが、ネットワークは別です。仮想マシンからは、インターネットや LAN のほか、Mac の 127.0.0.1 で動いているサービス（開発用のサーバーやデータベースなど）にも届きます（Lima の仕様。HanaLima のドライバーなら NIC 0 を外せます）。")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    }
                }

                if AppModel.hasDriver, source == .template {
                    Section {
                        Toggle("隔離した仮想マシンとして作る", isOn: $isolationPreset)
                        if isolationPreset {
                            Toggle("最初の 1 回だけ NIC 0 を付けて起動する", isOn: $prepareFirstBoot)
                        }
                    } header: {
                        Text("隔離")
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(isolationPreset
                                 ? "HanaLima のドライバーで、Lima の NIC 0 もホームフォルダの共有も無しで作ります。NIC 1 にはゲスト専用ネットワークだけを選べます（隔離した仮想マシン同士をつなぐ用途）。Mac の 127.0.0.1、LAN、インターネットには届きません。SSH とゲストエージェントは vsock です。"
                                 : "信用しきれないものを動かす仮想マシン向けの、まとめて設定するスイッチです。オンにすると、仮想化方式・NIC 0・共有フォルダ・NIC 1 の候補が隔離の構成になります（あとから個別に変えられます）。")
                                .font(.caption).foregroundStyle(.secondary)
                            if isolationPreset {
                                Text(prepareFirstBoot
                                     ? "最初の起動だけ NIC 0 を付け、停止したら HanaLima が自動で外します。Alpine や systemd 256 より古いゲスト（Ubuntu 24.04 など）は、この 1 回で vsock の SSH 中継（socat）とプロビジョニングを入れられます。"
                                     : "systemd 256 以降のゲスト（Ubuntu 24.10 以降、Fedora 41 以降）は最初から届きます。Alpine や古い systemd のゲストは「最初の 1 回だけ NIC 0 を付けて起動する」をオンにしてください。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section("オプション") {
                    if HostInfo.isAppleSilicon {
                        Toggle("Rosetta で x86_64 バイナリを実行", isOn: $rosetta)
                            .disabled(vmType != .vz && vmType != .hanalima)
                    }
                    Toggle(source == .iso ? "作成後にインストーラーを開く" : "作成後すぐに起動", isOn: $startAfterCreate)
                }

                Section("実行されるコマンド") {
                    Text(commandPreview)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("作成") {
                    model.create(options, startAfterCreate: startAfterCreate,
                                 diskFolder: diskOnOtherDrive ? diskFolder : nil,
                                 installISO: source == .iso ? isoURL : nil,
                                 isolated: isolationPreset, isolateAfterFirstBoot: isolationPreset && prepareFirstBoot,
                                 group: group.isEmpty ? nil : group)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(nameError != nil || !diskPlaceOK || (!shareHome && workFolderError != nil)
                          || (source == .iso && isoURL == nil))
            }
            .padding()
        }
        .frame(width: 560, height: 720)
        .onChange(of: vmType) { _, new in
            if extraNIC == .vzNAT, new != .vz, new != .hanalima { extraNIC = .none }
            if new != .hanalima { isolated = false; isolationPreset = false }
            if new != .vz, new != .hanalima { rosetta = false }
            if new != .qemu { arch = .host }
        }
        .onAppear {
            if Self.initialIsolationPreset { isolationPreset = true }
            // The selected group, or the selected VM's group.
            switch model.selection {
            case .group(let g): group = model.groupLayout.index(ofGroup: g).map { model.groupLayout.groups[$0].name } ?? ""
            case .instance(let vm): group = model.groupName(of: vm) ?? ""
            default: break
            }
        }
        .onChange(of: isolationPreset) { _, on in
            if on {
                vmType = .hanalima
                isolated = true
                shareHome = false
                rosetta = false
                if case .virtual(let name) = extraNIC, model.virtualNetworks.first(where: { $0.name == name })?.servesGuestDHCP != true { extraNIC = .none }
                if extraNIC == .vzNAT { extraNIC = .none }
            } else {
                prepareFirstBoot = false
            }
        }
        .onChange(of: isolated) { _, on in
            // An isolated VM with vzNAT would reach the internet after all; keep that a choice
            // made in the Settings tab, not by accident here.
            if on, extraNIC == .vzNAT { extraNIC = .none }
        }
        .onChange(of: source) { _, new in
            // The installer runs on Virtualization.framework and writes ~/.lima/<name>/disk.
            if new == .iso {
                vmType = .vz
                diskOnOtherDrive = false
            }
        }
    }

    private func chooseISO() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.diskImage, .data]
        panel.prompt = String(localized: "選択")
        panel.message = String(localized: "インストーラーの ISO（arm64）を選んでください。")
        panel.directoryURL = isoURL?.deletingLastPathComponent() ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        if panel.runModal() == .OK, let url = panel.url { isoURL = url }
    }

    // MARK: -

    private var effectiveName: String { name.isEmpty ? suggestedName : name }

    /// Template name minus any directory prefix, de-duplicated against existing instances.
    private var suggestedName: String {
        let base = source == .iso
            ? isoURL.map(InstallSupport.suggestedName(for:)) ?? "custom"
            : template == "default" ? "default" : (template.split(separator: "/").last.map(String.init) ?? template)
        let taken = Set(model.sidebarNames)
        if !taken.contains(base) { return base }
        var i = 2
        while taken.contains("\(base)-\(i)") { i += 1 }
        return "\(base)-\(i)"
    }

    private var nameError: String? {
        let n = effectiveName
        if !CreateOptions.isValidName(n) {
            return String(localized: "英数字と . _ - が使えます（記号は連続不可、先頭と末尾は英数字）。")
        }
        if model.sidebarNames.contains(n) { return String(localized: "「\(n)」は既に存在します。") }
        return nil
    }

    private var templateGroups: [TemplateGroup] { TemplateCatalog.groups(model.templates) }

    /// The disk doesn't exist yet, so only the place is checked (volume, format, folder name).
    private var diskCheck: ExternalDisk.DestinationCheck? {
        diskFolder.map {
            ExternalDisk.check(folder: $0, instanceDir: LimaNetworks.limaHome.appending(path: effectiveName),
                               name: effectiveName, required: 0)
        }
    }

    private var diskPlaceOK: Bool { !diskOnOtherDrive || diskCheck?.isOK == true }

    private var options: CreateOptions {
        CreateOptions(
            name: effectiveName,
            template: source == .iso ? "default" : template,
            cpus: cpus,
            memoryGiB: Double(memoryGiB),
            diskGiB: Double(diskGiB),
            vmType: vmType,
            networks: extraNIC == .vzNAT ? ["vzNAT"] : [],
            rosetta: rosetta,
            mountNone: !shareHome,
            mountOnly: shareHome ? [] : workFolderMount,
            setExpressions: (source == .iso ? InstallSupport.createExpressions : []) + virtualNetworkExpression
                + (isolated && !(isolationPreset && prepareFirstBoot) ? [CreateOptions.withoutUsernet] : [])
                // Written, not left to Lima's default.yaml: the clipboard is opted into per VM afterwards.
                + (isolationPreset ? [".vmOpts.hanalima.clipboard = false"] : []),
            // With QEMU the picker always decides: a template may name its own (windows-2025 is
            // x86_64), which would otherwise win while the picker said "same as this Mac".
            arch: vmType == .qemu ? arch : nil)
    }

    /// The work folder as a `--mount-only` value: `<path>` or `<path>:w`.
    private var workFolderMount: [String] {
        guard let workFolder, workFolderError == nil else { return [] }
        return [workFolder.path + (workFolderWritable ? ":w" : "")]
    }

    /// Why the folder can't be passed to Lima, or nil.
    private var workFolderError: String? {
        guard let workFolder, !CreateOptions.canMountOnly(workFolder.path) else { return nil }
        return String(localized: "パスに「:」「,」「\"」「{{」、バックスラッシュ、制御文字を含むフォルダは選べません。")
    }

    private func chooseWorkFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "選択")
        panel.message = String(localized: "仮想マシンと共有するフォルダを選んでください。仮想マシンから見えるのは、このフォルダだけになります。")
        panel.directoryURL = workFolder ?? URL(filePath: NSHomeDirectory())
        if panel.runModal() == .OK, let url = panel.url { workFolder = url }
    }

    private var virtualNetworkExpression: [String] {
        guard case .virtual(let name) = extraNIC,
              let net = model.virtualNetworks.first(where: { $0.name == name }) else { return [] }
        let entry = JSONValue.object(["socket": .string(net.socketPath)])
        return [".networks += [\(entry.yqText)]"]
    }

    private var commandPreview: String {
        (["limactl"] + options.arguments).joined(separator: " ")
    }
}

enum HostInfo {
    static let cpuCount = ProcessInfo.processInfo.activeProcessorCount
    static let memoryGiB = Int(ProcessInfo.processInfo.physicalMemory >> 30)
    static let isAppleSilicon: Bool = {
        #if arch(arm64)
        true
        #else
        false
        #endif
    }()
}
