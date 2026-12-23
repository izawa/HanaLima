import LimaKit
import SwiftUI

/// What the confirmations of the 障害 tab and the MCP approval sheet say about a fault.
extension AppModel {
    private static let powerCutWarning = String(localized: "電源断が発動すると、障害を入れたディスクでフラッシュしていない書き込みが失われ、仮想マシン全体が強制停止されます。起動ディスクにまだ書き込まれていない変更も失われることがあります。")
    private static let lyingPowerCutWarning = String(localized: "電源断を予約した時点から、障害を入れたディスクはゲストのフラッシュに成功と答えますが、書き込みをファイルに書き戻しません。電源断が発動すると、そのときキャッシュに残っている書き込みは、ゲストが保存済みと判断したものも含めて失われ、仮想マシン全体が強制停止されます。起動ディスクにまだ書き込まれていない変更も失われることがあります。")

    static let badSectorsStay = String(localized: "足した壊れたセクタは、シナリオが終わっても、中止しても、仮想マシンを再起動しても残ります。「壊れたセクタ」で削除できます。")

    static let fileSectorsFixed = String(localized: "ファイルから選んだものは、開始の時点のセクタに入ります。そのあとファイルを移したり削除したりすると、同じセクタを使う別のファイルに障害が起きることがあります。")

    /// `step`: the scenario step that cuts the power. A flush lied about earlier and not yet
    /// written back is lost by any power cut, lying or not. `replay`: the record it replays.
    func powerCutWarning(_ name: String, _ fault: DiskFaultSpec, step: Int? = nil, replay: FaultCutStore.Loaded? = nil) -> String {
        let cut = fault.summary, lies = cut.liesOnFlush
        var parts: [String] = []
        if lies, let step { parts.append(String(localized: "フラッシュへの嘘は、手順 \(step) が始まった時点から始まります。")) }
        parts.append(lies ? Self.lyingPowerCutWarning : Self.powerCutWarning)
        switch cut.method {
        case .percentage(let keepPercent, let seed), .fileBlocks(let keepPercent, let seed, _, _):
            parts.append(String(localized: "ただし、4 KiB のブロックごとに \(keepPercent) % の確率で、そのブロックの書き込みが残ります。乱数の seed値は \(String(seed)) です。実際に残る割合は \(keepPercent) % とは限りません。"))
        case .discardBlocks(let blocks, let count):
            parts.append(String(localized: "ただし、\(FaultSummary.blocksText(blocks, count: count))で更新された部分だけを破棄します。ほかの更新は書き戻します。指定したブロックに 1 つでも更新のないものがあれば、電源断を見送ります。"))
        case .replay:
            if let replay, let id = fault.replayCut?.source { parts.append(replayText(name, id, replay)) }
        case .discardAll, nil: break
        }
        if cut.keepsImage {
            parts.append(String(localized: "電源断のあと、障害を入れたディスクの複製を、仮想マシンのフォルダに残します。複製には、このディスクにあるゲストのデータがすべて入ります。"))
        }
        if faultDiskStates[name]?.status?.liedSinceSync == true {
            parts.append(cut.method == .discardAll
                ? String(localized: "前に嘘をついたフラッシュの書き込みが、まだファイルに保存されていません。電源断が発動したときにキャッシュに残っていれば、それらも失われます。")
                : String(localized: "前に嘘をついたフラッシュの書き込みが、まだファイルに保存されていません。電源断が発動したときにキャッシュに残っていれば、それらの扱いも同じ方法で決まります。"))
        }
        return parts.joined(separator: "\n\n")
    }

    private func replayText(_ name: String, _ id: UUID, _ replay: FaultCutStore.Loaded) -> String {
        let record = replay.record, cut = record.result
        let date = record.date.formatted(date: .abbreviated, time: .standard)
        var text = String(localized: "ただし、\(date) の記録（ID \(String(id.uuidString.lowercased().prefix(8)))）で書き戻したブロックの書き込みは残します（候補 \(record.entries.count) ブロック、書き戻し \(cut?.selectedBlocks ?? 0) ブロック、破棄 \(record.entries.count - (cut?.selectedBlocks ?? 0)) ブロック）。電源断が起きるのは、記録と同じブロックの同じセクタに更新があるときだけです。違いがあれば電源断を見送り、仮想マシンは動き続けます。仮想マシンとディスクの内容は、記録したときの状態には戻りません。")
        // Imported records only: the driver refuses others.
        if let disk = faultDiskStates[name]?.status?.badSectors?.diskID ?? faultDiskID(name), record.diskID != disk {
            text += "\n\n" + String(localized: "この記録は別のディスクのものです。番号が同じでも、同じデータとは限りません。電源断を起こすディスクは \(disk.uuidString.lowercased())（\(Formatting.bytes(Int64(record.capacitySectors) * Int64(FaultDiskRequest.sectorSize)))）です。")
        }
        return text
    }

    func faultScenarioMessage(_ prompt: FaultScenarioPrompt) -> String {
        var parts: [String] = []
        let entries = prompt.entries
        if !entries.isEmpty {
            let lines = entries.map { String(localized: "手順 \($0.step): \(String($0.entry.sectors)) セクタ") }
            parts.append(lines.joined(separator: "\n"))
            parts.append(Self.badSectorsStay)
        }
        if !prompt.files.isEmpty {
            parts.append(Self.fileSectorsFixed)
            parts.append(String(localized: "開始の直前にファイルをもう一度調べ、変わっていれば開始しません。"))
        }
        if let cut = prompt.draft.powerCut {
            parts.append(powerCutWarning(prompt.name, cut, step: prompt.draft.steps.count, replay: prompt.replay))
        }
        return parts.joined(separator: "\n\n")
    }
}
