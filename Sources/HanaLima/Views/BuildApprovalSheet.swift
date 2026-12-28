import SwiftUI

/// AI asks to delete what it made, or to build something that needs the person's say (more
/// memory than the Mac has, say) (docs/14 §6.1).
struct BuildApprovalSheet: View {
    @Environment(AppModel.self) private var model
    let request: BuildJobs.ApprovalRequest

    var body: some View {
        VStack(spacing: 0) {
            Form {
                switch request.kind {
                case .delete(let vms, _, let networks, let wireless):
                    Section {
                        ForEach(vms, id: \.self) { Label($0, systemImage: "desktopcomputer") }
                        ForEach(networks, id: \.self) { Label($0, systemImage: "network") }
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
                        ForEach(plan.vms.filter { $0.action == .create && $0.provision.contains(.consoleLogin) }.map(\.name), id: \.self) { name in
                            Text("\(name): プロビジョニングの例「コンソールに自動ログイン（画面・シリアル）」を入れます。画面やシリアルコンソールを開ける人は、パスワードなしでこのユーザーのシェル（sudo 可）を使えます。")
                        }
                        ForEach(plan.networks.filter(\.theUsers).map(\.network.name), id: \.self) { network in
                            let names = (plan.vms.filter { vm in vm.nics.contains { $0.network == network } } + plan.stations(on: network)).map(\.name)
                            if !names.isEmpty {
                                Text("\(names.joined(separator: ", ")) を、あなたのゲスト専用ネットワーク「\(network)」に DHCP でつなぎます。そのネットワークにいるほかの仮想マシンと通信できるようになります。ネットワークの設定は変えません。")
                            }
                        }
                        ForEach(plan.approvals.filter { !$0.hasPrefix("consoleLogin on ") && !$0.hasPrefix("connect ") }, id: \.self) { Text(verbatim: $0) }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("許可しない", role: .cancel) { model.agentHost.buildJobs.deny(request) }
                    .keyboardShortcut(.cancelAction)
                Group {
                    switch request.kind {
                    case .delete: Button("削除する", role: .destructive) { model.agentHost.buildJobs.approve(request) }
                    case .build: Button("構築する") { model.agentHost.buildJobs.approve(request) }
                    }
                }
                .approvalPause(request.jobID)
            }
            .padding()
        }
        .frame(width: 480, height: min(260 + 34 * CGFloat(rows), 600))
    }

    private var rows: Int {
        switch request.kind {
        case .delete(let vms, _, let networks, let wireless): vms.count + networks.count + wireless.count
        case .build(_, let plan): plan.networks.count + plan.wireless.count + plan.vms.count + plan.approvals.count
        }
    }
}
