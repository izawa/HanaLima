import Foundation
import LimaKit

/// The fault-injecting disk (docs/27): the app side. The settings tab creates, detaches,
/// re-attaches and deletes the raw file; the 障害 tab arms and clears faults through the driver's
/// control socket. Stage 3 contract shared by the model and the views; bodies are filled in by
/// the model work.
extension AppModel {
    /// What the app knows about one VM's fault disk right now (`faultDiskStates[name]`).
    struct FaultDiskRuntime: Equatable, Sendable {
        /// The driver's `status.faultDisk`: true attached this boot, false not, nil an old driver.
        var attached: Bool?
        /// The last `faultStatus`, nil before the first answer.
        var status: FaultDiskStatus?
        /// The last poll got no answer (the driver is busy or gone); `status` is then stale.
        var unreachable = false
    }

    /// A power cut waiting for the person's confirmation (the 障害 tab shows a dialog).
    struct FaultArmPrompt: Identifiable, Sendable {
        let id = UUID()
        let name: String
        let runID: String
        let requestID: String
        let fault: DiskFaultSpec
    }

    /// The fault disk's UUID in the VM's effective configuration, or nil. HanaLima's driver only.
    func faultDiskID(_ name: String) -> UUID? { nil }

    /// Raw files in the VM's folder that are not attached (re-attach or delete them).
    func detachedFaultDisks(_ name: String) -> [FaultDiskImage.Entry] { [] }

    /// Why the settings section can't change the fault disk now, or nil.
    func faultDiskChangeBlocker(_ name: String) -> String? { nil }

    func createFaultDisk(_ name: String, bytes: Int64) {}
    func detachFaultDisk(_ name: String) {}
    func attachFaultDisk(_ name: String, id: UUID) {}
    /// Deletes a detached raw file. The caller has confirmed.
    func deleteFaultDisk(_ name: String, id: UUID) {}

    /// Starts or stops the 1-second `faultStatus` poll for the VM whose 障害 tab is shown.
    func watchFaultDisk(_ name: String?) {}

    /// Arms `fault`. A power cut is not sent: it is stored in `pendingFaultArm` for confirmation.
    func armFault(_ name: String, _ fault: DiskFaultSpec) {}
    func confirmFaultArm(_ prompt: FaultArmPrompt) {}
    func clearFault(_ name: String) {}

    /// The newest events first, at most `limit`.
    func faultEvents(_ name: String, limit: Int = 50) -> [DiskFaultEvent] { [] }
}
