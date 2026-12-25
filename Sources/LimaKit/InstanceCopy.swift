import Foundation

/// Copying a VM: `limactl clone`, then what Lima leaves to HanaLima.
///
/// `limactl clone` copies the instance folder with APFS clones (instant, and no space until
/// either VM writes) and gives the copy a new hostname, MAC addresses, VZ machine identifier,
/// SSH port and host keys. It also copies things that must not be shared or don't belong to the
/// copy, handled here: a link to a moved disk (see `ExternalDisk.owner(sharingWith:)`),
/// MAC addresses set by hand in `lima.yaml`, the source's logs and HanaLima's record.
public enum InstanceCopy {
    /// `--set` expressions for `limactl clone`: drop hand-set MAC addresses, which would
    /// otherwise put two VMs on a network with the same address.
    public static func cloneExpressions(sourceConfig: String) -> [String] {
        sourceConfig.contains("macAddress:") ? ["del(.networks[].macAddress)"] : []
    }

    /// The copy starts with empty host agent, serial and fault disk logs.
    static let copiedLogs = ["ha.stdout.log", "ha.stderr.log", "serial.log", "serialp.log", "serialv.log", DiskFaultEvent.logName]

    /// After `limactl clone`: empties the copied logs, removes the original's power cut records and
    /// images, gives the copy its own disk if it shares a moved one, and writes its record with the
    /// source as parent.
    public static func finish(copyDir: URL, name: String, source: InstanceMetadata?, sourceName: String,
                              snapshot: String? = nil, note: String, progress: @escaping @Sendable (Double) -> Void) async throws -> InstanceMetadata {
        for log in copiedLogs {
            // Never truncate a link's target, which could be the original VM's log.
            let fd = open(copyDir.appending(path: log).path, O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var info = stat()
            if fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 {
                _ = ftruncate(fd, 0)
            }
        }
        try FaultCutStore.removeAll(instanceDir: copyDir)
        try FaultCutImage.removeAll(instanceDir: copyDir)
        try BoardRecording.remove(instanceDir: copyDir)
        if ExternalDisk.owner(sharingWith: copyDir) != nil {
            try await ExternalDisk.separate(instanceDir: copyDir, name: name, progress: progress)
        }
        let parent = source.map { InstanceMetadata.Parent(id: $0.id, name: sourceName, copiedAt: .now, snapshot: snapshot) }
        let meta = InstanceMetadata(instanceDir: copyDir, parent: parent, note: note)
        try meta.save()
        return meta
    }
}
