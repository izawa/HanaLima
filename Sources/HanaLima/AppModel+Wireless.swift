import Foundation
import LimaKit
import NetworkKit
import WirelessKit

/// Simulated Wi-Fi networks (docs/35). `hanalima-wireless` changes the same files.
extension AppModel {
    static var wirelessTool: WirelessNetworks? { bundledHelper.map(WirelessNetworks.init(bundledHelper:)) }

    static var hasWireless: Bool {
        if #available(macOS 27, *) { hasDriver } else { false }
    }

    /// Registers the networks that launchd doesn't know, for example after the user cleaned ~/Library/LaunchAgents.
    func setUpWirelessNetworks() async {
        await refreshWirelessNetworks()
        guard let tool = Self.wirelessTool, !wirelessNetworks.isEmpty else { return }
        let networks = wirelessNetworks
        let problems = await Task.detached {
            var problems: [String] = []
            for network in networks {
                do { try await tool.registerIfDefined(network.id) }
                catch { problems.append("\(network.name): \(Self.wirelessMessage(error))") }
            }
            return problems
        }.value
        if !problems.isEmpty {
            alert = AlertMessage(title: String(localized: "無線 LAN の準備で問題が発生しました"), message: problems.joined(separator: "\n"))
        }
    }

    /// Reads the definitions, and moves networks at rest to this app's helper.
    func refreshWirelessNetworks() async {
        let tool = Self.wirelessTool
        let found = await Task.detached { () -> (networks: [WirelessNetwork], unreadable: [UUID])? in
            guard let found = try? WirelessNetwork.all() else { return nil }
            let agents = LaunchAgentManager()
            for network in found.networks where agents.isWirelessOutdated(network.id) { try? await tool?.registerIfDefined(network.id) }
            return found
        }.value
        guard let found else { return }
        let networks = found.networks.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if networks != wirelessNetworks { wirelessNetworks = networks }
        if found.unreadable != unreadableWireless { unreadableWireless = found.unreadable }
    }

    func wirelessNetwork(of vm: LimaInstance) -> WirelessNetwork? {
        guard let id = RadioSetting(vm.wirelessOption)?.network else { return nil }
        return wirelessNetworks.first { $0.id == id }
    }

    /// Makes a change off the main thread and shows a failure under `title` in the main window.
    func changeWirelessNetworks(_ title: String, _ change: @escaping @Sendable (WirelessNetworks) async throws -> Void) async {
        if let failure = await wirelessFailure(title, change) { alert = failure }
    }

    /// Makes a change off the main thread. Returns what to show when it failed.
    func wirelessFailure(_ title: String, _ change: @escaping @Sendable (WirelessNetworks) async throws -> Void) async -> AlertMessage? {
        var failure: String?
        if let tool = Self.wirelessTool {
            failure = await Task.detached {
                do { try await change(tool); return nil } catch { return Self.wirelessMessage(error) }
            }.value
        } else {
            failure = String(localized: "アプリに同梱したヘルパーが見つかりません。")
        }
        await refreshWirelessNetworks()
        return failure.map { AlertMessage(title: title, message: $0) }
    }

    func deleteWirelessNetwork(_ id: UUID, name: String) async {
        guard let client else { return }
        await changeWirelessNetworks(String(localized: "無線 LAN「\(name)」を削除できませんでした")) { try await $0.delete(id) { try await client.list() } }
    }

    // MARK: - A VM's radio

    /// Why the VM's radio can't be added, changed or removed now, or nil.
    func radioChangeBlocker(_ name: String) -> String? {
        guard let vm = instance(named: name) else { return "" }
        if isBusy(name) { return String(localized: "処理中は変更できません。") }
        if isHibernated(name) { return String(localized: "休止中は変更できません。再開してから停止するか、保存した状態を捨ててください。") }
        if vm.status != .stopped { return String(localized: "仮想マシンを停止すると変更できます。") }
        return nil
    }

    /// Connects a stopped VM to a network, or to none, at once.
    func setRadio(of name: String, to network: UUID?) async {
        guard radioChangeBlocker(name) == nil, let vm = instance(named: name),
              network != RadioSetting(vm.wirelessOption)?.network || network == nil && vm.wirelessOption != nil else { return }
        do { try await changeRadio(of: name, to: network) } catch { operations[name]?.error = Self.wirelessMessage(error) }
    }

