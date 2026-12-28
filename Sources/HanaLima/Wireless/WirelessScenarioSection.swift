import Charts
import LimaKit
import NetworkKit
import SwiftUI
import WirelessKit

/// Losses that change over time, written as YAML (docs/35), with a drawing of what it says.
struct WirelessScenarioSection: View {
    @Environment(AppModel.self) private var model
    let id: UUID
    let radios: Radios
    let example: String
    /// Whether a scenario or something else keeps this one from starting now.
    let isBlocked: Bool
    let start: (String) -> Void
    let monitor: WirelessMonitor
    @State private var isImporting = false
    @State private var importError: String?
    /// What was read last, which may be an older text: a long one takes a second.
    @State private var reading: Reading?

    private struct Reading: Sendable {
        let text: String
        let draft: Result<ScenarioDraft, LossScenario.Problem>
        let curves: [ScenarioCurve]
        let overview: [ScenarioCurve]

        @concurrent nonisolated static func of(_ text: String) async -> Reading {
            let draft = Result { () throws(LossScenario.Problem) in try ScenarioDraft(yaml: text) }
            let curves = (try? draft.get()).map(ScenarioCurve.all) ?? []
            return Reading(text: text, draft: draft, curves: curves, overview: curves.map(\.overview))
        }
    }

    private var text: Binding<String> {
        Binding(get: { model.wirelessScenarioDrafts[id] ?? example }, set: { model.wirelessScenarioDrafts[id] = $0 })
    }

