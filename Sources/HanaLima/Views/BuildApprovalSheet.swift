import AgentKit
import SwiftUI

/// AI asks to delete what it made, or to build something that needs the person's say (more
/// memory than the Mac has, say) (docs/14 §6.1).
struct BuildApprovalSheet: View {
    @Environment(AppModel.self) private var model
    let request: BuildJobs.ApprovalRequest
    /// The boot scripts read to the end: "job VM".
    @State private var read: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            Form {
                switch request.kind {
                case .delete(let vms, _, let networks, let wireless):
                    Section {
                        ForEach(vms, id: \.self) { Label($0, systemImage: "desktopcomputer") }
                        ForEach(networks.keys.sorted(), id: \.self) { Label($0, systemImage: "network") }
                        ForEach(wireless) { Label($0.name, systemImage: "wifi") }
                    } header: {
                        Text("AI が削除を求めています")
                    } footer: {
                        Text("MCP で作った仮想マシンとネットワークです。仮想マシンはディスクとスナップショットも消え、元に戻せません。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                case .build(_, let plan):
                    Section {
                        ForEach(plan.networks.map(\.network.name), id: \.self) { Label($0, systemImage: "network") }
                        ForEach(plan.wireless.map(\.name), id: \.self) { Label($0, systemImage: "wifi") }
                        ForEach(plan.vms.map(\.name), id: \.self) { Label($0, systemImage: "desktopcomputer") }
                    } header: {
                        Text("AI が構築を求めています")
                    }
                    Section("確認が要る理由") {
                        let nic0 = created(plan).filter(\.startsWithUsernet).map(\.name)
                        if !nic0.isEmpty {
                            Text("\(nic0.joined(separator: ", ")) に NIC 0（Lima のユーザーモードネットワーク）を付けます。ゲストのプログラムから、この Mac の 127.0.0.1 で動いているサービス、LAN、インターネットに届きます。作ったあとの AI の操作では、確認を求めません。")
                        }
                        ForEach(plan.vms.filter { $0.action == .create && $0.provision.contains(.consoleLogin) }.map(\.name), id: \.self) { name in
                            Text("\(name): プロビジョニングの例「コンソールに自動ログイン（画面・シリアル）」を入れます。画面やシリアルコンソールを開ける人は、パスワードなしでこのユーザーのシェル（sudo 可）を使えます。")
                        }
                        ForEach(plan.networks.filter(\.theUsers).map(\.network.name), id: \.self) { network in
                            let names = (plan.vms.filter { vm in vm.nics.contains { $0.network == network } } + plan.stations(on: network)).map(\.name)
                            if !names.isEmpty {
                                let ways = created(plan).filter { names.contains($0.name) && $0.startsWithUsernet }.map(\.name)
                                if !ways.isEmpty {
                                    Label("\(ways.joined(separator: ", ")) には NIC 0 も付くので、「\(network)」にいる仮想マシンの外への通り道になりえます。", systemImage: "exclamationmark.triangle")
                                        .foregroundStyle(.orange)
                                }
                                Text("\(names.joined(separator: ", ")) を、あなたのゲスト専用ネットワーク「\(network)」に DHCP でつなぎます。そのネットワークにいるほかの仮想マシンと通信できるようになります。ネットワークの設定は変えません。")
                            }
                        }
                        ForEach(plan.approvals.filter { !$0.hasPrefix("consoleLogin on ") && !$0.hasPrefix("connect ") && !$0.hasPrefix("NIC 0 on ") }, id: \.self) { Text(verbatim: $0) }
                    }
                    ForEach(created(plan), id: \.name) { vm in
                        Section { details(vm, in: plan) } header: { Text(verbatim: vm.name) }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if isUnread { ScriptReview.UnreadNote() }
                Spacer()
                Button("許可しない", role: .cancel) { model.agentHost.buildJobs.deny(request) }
                    .keyboardShortcut(.cancelAction)
                Group {
                    switch request.kind {
                    case .delete: Button("削除する", role: .destructive) { model.agentHost.buildJobs.approve(request) }
                    case .build: Button("構築する") { model.agentHost.buildJobs.approve(request) }
                        .disabled(isUnread)
                    }
                }
                .approvalPause(request.jobID)
            }
            .padding()
        }
        .frame(width: 520, height: min(260 + 34 * CGFloat(rows), 640))
    }

    private var isUnread: Bool {
        guard case .build(_, let plan) = request.kind else { return false }
        return created(plan).contains { vm in vm.bootScript.map(ScriptReview.needsTick) == true && !read.contains(key(vm)) }
    }
    private func created(_ plan: TopologyPlan) -> [TopologyPlan.PlannedVM] { plan.vms.filter { $0.action == .create } }
    private func key(_ vm: TopologyPlan.PlannedVM) -> String { "\(request.jobID) \(vm.name)" }

    /// What the VM reaches, is reached by, and runs as root.
    @ViewBuilder private func details(_ vm: TopologyPlan.PlannedVM, in plan: TopologyPlan) -> some View {
        LabeledContent("NIC 0") {
            Text(vm.keepsUsernet ? "あり（Mac の 127.0.0.1、LAN、インターネットに届く）"
                 : vm.startsWithUsernet ? "最初の起動だけあり（そのあと外す）" : "なし")
        }
        if !vm.nics.isEmpty {
            LabeledContent("ネットワーク") { Text(verbatim: vm.nics.map(\.network).joined(separator: ", ")) }
        }
        if !vm.portForwards.isEmpty {
            LabeledContent("ポート転送") {
                Text(verbatim: vm.portForwards.map { "127.0.0.1:\($0.hostPort) → \($0.guestPort)" }.joined(separator: ", "))
            }
        }
        if let allow = vm.gatewayAllow {
            LabeledContent("ゲートウェイが外へ通す先") { Text(verbatim: VisibleText.escaped(allow.joined(separator: ", "))) }
        }
        if let script = vm.bootScript {
            Text("起動のたびに root で実行するスクリプト").foregroundStyle(.secondary)
            ScriptReview(script: script, isRead: Binding(get: { read.contains(key(vm)) },
                                                         set: { on in if on { read.insert(key(vm)) } else { read.remove(key(vm)) } }))
        }
    }

    private var rows: Int {
        switch request.kind {
        case .delete(let vms, _, let networks, let wireless): vms.count + networks.count + wireless.count
        case .build(_, let plan): plan.networks.count + plan.wireless.count + plan.vms.count + 2 * plan.approvals.count
            + created(plan).reduce(0) { $0 + 3 + ($1.bootScript == nil ? 0 : 7) }
        }
    }
}
