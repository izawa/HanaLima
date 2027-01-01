import AppKit
import LimaKit
import SwiftUI
import UniformTypeIdentifiers

extension AppModel {
    /// Why the board can't be added, changed or removed now, or nil.
    func boardChangeBlocker(_ name: String) -> String? {
        guard let vm = instance(named: name) else { return "" }
        if isBusy(name) { return String(localized: "処理中は変更できません。") }
        if isHibernated(name) { return String(localized: "休止中は変更できません。再開してから停止するか、保存した状態を捨ててください。") }
        if vm.status != .stopped { return String(localized: "仮想マシンを停止すると変更できます。") }
        if isDisposable(name), !vm.hasBoard { return BoardRefusal.disposable.reason }
        return nil
    }

    /// Makes the change at once, marking the VM busy meanwhile. `vm` is what the person saw when
    /// they began: a board put in its place since isn't touched. Returns the failure, or nil.
    @discardableResult
    func changeBoard(of vm: LimaInstance, _ change: BoardSetup) async -> String? {
        let name = vm.name
        if let blocker = boardChangeBlocker(name) { return blocker }
        guard let client else { return String(localized: "limactl が見つかりません。") }
        operations[name] = Operation(kind: .edit)
        var failure: String?
        do {
            try await change.apply(to: vm, client: client) { entry in
                await MainActor.run { self.appendLog(entry, to: name) }
            }
        } catch {
            failure = Self.boardMessage(error)
        }
        await refresh()
        // Also when only deleting the files failed: a board added later begins without real parts.
        if case .remove = change, instance(named: name)?.hasBoard == false, let other = assignUSBBoard(nil, to: vm) { failure = failure ?? other }
        operations[name]?.error = failure
        operations[name]?.isRunning = false
        return failure
    }

    // MARK: - The USB board with real parts

    /// Reads which VM uses which board.
    func updateUSBBoards() {
        guard let routes = try? BoardRoutes.load(support: Self.usbSupport) else { return }
        var boards: [String: String] = [:]
        for vm in instances where vm.hasBoard { boards[vm.name] = USBTarget(instanceDir: vm.instanceDir).flatMap(routes.serial) }
        if boards != usbBoards { usbBoards = boards }
    }

    /// Gives a stopped VM a board, or none. Returns the failure, or nil.
    func assignUSBBoard(_ serial: String?, to vm: LimaInstance) -> String? {
        defer { updateUSBBoards() }
        do {
            var routes = try BoardRoutes.load(support: Self.usbSupport)
            // Before its first start a VM has no identifier to go by, and so no board either.
            guard let target = USBTarget(instanceDir: vm.instanceDir) else {
                return serial == nil ? nil : String(localized: "仮想マシンを一度起動すると、USB の基板を選べます。")
            }
            if let serial, let user = routes.targets[serial], user != target, user.matches(instanceDir: URL(filePath: user.instanceDir)) {
                return String(localized: "この基板は、ほかの仮想マシンに割り当てられています。")
            }
            routes.assign(serial, to: target)
            try routes.save(support: Self.usbSupport)
            return nil
        } catch {
            return String(localized: "USB の基板の割り当てを保存できませんでした（\(String(describing: error))）。")
        }
    }

    nonisolated static func boardMessage(_ error: any Error) -> String {
        switch error {
        case let problem as BoardDefinition.Problem: problem.message
        case let failure as BoardDefinition.Failure: failure.problem?.message ?? String(localized: "定義のファイルを読み取れません（\(failure.description)）。")
        case BoardSetup.Failure.vmChanged: String(localized: "仮想マシンの状態が変わりました。設定を確認してください。")
        case BoardSetup.Failure.setOutsideVM:
            String(localized: "Lima の _config/default.yaml か _config/override.yaml が、仮想 I2C・GPIO の設定を決めています。HanaLima からは変更できません。")
        case BoardSetup.Failure.notConfirmed:
            String(localized: "変更後の設定を確認できませんでした。定義のファイルは残しました。再読み込みして設定を確認してください。")
        default: error.localizedDescription
        }
    }

    /// Asks where to save something from the Board tab, and makes it then.
    // MARK: - The recording