    var body: some View {
        let problem = problem
        VStack(alignment: .leading, spacing: 8) {
            CodeEditor(text: text)
                .frame(height: 170)
                .accessibilityLabel("シナリオ")
                .task(id: text.wrappedValue) {
                    // Not after every key.
                    if reading != nil { try? await Task.sleep(for: .milliseconds(200)) }
                    guard !Task.isCancelled else { return }
                    let new = await Reading.of(text.wrappedValue)
                    if !Task.isCancelled { reading = new }
                }
            if let problem {
                Text(verbatim: problem).font(.caption).foregroundStyle(.red)
            } else {
                ScenarioChart(curves: reading?.curves ?? [], overview: reading?.overview ?? [], run: drawnRun, monitor: monitor)
            }
            HStack {
                Button("ファイルから読み込む…") { isImporting = true }
                Spacer()
                Button("開始") { start(text.wrappedValue) }
                    .disabled(isBlocked || problem != nil || reading?.text != text.wrappedValue)
            }
            .fileImporter(isPresented: $isImporting, allowedContentTypes: [.yaml, .plainText]) { load($0) }
            if let importError {
                Text(verbatim: importError).font(.caption).foregroundStyle(.red)
            }
            Text("loss には [秒, 減衰（dB）] の点を並べます。点のあいだは直線で変わり、同じ時刻に 2 点を書くと一瞬で変わります。片方向だけを変えるには、between の代わりに from と to を書きます。終わると、始める前の値に戻ります。")
                .font(.caption).foregroundStyle(.secondary)
            Text("組に variation: 3 と書くと、減衰が上下に最大 3 dB ゆらぎます。interval はゆらぎの速さで、次の値へ移る秒数です（省略すると 0.5）。同じ seed なら、同じゆらぎになります。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The scenario started last from this app, if the drawing is of that one.
    private var drawnRun: UUID? {
        guard let run = model.wirelessScenarioRuns[id], run.yaml == reading?.text else { return nil }
        return run.scenario
    }

    /// What is wrong with the text, or with it for the VMs there are now.
    private var problem: String? {
        do {
            _ = try reading?.draft.get().resolved(radios)
            return nil
        } catch { return AppModel.wirelessMessage(error) }
    }

    private func load(_ picked: Result<URL, Error>) {
        importError = nil
        do {
            let url = try picked.get(), isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: ScenarioDraft.byteLimit + 1) ?? Data()
            guard data.count <= ScenarioDraft.byteLimit, let read = String(data: data, encoding: .utf8) else {
                importError = String(localized: "1 MiB 以下の UTF-8 のテキストファイルを選んでください。")
                return
            }
            text.wrappedValue = read
        } catch {
            importError = error.localizedDescription
        }
    }
}

/// All of the scenario, or while it runs, where it is. Between two answers of the helper it moves with the clock.
private struct ScenarioChart: View {
    let curves: [ScenarioCurve]
    let overview: [ScenarioCurve]
    let run: UUID?
    let monitor: WirelessMonitor

    var body: some View {
        Group {
            if let scenario = monitor.response?.scenario, scenario.id == run {
                TimelineView(.animation(minimumInterval: 1 / 30)) { _ in
                    let elapsed = scenario.elapsed + (SuspendingClock.now - monitor.answered) / .seconds(1)
                    let now = min(max(elapsed, 0), scenario.duration), window = ScenarioCurve.window(at: now, of: scenario.duration)
                    ScenarioDrawing(curves: curves.map { $0.part(in: window) }, seconds: window, limits: limits,
                                    now: now, clock: WirelessText.clock(now, of: scenario.duration))
                }
            } else {
                ScenarioDrawing(all: overview)
                    .equatable()
            }
        }
        .accessibilityLabel("時間と減衰のグラフ")
        .frame(height: 180)
    }

    private var limits: ClosedRange<Double> { ScenarioDrawing.limits(of: overview) }
}

struct ScenarioDrawing: View, Equatable {
    let curves: [ScenarioCurve]
    let seconds: ClosedRange<Double>
    let limits: ClosedRange<Double>
    /// Where to draw the line that shows the time, and what it says.
    let now: Double?
    let clock: String

    /// The same for every part of the scenario, with some room for the lines.
    static func limits(of overview: [ScenarioCurve]) -> ClosedRange<Double> {
        let all = overview.flatMap { curve in curve.points.flatMap { [$0.dB - curve.variation, $0.dB + curve.variation] } }
        guard let low = all.min(), let high = all.max() else { return 0...100 }
        return max(((low - 1) / 10).rounded(.down) * 10, 0)...(((high + 1) / 10).rounded(.up) * 10)
    }

    var body: some View {
        Chart {
            ForEach(curves) { curve in
                let bands = curve.bands
                ForEach(bands.indices, id: \.self) { index in
                    let band = bands[index]
                    AreaMark(x: .value("秒", band.seconds), yStart: .value("減衰（dB）", band.range.lowerBound), yEnd: .value("減衰（dB）", band.range.upperBound),
                             series: .value("組", curve.id))
                }
                .foregroundStyle(by: .value("組", curve.name))
                .opacity(0.2)
            }
            ForEach(curves) { curve in
                ForEach(curve.points.indices, id: \.self) { index in
                    LineMark(x: .value("秒", Double(curve.points[index].tenths) / 10), y: .value("減衰（dB）", curve.points[index].dB),
                             series: .value("組", curve.id))
                }
                .foregroundStyle(by: .value("組", curve.name))
            }
        }
        .chartXScale(domain: seconds)
        .chartYScale(domain: limits)
        .chartXAxis {
            if now == nil || seconds.upperBound - seconds.lowerBound < 60 {
                AxisMarks { mark($0) }
            } else {
                // At the same times wherever the window is.
                AxisMarks(values: Array(stride(from: (seconds.lowerBound / 10).rounded(.up) * 10, through: seconds.upperBound, by: 10))) { mark($0) }
            }
        }
        .chartPlotStyle { $0.clipped() }
        .chartXAxisLabel("秒")
        .chartYAxisLabel("減衰（dB）")
        .chartOverlay { proxy in
            if let now { playhead(now, proxy) }
        }
    }

    /// As the YAML writes the seconds, without a thousands separator.
    @AxisMarkBuilder private func mark(_ value: AxisValue) -> some AxisMark {
        AxisGridLine()
        AxisTick()
        AxisValueLabel(format: FloatingPointFormatStyle<Double>.number.grouping(.never))
    }

    private func playhead(_ now: Double, _ proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            if let plot = proxy.plotFrame.map({ geometry[$0] }), let x = proxy.position(forX: now) {
                Rectangle().fill(.primary).frame(width: 2, height: plot.height + 8)
                    .position(x: plot.minX + x, y: plot.midY)
                ForEach(curves) { curve in
                    if let y = curve.loss(at: now).flatMap({ proxy.position(forY: $0) }) {
                        Circle().fill(.background).stroke(.primary, lineWidth: 1.5).frame(width: 8, height: 8)
                            .position(x: plot.minX + x, y: plot.minY + y)
                    }
                }
                Text(verbatim: clock).font(.caption).monospacedDigit()
                    // Above the plot, and left of the axis's label there.
                    .position(x: plot.minX + min(max(x, 24), plot.width - 50), y: plot.minY - 13)
            }
        }
        .allowsHitTesting(false)
        // The status at the top of the window says where it is.
        .accessibilityHidden(true)
    }
}

extension ScenarioDrawing {
    /// All of a scenario, from its overview.
    init(all overview: [ScenarioCurve]) {
        self.init(curves: overview, seconds: 0...Double(overview.first?.points.last?.tenths ?? 0) / 10, limits: Self.limits(of: overview), now: nil, clock: "")
    }
}

/// How far the running scenario is, whoever started it.
struct WirelessScenarioStatus: View {
    let scenario: Air.ScenarioState
    let isStopping: Bool
    let stop: () -> Void

