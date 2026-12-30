import AgentKit
import LimaKit
import SwiftUI

/// A request from AI (an MCP client) to operate VMs, waiting for the person to allow it
/// (docs/14 §6.2). Only this sheet can approve: the client has no way to.
struct AgentApprovalSheet: View {
    @Environment(AppModel.self) private var model
    let plan: VMJobs.Plan
    @State private var approved: [String: Set<GroupConfirmation>] = [:]
    /// The job whose script was read to the end.
    @State private var readScriptOf: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    if plan.steps.isEmpty {
                        Text("この操作の対象になる仮想マシンはありません。").foregroundStyle(.secondary)
                    }
                    ForEach(Array(plan.steps.enumerated()), id: \.element.name) { index, step in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                                Text(step.name)
                            }
                            if let gains = plan.gains[step.name] {
                                Text("AI が作った仮想マシンですが、作ったときより届く先が増えているので確認します: \(gains.map(AppModel.text).formatted(.list(type: .and, width: .narrow)))")
                                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                                    .padding(.leading, 20)
                            }
                            ForEach(GroupConfirmation.allCases.filter { step.confirmations[$0] != nil }, id: \.self) { kind in
                                Toggle(kind.title(detail: step.confirmations[kind] ?? ""), isOn: binding(step.name, kind))
                                    .toggleStyle(.checkbox)
                                    .padding(.leading, 20)
                            }
                        }
                    }
                } header: {
                    Text("AI が仮想マシンの操作を求めています: \(actionLabel)")
                } footer: {
                    Text("MCP クライアントからの依頼です。許可した操作だけを、この順に実行します。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let exec = plan.exec {
                    Section {
                        ScriptReview(script: exec.script, isRead: Binding(get: { readScriptOf == plan.jobID }, set: { readScriptOf = $0 ? plan.jobID : nil }))
                    } header: {
                        Text("実行するスクリプト（ログインユーザー、各仮想マシンで最長 \(exec.timeout.components.seconds) 秒）")
                    }
                }
                if let tag = plan.tag {
                    Section {
                        LabeledContent("スナップショットの名前") { Text(verbatim: tag).textSelection(.enabled) }
                        if plan.action == .snapshotRestore {
                            Label("このスナップショットのあとにディスクへ書いた変更は失われ、元に戻せません。", systemImage: "exclamationmark.triangle")
                                .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if plan.action == .copy, plan.gains.isEmpty {
                    Section {
                        Text("複製は止まったまま、元と同じグループに入ります。あなたの仮想マシンの複製なので、あなたのものとして扱い、AI がその後に操作するときも、そのたびに承認を求めます。")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if plan.action == .check {
                    Section {
                        Text("各仮想マシンの中で NIC のアドレスを読み、同じネットワークの相手とルーターへ ping を送ります（構成図の「疎通を確かめる」と同じです）。届いたかどうかと、ゲストのアドレスを AI に渡します。")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if let outside = plan.outside {
                            Text("外のアドレス \(outside) にも ping を送ります。")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                if plan.action == .setClock {
                    Section {
                        if let divisor = plan.clock?.divisor {
                            Text(divisor == 1
                                 ? "次の起動から、ゲストの時計を Mac と同じ速さに戻します。"
                                 : "次の起動から、ゲストの時計だけを \(AppModel.clockSpeedText(divisor))に遅くします。時刻合わせは止まり、ゲストの日時は Mac より遅れていきます。設定タブの「時計の速さ」で元に戻せます。")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if plan.clock?.start != nil {
                            Text(plan.clock?.startDate.map { "次の起動から、起動するたびにゲストの時計を \(AppModel.clockStartText($0)) から始めます。時刻合わせは止まり、書いたファイルやログには先の日時が残ります。設定タブの「起動時の日時を指定する」で元に戻せます。" }
                                 ?? "次の起動から、ゲストの日時を Mac と同じに戻します。")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if plan.action == .bootLogs {
                    Section {
                        Text("最後の起動のログの末尾（ホストエージェントの警告とエラー、Lima のイベント、シリアルコンソールの最近の出力。合わせて約 4 KB まで）を AI に渡します。ログはゲストのホスト名や起動中の出力を含みます。シリアルコンソールで端末を使っていれば、その入出力も含まれることがあります。どれも MCP クライアントを通って Mac の外へ送られます。")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !plan.skipped.isEmpty {
                    Section("対象にしない") {
                        ForEach(plan.skipped, id: \.name) { skip in
                            LabeledContent(skip.name) {
                                Text(GroupRunSheet.text(skip.reason)).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if isUnread { ScriptReview.UnreadNote() }
                Spacer()
                Button("許可しない", role: .cancel) { model.agentHost.vmJobs.deny(plan) }
                    .keyboardShortcut(.cancelAction)
                Button("許可する") { model.agentHost.vmJobs.approve(plan, confirmations: approved) }
                    .approvalPause(plan.jobID)
                    .disabled(plan.steps.isEmpty || isUnread)
            }
            .padding()
        }
        .frame(width: 520, height: sheetHeight)
    }

    private var isUnread: Bool {
        plan.exec.map { ScriptReview.needsTick($0.script) } == true && readScriptOf != plan.jobID
    }

    /// Tall enough for the rows, like the group sheet (a fixed height left most of it empty).
    private var sheetHeight: CGFloat {
        let confirmations = plan.steps.reduce(0) { $0 + $1.confirmations.count }
        var height = 170 + 46 * CGFloat(max(plan.steps.count, 1)) + 40 * CGFloat(confirmations)
        if !plan.skipped.isEmpty { height += 50 + 46 * CGFloat(plan.skipped.count) }
        if let exec = plan.exec { height += ScriptReview.needsTick(exec.script) ? 270 : 210 }
        if plan.tag != nil { height += plan.action == .snapshotRestore ? 110 : 60 }
        height += 50 * CGFloat(plan.gains.count)
        if plan.action == .bootLogs || plan.action == .copy || plan.action == .check || plan.action == .setClock { height += 90 }
        return min(height, 640)
    }

    private var actionLabel: String {
        switch plan.action {
        case .start: String(localized: "起動")
        case .stop: String(localized: "停止")
        case .restart: String(localized: "再起動")
        case .pause: String(localized: "一時停止")
        case .resume: String(localized: "再開")
        case .hibernate: String(localized: "休止")
        case .snapshotCreate: String(localized: "スナップショットの作成")
        case .snapshotRestore: String(localized: "スナップショットに戻す")
        case .exec: String(localized: "スクリプトの実行")
        case .bootLogs: String(localized: "起動のログを読む")
        case .copy: String(localized: "「\(plan.newName ?? "")」として複製")
        case .check: String(localized: "疎通の検査")
        case .fetchFile: String(localized: "ファイルの取り出し")
        case .setClock: String(localized: "ゲストの時計の変更")
        }
    }

    private func binding(_ name: String, _ kind: GroupConfirmation) -> Binding<Bool> {
        Binding(get: { approved[name]?.contains(kind) ?? false },
                set: { on in
                    if on { approved[name, default: []].insert(kind) } else { approved[name]?.remove(kind) }
                })
    }
}