    func exportBoardRecording(of vm: LimaInstance) {
        let url = BoardRecording.url(instanceDir: vm.instanceDir)
        saveBoardFile("\(vm.name)-board-recording.jsonl") { try BoardRecording.load(url).encoded() }
    }

    /// In place of the VM's own. Whether there is a new one.
    func importBoardRecording(to vm: LimaInstance) async -> Bool {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "jsonl") ?? .data]
        panel.message = String(localized: "再生に使う記録を選んでください。この仮想マシンの前の記録は置き換わります。")
        panel.prompt = String(localized: "読み込む")
        // The board must not be removed meanwhile, or the VM copied.
        guard panel.runModal() == .OK, let url = panel.url, !isBusy(vm.name), instance(named: vm.name)?.boardID == vm.boardID else { return false }
        operations[vm.name] = Operation(kind: .edit)
        defer { operations[vm.name]?.isRunning = false }
        do {
            try await Self.copyRecording(from: url, to: BoardRecording.url(instanceDir: vm.instanceDir))
            return true
        } catch {
            alert = AlertMessage(title: String(localized: "記録を読み込めませんでした"), message: (error as? BoardRecording.Unusable)?.message ?? error.localizedDescription)
            return false
        }
    }

    @concurrent private nonisolated static func copyRecording(from: URL, to: URL) async throws {
        try BoardRecording.load(from).save(to: to)
    }

    func saveBoardFile(_ name: String, _ make: @escaping @Sendable () throws -> Data) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [UTType(filenameExtension: (name as NSString).pathExtension) ?? .data]
        panel.canCreateDirectories = true
        panel.message = String(localized: "ゲストが読み書きした値がそのまま入ります。")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await Self.save(make, to: url)
            } catch {
                alert = AlertMessage(title: String(localized: "保存できませんでした"), message: (error as? BoardRecording.Unusable)?.message ?? error.localizedDescription)
            }
        }
    }

    @concurrent private nonisolated static func save(_ make: @Sendable () throws -> Data, to url: URL) async throws {
        try BoardExport.save(try make(), to: url)
    }
}

/// What a VM with a virtual board can't do (docs/30 chapter 8).
enum BoardRefusal {
    case hibernate, disposable, export, switchDriver

    static func conflict(vmType: String?, disposable: Bool?) -> Self? {
        if let vmType, vmType.lowercased() != "hanalima" { return .switchDriver }
        return disposable == true ? .disposable : nil
    }

    var reason: String {
        switch self {
        case .hibernate: String(localized: "仮想 I2C・GPIO を付けた仮想マシンは休止できません。")
        case .disposable: String(localized: "仮想 I2C・GPIO は、使い捨てモードと併用できません。")
        case .export: String(localized: "仮想 I2C・GPIO を外すと、仮想マシンを書き出せます。")
        case .switchDriver: String(localized: "仮想化方式を変更するには、仮想 I2C・GPIO を外してください。")
        }
    }
}

extension BoardDefinition.Problem {
    var message: String {
        let range = BoardDefinition.sensorCelsius
        return switch self {
        case .missing: String(localized: "定義のファイルがありません。")
        case .version(let version): String(localized: "この HanaLima では使えない定義です（version \(version)）。")
        case .empty: String(localized: "I2C の部品か GPIO の線を 1 つ以上追加してください。")
        case .badAddress(let address): String(localized: "温度センサーのアドレスには \(BoardRowText.hex(address)) を使えません。")
        case .duplicateAddress(let address): String(localized: "アドレス \(BoardRowText.hex(address)) の部品が 2 つあります。")
        case .badTemperature(let address):
            String(localized: "\(BoardRowText.hex(address)) の温度には、\(Int(range.lowerBound))〜\(Int(range.upperBound)) の数を入力してください。")
        case .part(let name, let problem): String(localized: "部品「\(name)」: \(problem.message)")
        case .badReal: String(localized: "「実物を使う」のアドレスが、定義の部品と合いません。")
        case .lineCount: String(localized: "GPIO の線は 1〜\(BoardDefinition.maxLines) 本です。")
        case .badName(let line): String(localized: "番号 \(line) の線の名前を、半角の英数字と記号で 1〜31 文字にしてください。")
        case .duplicateName(let name): String(localized: "「\(name)」という名前の線が 2 本あります。")
        case .wireEnds: String(localized: "配線には両端の線の名前が要ります。")
        case .twoWires(let name): String(localized: "「\(name)」に 2 つの配線があります。")
        case .sharedPin(let pin): String(localized: "2 本の線が \(pin.label) につながっています。")
        case .pinsOfTwoBoards: String(localized: "線につなぐ端子は、1 種類の基板から選んでください。")
        case .clockIsLine(let pin): String(localized: "\(pin.label) を線に使うと、実物の I2C は使えません。部品の「実物を使う」を外すか、線をほかの端子につないでください。")
        case .unknownLine(let name): String(localized: "配線の相手の「\(name)」という線がありません。")
        }
    }
}