    /// The change itself, with the VM busy meanwhile.
    func changeRadio(of name: String, to network: UUID?) async throws {
        guard radioChangeBlocker(name) == nil else { throw WirelessRefusal.notStopped(name, status: isBusy(name) ? "busy" : instance(named: name)?.status.rawValue ?? "gone") }
        guard let client, let tool = Self.wirelessTool else { throw DiskChangeError(String(localized: "アプリに同梱したヘルパーが見つかりません。")) }
        operations[name] = Operation(kind: .edit)
        let log: @Sendable (LogEntry) async -> Void = { entry in await MainActor.run { self.appendLog(entry, to: name) } }
        let change = await Task.detached {
            if let network {
                try await tool.attach(name, to: network, replacing: true, client: client, log: log)
            } else {
                try await tool.detach(name, client: client, log: log)
            }
        }.result
        await refresh()
        operations[name]?.isRunning = false
        try change.get()
    }

    nonisolated static func wirelessMessage(_ error: any Error) -> String {
        if let problem = error as? LossScenario.Problem { return problem.message }
        guard let refusal = error as? WirelessRefusal else { return error.localizedDescription }
        return switch refusal {
        case .badName: String(localized: "この名前は使えません。空白だけの名前、「-」で始まる名前、UUID の形の名前は付けられません。")
        case .nameTaken(let name): String(localized: "「\(name)」という無線 LAN が、すでにあります。")
        case .noNetwork, .ambiguousName: String(localized: "この無線 LAN は、もうありません。")
        case .noVM(let vm): String(localized: "仮想マシン「\(vm)」がありません。")
        case .wrongDriver: String(localized: "無線 LAN につなげるのは、HanaLima のドライバーで動く仮想マシンだけです。")
        case .notLinux: String(localized: "無線 LAN につなげるのは、Linux の仮想マシンだけです。")
        case .notStopped: String(localized: "仮想マシンを停止すると変更できます。")
        case .hibernated: String(localized: "休止中は変更できません。再開してから停止するか、保存した状態を捨ててください。")
        case .notInNetwork(let vm): String(localized: "仮想マシン「\(vm)」は、この無線 LAN につながっていません。")
        case .alreadyAttached, .notAttached, .sameVM: String(localized: "仮想マシンの状態が変わりました。設定を確認してください。")
        case .overridden: String(localized: "Lima の _config/default.yaml か _config/override.yaml が、無線 LAN の設定を決めています。HanaLima からは変更できません。")
        case .sameNIC(let a, let b): String(localized: "「\(a)」と「\(b)」の無線の NIC が同じです（片方は複製です）。片方を無線 LAN から外して、つなぎ直してください。")
        case .outOfRange: String(localized: "減衰には \(Int(LossTable.range.lowerBound))〜\(Int(LossTable.range.upperBound)) dB の数を入力してください。")
        case .unreadableVM(let vm): String(localized: "仮想マシン「\(vm)」の設定を読み取れないので、この無線 LAN を使っているかどうかを確かめられません。")
        case .inUse(let vms): String(localized: "次の仮想マシンがつながっています: \(vms.joined(separator: ", "))。それぞれの設定で無線 LAN から外すと、削除できます。")
        case .oldHelper: String(localized: "動いているヘルパーが古いバージョンなので、シナリオを使えません。つないだ仮想マシンをすべて止めて約 10 分たつと、新しいヘルパーに替わります。")
        case .scenarioRunning: String(localized: "シナリオの実行中です。終わるのを待つか、シナリオを中止してください。")
        case .noScenario: String(localized: "シナリオは、もう終わっています。")
        }
    }
}

/// What a VM in a simulated Wi-Fi network can't do.
enum RadioLimit {
    case hibernate, switchDriver

    var reason: String {
        switch self {
        case .hibernate: String(localized: "無線 LAN につないだ仮想マシンは休止できません。")
        case .switchDriver: String(localized: "仮想化方式を変更するには、無線 LAN から外してください。")
        }
    }
}
