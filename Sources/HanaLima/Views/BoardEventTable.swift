import AppKit
import LimaKit
import SwiftUI

/// The list of what happens between a guest and its board. An AppKit table: it takes a hundred
/// thousand rows that change ten times a second, and draws only those on screen.
struct BoardEventTable: NSViewRepresentable {
    let monitor: BoardMonitor
    /// The monitor's, so that SwiftUI updates the table when they change.
    let revision: Int
    let selection: BoardMonitor.Selection?
    /// Goes to the newest row when it changes.
    let jumps: Int

    private enum Column: String, CaseIterable {
        case time, target, content, meaning

        var title: String {
            switch self {
            case .time: String(localized: "時刻")
            case .target: String(localized: "部品・線")
            case .content: String(localized: "内容")
            case .meaning: String(localized: "意味")
            }
        }

        var width: CGFloat {
            switch self {
            case .time: 110
            case .target: 90
            case .content: 300
            case .meaning: 180
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(monitor) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        for column in Column.allCases {
            let item = NSTableColumn(identifier: .init(column.rawValue))
            item.title = column.title
            item.width = column.width
            table.addTableColumn(item)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.rowHeight = 20
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        context.coordinator.update(table, self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private let monitor: BoardMonitor
        private var revision = -1, jumps = 0
        private var selection: BoardMonitor.Selection?
        private var isUpdating = false

        init(_ monitor: BoardMonitor) { self.monitor = monitor }

        func update(_ table: NSTableView, _ now: BoardEventTable) {
            guard revision != now.revision || selection != now.selection || jumps != now.jumps else { return }
            isUpdating = true
            defer { isUpdating = false }
            // Follow the newest row, unless the person has scrolled up or looks at something.
            let follows = jumps != now.jumps || now.selection == nil && table.visibleRect.maxY >= table.bounds.maxY - table.rowHeight
            let isNew = selection != now.selection
            (revision, selection, jumps) = (now.revision, now.selection, now.jumps)
            table.reloadData()
            // Rows move when the oldest are dropped, so the selection is kept by number.
            let rows = now.selection.map { monitor.log.shownRow($0.range.lowerBound)..<monitor.log.shownRow($0.range.upperBound + 1) } ?? 0..<0
            table.selectRowIndexes(IndexSet(integersIn: rows), byExtendingSelection: false)
            if follows, table.numberOfRows > 0 {
                table.scrollRowToVisible(table.numberOfRows - 1)
            } else if isNew, let selection, !rows.isEmpty {
                table.scrollRowToVisible(selection.to >= selection.from ? rows.upperBound - 1 : rows.lowerBound)
            }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating, let table = notification.object as? NSTableView else { return }
            let shown = monitor.log.shown, rows = table.selectedRowIndexes
            if let first = rows.first, let last = rows.last, shown.indices.contains(last) {
                let ends = (shown[first].sequence, shown[last].sequence)
                // Extended upwards: the lower end was chosen first.
                selection = first != last && ends.1 == selection?.from ? .init(from: ends.1, to: ends.0) : .init(from: ends.0, to: ends.1)
            } else {
                selection = nil
            }
            monitor.selection = selection
        }

        func numberOfRows(in tableView: NSTableView) -> Int { monitor.log.shown.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, let column = Column(rawValue: tableColumn.identifier.rawValue), monitor.log.shown.indices.contains(row) else { return nil }
            let field = tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? NSTextField ?? Self.makeField(tableColumn.identifier)
            let text = BoardRowText(monitor.log.shown[row], lines: monitor.status?.lines.map(\.name) ?? [])
            field.stringValue = switch column {
            case .time: text.time
            case .target: text.target
            case .content: text.content
            case .meaning: text.meaning
            }
            field.toolTip = field.stringValue
            field.textColor = text.isProblem ? .systemRed : text.isFault ? .systemOrange : column == .time ? .secondaryLabelColor : .labelColor
            return field
        }

        private static func makeField(_ identifier: NSUserInterfaceItemIdentifier) -> NSTextField {
            let field = NSTextField(labelWithString: "")
            field.identifier = identifier
            field.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            field.lineBreakMode = .byTruncatingTail
            return field
        }
    }
}

/// One row in words.
struct BoardRowText {
    var time = "", target = "", content = "", meaning = ""
    var isProblem = false
    /// A fault that a person put in had a part in it.
    var isFault = false

    init(_ row: BoardLog.Row, lines: [String]) {
        switch row {
        case .missed(let count, _, _, _):
            content = String(localized: "\(Int(count)) 件を取りこぼしました")
            isProblem = true
        case .event(let entry):
            let event = entry.event
            time = String(format: "%.6f s", Double(event.time) / 1e9)
            func name(_ line: Int) -> String { lines.indices.contains(line) ? lines[line] : "\(line)" }
            switch event.kind {
            case .i2c(let transfer):
                target = Self.addresses(transfer).map(Self.hex).joined(separator: " ")
                if target.isEmpty { target = "I2C" }
                content = Self.text(transfer)
                meaning = zip(entry.meanings, entry.originals).compactMap { meaning, original in
                    guard let meaning = meaning.map(Self.text) else { return nil }
                    return original.map { Self.altered(meaning, original: Self.text($0)) } ?? meaning
                }.joined(separator: " / ")
                isFault = transfer.isInjected
                isProblem = !transfer.succeeded && !isFault
            case .level(let line, let high, let cause):
                target = name(line)
                content = high ? "0 → 1" : "1 → 0"
                meaning = cause.label
                isFault = cause == .fault
            case .source(let line, let high, let cause):
                target = name(line)
                content = String(localized: "元の値は \(high ? 1 : 0)")
                meaning = cause == .fault ? String(localized: "障害が無いときの値") : cause.label
                isFault = true
            case .armed(let fault):
                target = fault.target(name)
                content = String(localized: "障害を入れた: \(fault.summary)")
                isFault = true
            case .cleared(let fault):
                target = fault.target(name)
                content = String(localized: "障害を解除: \(fault.summary)")
                isFault = true
            case .direction(let line, let from, let to):
                target = name(line)
                content = String(localized: "方向: \(from.label) → \(to.label)")
            case .trigger(let line, let from, let to):
                target = name(line)
                content = String(localized: "割り込みの条件: \(from.label) → \(to.label)")
            case .interrupt(let line):
                target = name(line)
                content = String(localized: "割り込みを通知")
            case .reset(let device):
                target = device == .i2c ? "I2C" : "GPIO"
                content = String(localized: "ゲストがリセット")
            case .paused: content = String(localized: "一時停止")
            case .resumed: content = String(localized: "再開")
            case .replay(let begins): content = begins ? String(localized: "ここから記録を再生") : String(localized: "再生の終わり")
            }
        }
    }

    static func hex(_ address: UInt8) -> String { String(format: "0x%02X", address) }
    static func hex(_ bytes: Data) -> String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }

    private static func altered(_ given: String, original: String) -> String { String(localized: "\(given)（部品は \(original)）") }

    private static func addresses(_ transfer: I2CRecord) -> [UInt8] {
        transfer.messages.filter { $0.outcome != .malformed }.reduce(into: []) { if !$0.contains($1.address) { $0.append($1.address) } }
    }

    private static func text(_ transfer: I2CRecord) -> String {
        let several = addresses(transfer).count > 1
        var parts = transfer.messages.map { message in
            guard message.outcome != .malformed else { return String(localized: "理解できない要求") }
            var bytes = hex(message.data)
            if case .bytes(let original) = message.injected { bytes = altered(bytes, original: hex(original)) }
            if message.isCut { bytes += String(localized: "…（全 \(message.length) バイト）") }
            if message.isRead, message.outcome != .ok { bytes = message.length.formatted(.byteCount(style: .memory)) }
            if message.length == 0 { bytes = String(localized: "データなし") }
            let action = message.isRead ? String(localized: "読み \(bytes)") : String(localized: "書き \(bytes)")
            let result = switch message.outcome {
            case .ok, .malformed: ""
            case .failed: message.failure?.label ?? (message.injected == nil ? String(localized: "（失敗）") : String(localized: "（障害で失敗）"))
            case .skipped: String(localized: "（実行せず）")
            case .unfinished: String(localized: "（続きが来ない）")
            }
            return (several ? hex(message.address) + " " : "") + action + result
        }
        if transfer.messageCount > parts.count { parts.append(String(localized: "ほか \(transfer.messageCount - parts.count) 件")) }
        return parts.joined(separator: " → ")
    }

    private static func text(_ meaning: I2CDecoder.Meaning) -> String {
        switch meaning {
        case .temperature(let celsius): String(localized: "温度 \(celsius.celsius)")
        case .offset(let celsius): String(localized: "補正値 \(celsius.celsius)")
        case .highLimit(let celsius): String(localized: "上限 \(celsius.celsius)")
        case .lowLimit(let celsius): String(localized: "下限 \(celsius.celsius)")
        case .configuration(let value): String(localized: "設定 \(String(format: "%04X", value))")
        case .deviceID(let value): String(localized: "部品の ID \(String(format: "%04X", value))")
        case .registers(let names, let values):
            (names + values.map(text)).joined(separator: ", ")
        case .undefinedRegister(let number): String(localized: "定義に無いレジスター \(hex(number))")
        case .severalBytes: String(localized: "2 バイト以上の書き込みには対応していません")
        case .unknownRegister: String(localized: "レジスター不明")
        case .command(let name, let setting): setting.map { String(localized: "\(name)、測定時間の設定 \(Int($0))") } ?? name
        case .undefinedCommand(let byte): String(localized: "定義に無い命令 \(hex(byte))")
        case .integration(let setting): String(localized: "測定時間の設定 \(Int(setting)) は範囲の外です")
        case .readLength(let expected): String(localized: "読めるのは \(expected) バイトだけです")
        case .reading(let values, isEarly: true):
            values.isEmpty ? String(localized: "測定が終わる前に読みました") : String(localized: "測定が終わる前に読みました（前の値 \(values.map(text).joined(separator: ", "))）")
        case .reading(let values, isEarly: false):
            values.isEmpty ? String(localized: "まだ測定していません") : values.map(text).joined(separator: ", ")
        }
    }

    private static func text(_ value: I2CDecoder.Value) -> String {
        "\(value.name) \(value.value.formatted(.number.precision(.fractionLength(0...value.fractionDigits)))) \(value.unit)"
    }
}

extension Double {
    /// Two decimals: a TMP117's step is 1/128 °C.
    var celsius: String { formatted(.number.precision(.fractionLength(1...2))) + " °C" }
}

extension I2CAnswer.Failure {
    fileprivate var label: String {
        switch self {
        case .noBoard: String(localized: "（基板が未接続）")
        case .unsupported: String(localized: "（基板で扱えない通信）")
        case .clockHeld: String(localized: "（部品がクロックを止めたまま）")
        case .lineStuck: String(localized: "（信号線が 0 のまま）")
        case .unknown: String(localized: "（結果は不明）")
        }
    }
}

extension BoardEvent.Cause {
    fileprivate var label: String {
        switch self {
        case .guest: String(localized: "ゲストの操作")
        case .wire: String(localized: "配線の相手の変化")
        case .outside: String(localized: "外からの値")
        case .fault: String(localized: "障害による変化")
        }
    }
}

extension GPIODirection {
    var label: String {
        switch self {
        case .none: String(localized: "未使用")
        case .output: String(localized: "出力")
        case .input: String(localized: "入力")
        }
    }
}

extension GPIOTrigger {
    var label: String {
        switch self {
        case .off: String(localized: "なし")
        case .rising: String(localized: "0 → 1")
        case .falling: String(localized: "1 → 0")
        case .both: String(localized: "両方の変化")
        case .high: String(localized: "1 のあいだ")
        case .low: String(localized: "0 のあいだ")
        }
    }
}
