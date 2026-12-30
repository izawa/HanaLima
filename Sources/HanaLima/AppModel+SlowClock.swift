import Foundation
import LimaKit

/// A guest whose clock runs slower than the Mac's (docs/36, `SlowClock`).
extension AppModel {
    /// 1: as the Mac's. The setting as Lima reports it; only HanaLima's driver reads it.
    func clockDivisor(_ name: String) -> Int {
        guard let instance = instance(named: name), instance.usesHanaLimaDriver else { return 1 }
        return Self.clockSetting(instance) ?? 1
    }

    /// nil: a value the driver refuses.
    static func clockSetting(_ instance: LimaInstance) -> Int? {
        SlowClock.divisor(instance.config?["vmOpts"]?["hanalima"]?["clockDivisor"])
    }

    static func clockSpeedText(_ divisor: Int) -> String {
        String(localized: "\((1 / Double(divisor)).formatted()) 倍")
    }

    /// Why the clock of `name` can't be made slower, or nil. The guests it was tried with: their
    /// systemd lets HanaLima stop the time services, and their kernels take the power button.
    func slowClockBlocker(_ name: String) -> String? {
        guard let os = metadata[name]?.lastObservedOS?.name else {
            return String(localized: "一度起動して、最初の起動の準備が終わってから選んでください。")
        }
        guard ["Ubuntu", "Fedora"].contains(where: os.hasPrefix) else {
            return String(localized: "時計を遅くできるのは、Ubuntu と Fedora の仮想マシンだけです。")
        }
        if isHibernated(name) {
            return String(localized: "休止の状態が残っています。再開するか、保存した状態を捨ててから選んでください。")
        }
        return nil
    }

    /// Saves the speed of a stopped VM's clock (from its next start on); returns what went wrong.
    func setClockNow(_ name: String, divisor: Int) async -> String? {
        guard let client, let instance = instance(named: name) else { return "not found" }
        do {
            let original = InstanceConfig(raw: try JSONValue.parseYAML(client.configYAML(of: instance)), effective: instance.config)
            var changed = original
            changed.clockDivisor = divisor
            var expressions = changed.setExpressions(comparedTo: original)
            // A value that isn't a number reads as none: no difference from 1, but it has to go.
            if expressions.isEmpty { expressions = ["\(SlowClock.setExpression) = \(divisor)"] }
            if let error = await perform(.edit, on: name, client.edit(name, set: expressions)) { return error }
        } catch {
            return error.localizedDescription
        }
        guard await refreshAndReadList() != nil else { return "saved, but Lima's list can't be read to check it" }
        return self.instance(named: name).flatMap(Self.clockSetting) == divisor ? nil : "Lima still reports another speed; look at _config/override.yaml"
    }
}

/// What a VM with a slow clock can't do.
enum SlowClockLimit {
    case hibernate, switchDriver

    var reason: String {
        switch self {
        case .hibernate: String(localized: "時計を遅くした仮想マシンは休止できません。")
        case .switchDriver: String(localized: "仮想化方式を変更するには、時計の速さを「Mac と同じ」に戻してください。")
        }
    }
}
