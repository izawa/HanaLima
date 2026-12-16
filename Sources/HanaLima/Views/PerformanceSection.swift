import Charts
import LimaKit
import SwiftUI

/// The overview's graphs of a running VM: CPU and disk as the Mac sees the guest's process,
/// memory as the guest reports it. Nothing is measured until the user turns the switch on (the
/// memory reading runs a script in the guest), and then only while the VM's overview is open.
struct PerformanceSection: View {
    @Environment(AppModel.self) private var model
    let instance: LimaInstance
    /// One switch for all VMs: someone who wants the graphs wants them on the next VM too.
    @AppStorage("performanceMeasuring") private var measuring = false

    /// Why there is no current reading of the guest's memory.
    private var memoryNote: LocalizedStringKey {
        if !instance.isLinuxGuest { return "ゲストの中のメモリの使用量は、Linux のゲストでだけ測れます。" }
        if model.isPaused(instance.name) { return "一時停止中は、ゲストの中のメモリの使用量を測れません。" }
        return "ゲストの中のメモリの使用量を測っています…"
    }

    var body: some View {
        Section("性能") {
            Toggle(isOn: $measuring) {
                Text("CPU・メモリ・ディスクを測る")
                Text("オンのあいだ、実行中の仮想マシンの概要を開くと測ります。Linux のゲストでは、メモリを読む小さなスクリプトをゲストの中で動かします。")
            }
            if measuring { graphs }
        }
        .task(id: "\(instance.name) \(measuring)") {
            if measuring { await model.measurePerformance(instance.name) }
        }
    }

    @ViewBuilder private var graphs: some View {
        let history = model.performance[instance.name] ?? PerformanceHistory()
        let now = Date()
        let window = now.addingTimeInterval(-PerformanceHistory.span)...now
        let diskTop = Swift.max(history.host.map { Swift.max($0.readRate, $0.writeRate) }.max() ?? 0, 1_048_576.0)
        Group {
            PerformanceRow(title: "CPU", value: history.currentHost(at: now).map { Text(verbatim: "\(Int($0.cpuPercent.rounded())) %") }) {
                Chart(history.host) { point in
                    LineMark(x: .value("時刻", point.time), y: .value("CPU", point.cpuPercent), series: .value("区間", point.run))
                }
                .chartYScale(domain: 0...100)
                .chartYAxis { percentAxis() }
                .chartXScale(domain: window)
            }
            let memoryNow = history.currentMemory(at: now)
            if let last = history.memory.last {
                PerformanceRow(title: "メモリ（ゲストの中）", value: memoryNow.map {
                    Text(verbatim: "\(Formatting.byteCount($0.used)) / \(Formatting.byteCount($0.total))")
                }) {
                    Chart(history.memory) { point in
                        AreaMark(x: .value("時刻", point.time), y: .value("メモリ", Double(point.used)), series: .value("区間", point.run))
                            .opacity(0.3)
                        LineMark(x: .value("時刻", point.time), y: .value("メモリ", Double(point.used)), series: .value("区間", point.run))
                    }
                    .chartYScale(domain: 0...Double(last.total))
                    .chartYAxis { byteAxis(values: .stride(by: Double(last.total) / 2)) }
                    .chartXScale(domain: window)
                }
            }
            if memoryNow == nil {
                Text(memoryNote).font(.caption).foregroundStyle(.secondary)
            }
            PerformanceRow(title: "ディスク", value: history.currentHost(at: now).map {
                Text("読み込み \(Formatting.byteCount(UInt64($0.readRate)))/秒・書き込み \(Formatting.byteCount(UInt64($0.writeRate)))/秒")
            }) {
                Chart(history.host) { point in
                    LineMark(x: .value("時刻", point.time), y: .value("速さ", point.readRate),
                             series: .value("区間", "r\(point.run)"))
                        .foregroundStyle(by: .value("種類", String(localized: "読み込み")))
                    LineMark(x: .value("時刻", point.time), y: .value("速さ", point.writeRate),
                             series: .value("区間", "w\(point.run)"))
                        .foregroundStyle(by: .value("種類", String(localized: "書き込み")))
                }
                // With nothing read or written the axis would collapse: keep at least 1 MB of it.
                .chartYScale(domain: 0...diskTop)
                .chartYAxis { byteAxis() }
                .chartXScale(domain: window)
            }
            LabeledContent("Mac で使っているメモリ") {
                Text(history.footprint.map(Formatting.byteCount) ?? "—")
            }
            Text("CPU は、割り当てた仮想 CPU をすべて使い切ったときを 100 とした割合です。CPU とディスクは、Mac の側で測った値です。「Mac で使っているメモリ」は、ゲストが一度使ったメモリを含み、ゲストが解放しても減りません。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Every graph's axis labels take the same width, so the time axes line up.
    private static let axisLabelWidth: CGFloat = 64

    private func axisLabel(_ text: String) -> some View {
        Text(verbatim: text).frame(width: Self.axisLabelWidth, alignment: .leading)
    }

    private func percentAxis() -> some AxisContent {
        AxisMarks(values: [0, 50, 100]) { value in
            AxisGridLine()
            AxisValueLabel { if let percent = value.as(Int.self) { axisLabel("\(percent) %") } }
        }
    }

    private func byteAxis(values: AxisMarkValues = .automatic(desiredCount: 3)) -> some AxisContent {
        AxisMarks(values: values) { value in
            AxisGridLine()
            AxisValueLabel {
                if let bytes = value.as(Double.self) { axisLabel(bytes <= 0 ? "0" : Formatting.byteCount(UInt64(bytes))) }
            }
        }
    }
}

/// A title, the latest value and a small graph of the last minutes.
private struct PerformanceRow<Graph: View>: View {
    let title: LocalizedStringKey
    let value: Text?
    @ViewBuilder let graph: Graph

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) { (value ?? Text(verbatim: "—")).monospacedDigit() }
            graph
                .chartXAxis(.hidden)
                .frame(height: 64)
        }
    }
}
