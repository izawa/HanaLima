import Foundation

extension LimaInstance {
    public var faultDiskID: UUID? {
        guard usesHanaLimaDriver else { return nil }
        return config.flatMap(FaultDiskImage.configuredID(in:))
    }
}

/// Operations that need a decision based on the configured disk, even while the VM is stopped.
public enum FaultDiskPolicy: Sendable {
    case hibernate, snapshotCreate, snapshotApply, snapshotDelete, copyFromSnapshot, export, disposable, switchDriver

    public func refused(with disk: UUID?) -> Bool {
        guard disk != nil else { return false }
        return switch self {
        case .hibernate, .snapshotCreate, .snapshotApply, .copyFromSnapshot, .export, .disposable, .switchDriver: true
        case .snapshotDelete: false
        }
    }

    /// Check the proposed settings together so one edit can detach and switch drivers.
    public static func conflict(in config: InstanceConfig) -> Self? {
        conflict(vmType: config.vmType, disk: config.faultDiskID, disposable: config.disposable)
    }

    /// Leave unrelated fields in the unvalidated YAML to Lima. An omitted vmType is inherited
    /// from _config, so it is only safe when `current` (the lima.yaml it replaces) omits it too.
    public static func conflict(in raw: JSONValue, replacing current: JSONValue?) -> Self? {
        let disk = FaultDiskImage.configuredID(in: raw)
        // `vmType: null` (Lima's templates) inherits like an omitted key.
        let vmType = raw["vmType"]?.stringValue ?? (current?["vmType"]?.stringValue == nil ? nil : "")
        return conflict(vmType: vmType, disk: disk, disposable: raw["vmOpts"]?["hanalima"]?["disposable"]?.boolValue)
    }

    private static func conflict(vmType: String?, disk: UUID?, disposable enabled: Bool?) -> Self? {
        // An omitted vmType can be inherited from _config/default.yaml.
        if let vmType, vmType.lowercased() != "hanalima", switchDriver.refused(with: disk) { return .switchDriver }
        if enabled == true, disposable.refused(with: disk) { return .disposable }
        return nil
    }
}
