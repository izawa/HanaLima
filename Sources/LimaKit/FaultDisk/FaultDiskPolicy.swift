import Foundation

extension LimaInstance {
    public var faultDiskID: UUID? {
        guard usesHanaLimaDriver else { return nil }
        return FaultDiskImage.parseID(config?["vmOpts"]?["hanalima"]?["faultDisk"]?.stringValue)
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
        if config.vmType?.lowercased() != "hanalima", switchDriver.refused(with: config.faultDiskID) { return .switchDriver }
        if config.disposable == true, disposable.refused(with: config.faultDiskID) { return .disposable }
        return nil
    }
}
