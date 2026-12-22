import LimaKit
import SwiftUI

/// What the confirmations of the 障害 tab and the MCP approval sheet say about a fault.
extension AppModel {
    private static let powerCutWarning = String(localized: "電源断が発動すると、障害を入れたディスクでフラッシュしていない書き込みが失われ、仮想マシン全体が強制停止されます。起動ディスクにまだ書き込まれていない変更も失われることがあります。")
    private static let lyingPowerCutWarning = String(localized: "電源断を予約した時点から、障害を入れたディスクはゲストのフラッシュに成功と答えますが、書き込みをファイルに書き戻しません。電源断が発動すると、そのときキャッシュに残っている書き込みは、ゲストが保存済みと判断したものも含めて失われ、仮想マシン全体が強制停止されます。起動ディスクにまだ書き込まれていない変更も失われることがあります。")

    static let badSectorsStay = String(localized: "足した壊れたセクタは、シナリオが終わっても、中止しても、仮想マシンを再起動しても残ります。「壊れたセクタ」で削除できます。")

    static let fileSectorsFixed = String(localized: "ファイルから選んだものは、開始の時点のセクタに入ります。そのあとファイルを移したり削除したりすると、同じセクタを使う別のファイルに障害が起きることがあります。")

    /// `step`: the scenario step that cuts the power. A flush lied about earlier and not yet
    /// written back is lost by any power cut, lying or not.
    func powerCutWarning(_ name: String, lie: DiskFaultSpec.LieOnFlush?, step: Int? = nil) -> String {
        var parts: [String] = []
        if lie != nil, let step { parts.append(String(localized: "フラッシュへの嘘は、手順 \(step) が始まった時点から始まります。")) }
        parts.append(lie == nil ? Self.powerCutWarning : Self.lyingPowerCutWarning)
        if let lie, lie.keepPercent > 0, let seed = lie.seed {
            parts.append(String(localized: "ただし、4 KiB のブロックごとに \(lie.keepPercent) % の確率で、そのブロックの書き込みが残ります。乱数の seed値は \(String(seed)) です。実際に残る割合は \(lie.keepPercent) % とは限りません。"))
        }
        if faultDiskStates[name]?.status?.liedSinceSync == true {
            parts.append((lie?.keepPercent ?? 0) > 0
                ? String(localized: "前に嘘をついたフラッシュの書き込みが、まだファイルに保存されていません。電源断が発動したときにキャッシュに残っていれば、それらにも同じ割合と seed値が当てはまります。")
                : String(localized: "前に嘘をついたフラッシュの書き込みが、まだファイルに保存されていません。電源断が発動したときにキャッシュに残っていれば、それらも失われます。"))
        }
        return parts.joined(separator: "\n\n")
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
        if prompt.endsInPowerCut {
            parts.append(powerCutWarning(prompt.name, lie: prompt.draft.lieOnFlush, step: prompt.draft.steps.count))
        }
        return parts.joined(separator: "\n\n")
    }
}
