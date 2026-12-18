import AgentKit
import LimaKit
import SwiftUI

struct DeviceApprovalSheet: View {
    @Environment(AppModel.self) private var model
    let request: DeviceJobs.Request

    var body: some View {
        VStack(spacing: 0) {
            Form {
                switch request.kind {
                case .captureStart(let target):
                    Section {
                        Label(target.network.name, systemImage: "network")
                    } header: {
                        Text("AI がパケットの記録を求めています")
                    } footer: {
                        Text("このネットワークに接続したすべての仮想マシンの通信内容が、この Mac のファイルに記録されます。パスワードなどが含まれることがあります。記録は 64 MiB または 5 分で止まります。記録の中身は AI に渡されません。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                case .captureStop(let target, let id):
                    Section("AI がパケットの記録の停止を求めています") {
                        Label(target.network.name, systemImage: "network")
                        LabeledContent("記録の ID", value: id)
                    }
                case .usbRoutes(let pending, let change):
                    Section {
                        Text(Self.text(change))
                    } header: {
                        Text("AI が USB 機器の振り分けの変更を求めています")
                    } footer: {
                        Text("受け取り先の仮想マシンは、その機器を直接操作できます。無線の機器（Wi-Fi、Bluetooth）は、仮想マシンの設定に従って電波を出します。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !pending.taken.isEmpty {
                        Section {
                            ForEach(Array(pending.taken.labels.enumerated()), id: \.offset) { Label($0.element, systemImage: "cable.connector") }
                        } header: {
                            Text("この変更で仮想マシンから外れる機器")
                        } footer: {
                            Text("ストレージなら、先に仮想マシンの中でアンマウントしてください。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                case .usbReattach(let device, let vm, _):
                    Section {
                        Label(USBInspection.label(device.device.identity), systemImage: "cable.connector")
                        Label(vm, systemImage: "desktopcomputer")
                    } header: {
                        Text("AI が USB 機器の付け直しを求めています")
                    } footer: {
                        Text("機器を仮想マシンからいったん外し、同じ仮想マシンに付け直します。挿し直したときと同じで、ストレージなら、先に仮想マシンの中でアンマウントしてください。振り分けは変わりません。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("許可しない", role: .cancel) { model.agentHost.deviceJobs.deny(request) }
                    .keyboardShortcut(.cancelAction)
                switch request.kind {
                case .captureStart: Button("記録を始める") { model.agentHost.deviceJobs.approve(request) }
                case .captureStop: Button("記録を止める") { model.agentHost.deviceJobs.approve(request) }
                case .usbRoutes(let pending, _):
                    Button(pending.taken.isEmpty ? "変更する" : "外して変更") { model.agentHost.deviceJobs.approve(request) }
                case .usbReattach: Button("付け直す") { model.agentHost.deviceJobs.approve(request) }
                }
            }
            .padding()
        }
        .frame(width: 480, height: height)
    }

    private var height: CGFloat {
        guard case .usbRoutes(let pending, _) = request.kind, !pending.taken.isEmpty else { return 220 }
        return min(320 + 34 * CGFloat(pending.taken.labels.count), 600)
    }

    private static func text(_ change: USBChange) -> String {
        switch change {
        case .route(let device, let vm, true): String(localized: "「\(device)」を、シリアル番号で見分けて「\(vm)」に渡します。")
        case .route(let device, let vm, false): String(localized: "「\(device)」を、挿したポートで見分けて「\(vm)」に渡します。")
        case .inherit(let device, _): String(localized: "「\(device)」の規則を消し、規則の無い機器の受け取り先に従わせます。")
        case .setDefault(let vm?): String(localized: "規則の無い機器の受け取り先を「\(vm)」にします。")
        case .setDefault(nil): String(localized: "規則の無い機器の受け取り先を「なし（保留）」にします。")
        case .retarget(let rule, let vm): String(localized: "つながっていない機器の規則（\(rule)）の受け取り先を「\(vm)」にします。")
        case .forget(let rule): String(localized: "つながっていない機器の規則（\(rule)）を削除します。")
        }
    }
}
