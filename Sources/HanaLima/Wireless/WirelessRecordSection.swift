import NetworkKit
import SwiftUI
import UniformTypeIdentifiers
import WirelessKit

/// What happened in the last runs of scenarios, from the files that the helper writes.
struct WirelessRecordSection: View {
    let id: UUID
    /// The scenario that runs, if any: its record grows.
    let running: UUID?
    @State private var records: [ScenarioRecord] = []
    /// Nil is the newest.
    @State private var chosen: UUID?
    @State private var saveError: String?
    #if DEBUG
    @State private var isExpanded = DebugSnapshot.env["HANALIMA_SNAPSHOT_WIRELESS_RECORD"] == "1"
    #else
    @State private var isExpanded = false
    #endif

    var body: some View {
        Section {
            DisclosureGroup("シナリオの記録", isExpanded: $isExpanded) {
                if let record = records.first(where: { $0.id == chosen }) ?? records.first {
                    Picker("開始した日時", selection: Binding(get: { record.id }, set: { chosen = $0 == records.first?.id ? nil : $0 })) {
                        ForEach(records) { Text($0.start.date, format: .dateTime.year().month().day().hour().minute().second()).tag($0.id) }
                    }
                    rows(record)
                    HStack {
                        Text("電波が届かなくなった端末の切断は、つなぎ直しを始めた時点で記録します。途切れは、移る前の最後のデータから、移った後の最初のデータまでの時間です。送るデータが無かった時間も含みます。移る前か後のデータが無ければ「測定なし」です。")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("CSV で書き出す…") { save(record) }
                    }
                    if let saveError { Text(verbatim: saveError).font(.caption).foregroundStyle(.red) }
                } else {
                    Text("シナリオを実行すると、端末の接続と切断がここに残ります。直近 \(ScenarioRecord.runLimit) 回まで残ります。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .task(id: isExpanded) {
            var stamp: [String: Int] = [:]
            while isExpanded, !Task.isCancelled {
                if let new = await Self.load(id, unless: stamp) { (stamp, records) = new }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Nil when nothing has changed since `stamp`.
    @concurrent private nonisolated static func load(_ id: UUID, unless stamp: [String: Int]) async -> ([String: Int], [ScenarioRecord])? {
        let now = ScenarioRecord.stamp(of: id)
        return now == stamp ? nil : (now, ScenarioRecord.all(of: id))
    }

    private func rows(_ record: ScenarioRecord) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.fixed(70), alignment: .trailing), GridItem(.flexible(), alignment: .leading)], spacing: 4) {
                ForEach(record.events.indices, id: \.self) { index in
                    switch record.events[index] {
                    case .connection(let connection):
                        time(connection.time)
                        Text(verbatim: Self.text(connection, record))
                    case .handover(let handover):
                        time(handover.time)
                        Text(verbatim: Self.text(handover, record))
                    }
                }
                if let end = record.end {
                    time(end.time)
                    Text(end.wasStopped ? "シナリオの中止" : "シナリオの終了")
                    if end.omitted > 0 {
                        Color.clear.frame(height: 0)
                        Text("変化が多いため、\(end.omitted) 件を記録していません。").foregroundStyle(.secondary)
                    }
                } else if record.id != running {
                    Color.clear.frame(height: 0)
                    Text("終わりが記録されていません。無線 LAN のヘルパーが途中で止まったときなどに、こうなります。").foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .padding(8)
        }
        .frame(height: 150)
        .background(.background, in: .rect(cornerRadius: 6))
    }

    private func time(_ seconds: Double) -> some View {
        Text("\(seconds.formatted(.number.precision(.fractionLength(1)).grouping(.never))) 秒").monospacedDigit().foregroundStyle(.secondary)
    }

    private static func text(_ event: ScenarioRecord.Connection, _ record: ScenarioRecord) -> String {
        let station = record.name(of: event.station), ap = record.name(of: event.accessPoint), band = WirelessText.band(event.frequency)
        let signal = WirelessText.decimal(event.signal)
        if !event.isConnected { return String(localized: "\(station) が \(ap)（\(band)）から切断（受信 \(signal) dBm）") }
        return event.time == 0 ? String(localized: "\(station) は \(ap)（\(band)）に接続済み（受信 \(signal) dBm）")
            : String(localized: "\(station) が \(ap)（\(band)）に接続（受信 \(signal) dBm）")
    }

    private static func text(_ handover: ScenarioRecord.Handover, _ record: ScenarioRecord) -> String {
        let station = record.name(of: handover.station)
        let from = record.name(of: handover.from.nic), to = record.name(of: handover.to.nic)
        let old = WirelessText.band(handover.from.frequency), new = WirelessText.band(handover.to.frequency)
        guard let gap = handover.gap.map({ Int(($0 * 1000).rounded()).formatted() }) else {
            return handover.isUp ? String(localized: "\(station) の上りの途切れは測定なし（\(from)（\(old)）→ \(to)（\(new)））")
                : String(localized: "\(station) の下りの途切れは測定なし（\(from)（\(old)）→ \(to)（\(new)））")
        }
        return handover.isUp ? String(localized: "\(station) の上りの途切れ \(gap) ms（\(from)（\(old)）→ \(to)（\(new)））")
            : String(localized: "\(station) の下りの途切れ \(gap) ms（\(from)（\(old)）→ \(to)（\(new)））")
    }

    private func save(_ record: ScenarioRecord) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "scenario-\(record.start.date.formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)", timeZone: .current, calendar: .init(identifier: .gregorian)))).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        saveError = nil
        do { try Data(record.csv.utf8).write(to: url, options: .atomic) } catch { saveError = error.localizedDescription }
    }
}
