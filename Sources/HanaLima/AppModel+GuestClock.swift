import Foundation
import LimaKit

/// A guest with a clock of its own: slower than the Mac's, or at another date (docs/36, `GuestClock`).
extension AppModel {
    /// The setting as Lima reports it; only HanaLima's driver reads it.
    func clock(_ name: String) -> GuestClock.Setting {
        guard let instance = instance(named: name), instance.usesHanaLimaDriver else { return GuestClock.Setting() }
        return Self.clockSetting(instance) ?? GuestClock.Setting()
    }

    /// nil: a value the driver refuses.
    static func clockSetting(_ instance: LimaInstance) -> GuestClock.Setting? {
        GuestClock.setting(instance.config?["vmOpts"]?["hanalima"])
    }

    static func clockSpeedText(_ divisor: Int) -> String {
        String(localized: "\((1 / Double(divisor)).formatted()) 倍")
    }

    /// In UTC, as the setting and the 2038 limit are.
    static func clockStartText(_ start: Date) -> String {
        start.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits) UTC",
                                  timeZone: .gmt, calendar: Calendar(identifier: .gregorian)))
    }

    /// Why `name` can't have a clock of its own, or nil. The guests it was tried with: their
    /// systemd lets HanaLima stop the time services, and their kernels take the power button.
    func guestClockBlocker(_ name: String) -> String? {
        guard let os = metadata[name]?.lastObservedOS?.name else {
            return String(localized: "一度起動して、最初の起動の準備が終わってから選んでください。")
        }
        guard ["Ubuntu", "Fedora"].contains(where: os.hasPrefix) else {
            return String(localized: "時計を変えられるのは、Ubuntu と Fedora の仮想マシンだけです。")
        }
        if isHibernated(name) {
            return String(localized: "休止の状態が残っています。再開するか、保存した状態を捨ててから選んでください。")
        }
        return nil
    }

    /// Saves the clock of a stopped VM (from its next start on); returns what went wrong.
    func setClockNow(_ name: String, _ change: ClockChange) async -> String? {
        guard let client, let instance = instance(named: name) else { return "not found" }
        do {
            let original = InstanceConfig(raw: try JSONValue.parseYAML(client.configYAML(of: instance)), effective: instance.config)
            var changed = original
            change.apply(to: &changed)
            let expressions = changed.setExpressions(comparedTo: original)
            if let error = await perform(.edit, on: name, client.edit(name, set: expressions)) { return error }
        } catch {
            return error.localizedDescription
        }
        guard await refreshAndReadList() != nil else { return "saved, but Lima's list can't be read to check it" }
        return self.instance(named: name).map(change.isDone) == true ? nil : "the clock is saved in its lima.yaml, but Lima reports another one: _config/override.yaml overrides it"
    }
}

/// What to change of a VM's clock; the rest stays as it is, also a value the driver refuses.
struct ClockChange: Equatable {
    var divisor: Int?
    /// As in lima.yaml; "" for the Mac's date.
    var start: String?

    func apply(to config: inout InstanceConfig) {
        if let divisor { config.clockDivisor = divisor }
        if let start { config.clockStart = start }
    }

    func applied(to instance: LimaInstance) -> InstanceConfig {
        var config = InstanceConfig(raw: .object([:]), effective: instance.config)
        apply(to: &config)
        return config
    }

    func isDone(_ instance: LimaInstance) -> Bool {
        applied(to: instance).setExpressions(comparedTo: InstanceConfig(raw: .object([:]), effective: instance.config)).isEmpty
    }

    /// nil: as it is or the Mac's.
    var startDate: Date? { try? GuestClock.start(start.map(JSONValue.string)) }
    var hasPassed: Bool { startDate.map { $0 <= .now } ?? false }

    var text: String {
        [divisor.map { "clock divisor \($0)" }, start.map { $0.isEmpty ? "the Mac's date" : "from \($0)" }]
            .compactMap(\.self).joined(separator: ", ")
    }
}

/// What a VM with a clock of its own can't do.
enum GuestClockLimit {
    case hibernate, switchDriver

    var reason: String {
        switch self {
        case .hibernate: String(localized: "ゲストの時計を変えた仮想マシンは休止できません。")
        case .switchDriver: String(localized: "仮想化方式を変更するには、ゲストの時計の設定を Mac と同じに戻してください。")
        }
    }
}