    var body: some View {
        Section {
            LabeledContent {
                Button("シナリオを中止", action: stop).disabled(isStopping)
            } label: {
                Text("シナリオを実行中").fontWeight(.medium)
                Text(verbatim: WirelessText.progress(scenario)).monospacedDigit()
            }
            ProgressView(value: min(scenario.elapsed, scenario.duration), total: scenario.duration)
        }
    }
}

extension LossScenario.Problem {
    var message: String {
        let place = switch (track, point) {
        case (let track?, let point?): String(localized: "\(track) 番目の組の \(point) 番目の点: ")
        case (let track?, nil): String(localized: "\(track) 番目の組: ")
        default: ""
        }
        return place + reason.message
    }
}

private extension LossScenario.Problem.Reason {
    var message: String {
        switch self {
        case .syntax(let detail): String(localized: "YAML を読めません: \(detail)")
        case .tooLong: String(localized: "1 MiB より長いシナリオは使えません。")
        case .alias: String(localized: "「&」と「*」は、コメントの中でも使えません。")
        case .noTracks: String(localized: "tracks に、組を 1 つ以上書いてください。")
        case .notKeys(let keys): String(localized: "\(keys.joined(separator: "、")) の項目を書いてください。")
        case .unknownKey(let key): String(localized: "「\(key)」という項目はありません。")
        case .vms: String(localized: "between: [仮想マシン, 仮想マシン] か、from: 仮想マシン と to: 仮想マシン のどちらかを書いてください。")
        case .noPoints: String(localized: "loss に、[秒, 減衰（dB）] の点を並べてください。")
        case .pointForm: String(localized: "[秒, 減衰（dB）] の形で書いてください。")
        case .time(let text): String(localized: "秒は 12 や 12.5 のように、0.1 秒の単位で書いてください（いまは \(text)）。")
        case .loss(let text): String(localized: "減衰は 80 や 80.5 のように書いてください（いまは \(text)）。")
        case .range: String(localized: "減衰には \(Int(LossTable.range.lowerBound))〜\(Int(LossTable.range.upperBound)) dB の数を入力してください。")
        case .tooManyPoints: String(localized: "点は、全部で \(LossScenario.pointLimit) 個までです。")
        case .sameVM: String(localized: "違う仮想マシンを 2 台書いてください。")
        case .repeated: String(localized: "同じ向きが、前の組にもあります。")
        case .firstPoint: String(localized: "最初の点は 0 秒にしてください。")
        case .order: String(localized: "前の点より早い時刻です。")
        case .third: String(localized: "同じ時刻に書ける点は 2 つまでです。")
        case .noDuration: String(localized: "0 秒より後の点を書いてください。")
        case .seed(let text): String(localized: "seed には 0〜\(String(UInt32.max)) の整数を書いてください（いまは \(text)）。")
        case .variation(let text): String(localized: "variation には \(Int(LossScenario.variationRange.lowerBound))〜\(Int(LossScenario.variationRange.upperBound)) dB の数を書いてください（いまは \(text)）。")
        case .interval(let text): String(localized: "interval には 0.1〜60 秒を、0.1 秒の単位で書いてください（いまは \(text)）。")
        case .intervalAlone: String(localized: "interval を書くときは、variation も書いてください。")
        }
    }
}
