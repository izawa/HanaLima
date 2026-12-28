import AgentKit
import LimaKit
import SwiftUI
import WirelessKit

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
                    if !pending.taken.given.isEmpty {
                        Section("この変更で新しく仮想マシンに渡る機器") {
                            ForEach(pending.taken.given, id: \.key) { given in
                                Label("\(USBRoutingView.fullLabel(given.row.device.identity)) → \(given.vm)", systemImage: "cable.connector")
                            }
                        }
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
                        Label(USBRoutingView.fullLabel(device.device.identity), systemImage: "cable.connector")
                        Label(vm, systemImage: "desktopcomputer")
                    } header: {
                        Text("AI が USB 機器の付け直しを求めています")
                    } footer: {
                        Text("機器を仮想マシンからいったん外し、同じ仮想マシンに付け直します。挿し直したときと同じで、ストレージなら、先に仮想マシンの中でアンマウントしてください。振り分けは変わりません。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                case .fault(let target, let work):
                    fault(target.vm.name, work)
                case .wireless(let network, let work, _):
                    wireless(network.name, network.defaultLoss, work)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("許可しない", role: .cancel) { model.agentHost.deviceJobs.deny(request) }
                    .keyboardShortcut(.cancelAction)
                Group {
                    switch request.kind {
                    case .captureStart: Button("記録を始める") { model.agentHost.deviceJobs.approve(request) }
                    case .captureStop: Button("記録を止める") { model.agentHost.deviceJobs.approve(request) }
                    case .usbRoutes(let pending, _):
                        Button(pending.taken.isEmpty ? "変更する" : "外して変更") { model.agentHost.deviceJobs.approve(request) }
                    case .usbReattach: Button("付け直す") { model.agentHost.deviceJobs.approve(request) }
                    case .fault(_, let work):
                        switch work {
                        case .create: Button("作成して付ける") { model.agentHost.deviceJobs.approve(request) }
                        case .start(let draft, _, _, _):
                            Button("障害を開始", role: draft.endsInPowerCut ? .destructive : nil) { model.agentHost.deviceJobs.approve(request) }
                        case .clear: Button("障害を終わらせる") { model.agentHost.deviceJobs.approve(request) }
                        case .clearSectors: Button("すべて削除", role: .destructive) { model.agentHost.deviceJobs.approve(request) }
                        }
                    case .wireless(_, let work, _):
                        switch work {
                        case .loss: Button("変更する") { model.agentHost.deviceJobs.approve(request) }
                        case .run: Button("シナリオを開始") { model.agentHost.deviceJobs.approve(request) }
                        case .stop: Button("シナリオを中止") { model.agentHost.deviceJobs.approve(request) }
                        }
                    }
                }
                .approvalPause(request.jobID)
            }
            .padding()
        }
        .frame(width: 480, height: height)
    }

    private var height: CGFloat {
        switch request.kind {
        case .usbRoutes(let pending, _) where !pending.taken.isEmpty: min(320 + 34 * CGFloat(pending.taken.labels.count), 600)
        case .fault(_, .start(let draft, _, _, _)): min(400 + 34 * CGFloat(draft.steps.count), 600)
        case .fault: 260
        case .wireless(_, .run, _): 480
        case .wireless: 300
        default: 220
        }
    }

    @ViewBuilder private func fault(_ name: String, _ work: FaultWork) -> some View {
        switch work {
        case .create(let bytes):
            Section {
                Label(name, systemImage: "desktopcomputer")
                LabeledContent("サイズ", value: "\(bytes >> 30) GiB")
            } header: {
                Text("AI が、障害を入れられるディスクの追加を求めています")
            } footer: {
                Text("空のディスクを作って付けます。ゲストには、次に起動したときから見えます。付けているあいだは、休止、スナップショット、書き出し、使い捨てモードを使えません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .start(let draft, _, let usb, let replay):
            let steps = draft.steps
            Section {
                Label(name, systemImage: "desktopcomputer")
                ForEach(steps.indices, id: \.self) { LabeledContent(String(localized: "手順 \($0 + 1)"), value: steps[$0].label) }
            } header: {
                Text("AI がディスクの障害の開始を求めています")
            } footer: {
                Text("障害は、障害を入れられるディスクだけに起きます。そのディスクを使っているゲストのソフトウェアは、エラーになったり、応答を待ち続けたりします。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if draft.endsInPowerCut, usb != .none {
                Section {
                    Label(usb == .attached ? "この仮想マシンには USB 機器が付いています。電源断で、機器への書き込みが途中で切れることがあります。"
                            : "この仮想マシンに USB 機器が付いているかを確かめられませんでした。付いていれば、電源断で、機器への書き込みが途中で切れることがあります。",
                          systemImage: "cable.connector")
                }
            }
            if draft.addsBadSectors {
                Section {
                    Text(AppModel.badSectorsStay).font(.callout)
                    if !draft.fileSteps.isEmpty { Text(AppModel.fileSectorsFixed).font(.callout) }
                }
            }
            if let cut = draft.powerCut {
                Section {
                    Text(model.powerCutWarning(name, cut, step: steps.count, replay: replay)).font(.callout)
                    // The text names the first few.
                    if let blocks = cut.lieOnFlush?.discardBlocks, blocks.count > FaultSummary.blocksShown {
                        DisclosureGroup("破棄するブロックをすべて表示") {
                            Text(blocks.map(String.init).joined(separator: ", ")).font(.caption).monospacedDigit().textSelection(.enabled)
                        }
                    }
                }
            }
        case .clear(_, let fault):
            Section {
                Label(name, systemImage: "desktopcomputer")
                if let fault { LabeledContent("今の障害", value: fault.stepLabel) }
            } header: {
                Text("AI が障害を終わらせることを求めています")
            } footer: {
                Text("予約中か発動中の障害とシナリオを、今すぐ終わらせます。壊れたセクタは残ります。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .clearSectors(let disk):
            Section {
                Label(name, systemImage: "desktopcomputer")
                LabeledContent("壊れたセクタ", value: String(localized: "\(disk.table.entries.count) 個の項目"))
            } header: {
                Text("AI が、壊れたセクタの削除を求めています")
            } footer: {
                Text("壊れたセクタの表の項目を、すべて削除します。削除したセクタは、ふつうに読み書きできるようになります。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func wireless(_ name: String, _ defaultLoss: Double, _ work: WirelessWork) -> some View {
        switch work {
        case .loss(let from, let to, let dB, let oneWay, _):
            Section {
                Label(name, systemImage: "wifi")
                LabeledContent("組", value: "\(from) \(oneWay ? "→" : "↔") \(to)")
                LabeledContent("減衰", value: "\(WirelessInspection.number(dB ?? defaultLoss)) dB")
            } header: {
                Text("AI が、無線 LAN の減衰の変更を求めています")
            } footer: {
                Text("減衰を大きくすると、通信が遅くなったり切れたりします。保存してある値は変わりません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .run(let draft, let scenario):
            Section {
                Label(name, systemImage: "wifi")
                LabeledContent("長さ", value: String(localized: "\(WirelessInspection.number(scenario.duration)) 秒"))
                ScenarioDrawing(all: ScenarioCurve.all(of: draft).map(\.overview)).equatable()
                    .frame(height: 180).accessibilityLabel("時間と減衰のグラフ")
            } header: {
                Text("AI が、無線 LAN のシナリオの開始を求めています")
            } footer: {
                Text("グラフのとおりに減衰が変わるので、この無線 LAN の通信が切れることがあります。終わると、減衰は元の値に戻ります。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .stop:
            Section {
                Label(name, systemImage: "wifi")
            } header: {
                Text("AI が、実行中のシナリオの中止を求めています")
            } footer: {
                Text("減衰は、シナリオを始める前の値に戻ります。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private static func text(_ change: USBChange) -> String {
        switch change {
        case .route(let device, let vm, true): String(localized: "「\(device)」を、シリアル番号で見分けて「\(vm)」に渡します。")
        case .route(let device, let vm, false): String(localized: "「\(device)」を、挿したポートで見分けて「\(vm)」に渡します。")
        case .inherit(let device, _): String(localized: "「\(device)」の規則を消し、規則の無い機器の受け取り先に従わせます。")
        case .setDefault(let vm?): String(localized: "規則の無い機器の受け取り先を「\(vm)」にします。")
        case .setDefault(nil): String(localized: "規則の無い機器の受け取り先を「なし（保留）」にします。")
        case .retarget(let rule, let vm): String(localized: "つながっていない機器の規則（\(rule)）の受け取り先を「\(vm)」にします。")
        case .forget(let rule, nil): String(localized: "つながっていない機器の規則（\(rule)）を削除します。次につないだときは、ほかの規則に当てはまらなければ、どの仮想マシンにも渡らず保留になります。")
        case .forget(let rule, ""): String(localized: "つながっていない機器の規則（\(rule)）を削除します。次につないだときは、ほかの規則に当てはまらなければ、見つからない仮想マシンが受け取り先になります。")
        case .forget(let rule, let vm?): String(localized: "つながっていない機器の規則（\(rule)）を削除します。次につないだときは、ほかの規則に当てはまらなければ「\(vm)」に渡ります。")
        }
    }
}