extension BoardRecording.Unusable {
    var message: String {
        switch self {
        case .missing: String(localized: "記録のファイルがありません。")
        case .notARecording: String(localized: "再生用の記録のファイルではありません。通信の一覧を保存したファイルは、再生に使えません。")
        case .version(let version): String(localized: "この HanaLima では読めない形式の記録です（バージョン \(version)）。")
        case .damaged: String(localized: "記録のファイルが途中で切れているか、壊れています。")
        }
    }
}

extension BoardTape.Refusal {
    var message: String {
        switch self {
        case .wrongState: String(localized: "記録か再生の状態が変わっています。いまの状態を見てください。")
        case .inUse: String(localized: "ゲストのプログラムが線を使っているか、I2C の通信の途中です。gpiomon などを終えてから、もう一度試してください。")
        case .otherBoard: String(localized: "この記録は、線の名前か順序、配線、実物の端子につなぐ線、その線を出力にできるかどうか、I2C バスの有無が違うボードのものです。設定タブで同じ構成にすると再生できます。")
        case .replaying: String(localized: "再生中は値を変えられません。")
        case .faulted: String(localized: "障害が入っているあいだは、記録も再生も始められません。先に障害を解除してください。")
        case .empty: String(localized: "まだ何も記録していません。")
        case .missing: BoardRecording.Unusable.missing.message
        case .unusable: String(localized: "記録のファイルを読めません。壊れているか、この HanaLima では読めない形式です。")
        case .notSaved: String(localized: "記録を保存できませんでした。Mac の空き容量を確かめてください。")
        }
    }
}

extension BoardDefinition.Pin {
    /// As the data sheets have it.
    var label: String {
        switch self {
        case .gp14: "GP14"
        case .gp15: "GP15"
        case .gp26: "GP26"
        case .gp27: "GP27"
        case .atomG1: "G1"
        case .atomG41: "G41"
        case .atomG5: "G5"
        case .atomG6: "G6"
        }
    }

    /// With what there is to know before it is chosen.
    var choice: Text {
        switch self {
        case .atomG1: Text("\(label)（差し込み口、入力のみ）")
        case .atomG41: Text("\(label)（本体のボタン、入力のみ）")
        default: canBeOutput ? Text(verbatim: label) : Text("\(label)（入力のみ）")
        }
    }
}

extension I2CPartDefinition.Problem {
    /// The place is as in the YAML, where the person finds it: `registers[2].bytes`.
    var message: String {
        let reason = switch reason {
        case .syntax(let detail): String(localized: "読み取れません（\(detail)）。")
        case .missing: String(localized: "書かれていません。")
        case .unknownKey: String(localized: "この項目はありません。")
        case .notHexadecimal: String(localized: "0x を付けた 16 進の 1 バイト（0x20 など）で書いてください。")
        case .notANumber: String(localized: "数を書いてください。")
        case .version: String(localized: "この HanaLima で使えるのは 1（レジスター）と 2（命令）です。")
        case .badText: String(localized: "空か、長すぎるか、使えない文字を含んでいます。")
        case .badAddress: String(localized: "アドレスは 0x08〜0x77 です。")
        case .badCount: String(localized: "数が合いません。")
        case .outOfRange: String(localized: "使える範囲の外です。")
        case .duplicate: String(localized: "ほかと重なっています。")
        case .noSuchRegister: String(localized: "レジスターの定義がありません。")
        case .writableRegister: String(localized: "書き込めるレジスターには置けません。")
        case .badMeasure: String(localized: "測定の命令の条件に合いません。")
        case .badCommand: String(localized: "この命令には使えないか、必要な値がありません。")
        }
        return "\(place): \(reason)"
    }
}
