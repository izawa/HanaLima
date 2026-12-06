import AppKit
import Darwin
import NetworkKit
import os

@MainActor
final class WiresharkViewer {
    static func executableURL() -> URL? {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.wireshark.Wireshark")
        return Bundle(url: url ?? URL(filePath: "/Applications/Wireshark.app"))?.executableURL
    }

    let network: String
    let follower: Task<CaptureFollower.Result, Never>
    private let runID: String
    private let captureID: String
    private var missingSince: ContinuousClock.Instant?
    private let finished = OSAllocatedUnfairLock(initialState: false)

    init(executable: URL, network: String, runID: String, capture: NetworkObservation.Capture) throws {
        self.network = network
        self.runID = runID
        self.captureID = capture.id

        let pipe = Pipe()
        let output = pipe.fileHandleForWriting
        // Close-on-exec on both ends: a child the app starts meanwhile (a console's shell) must
        // not hold the pipe open, or Wireshark never sees its end. Process hands the read end to
        // Wireshark as its standard input all the same.
        for fd in [output.fileDescriptor, pipe.fileHandleForReading.fileDescriptor] {
            guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
        guard fcntl(output.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let process = Process()
        process.executableURL = executable
        // -n: no name lookups, so the guests' addresses don't reach the Mac's resolver even when
        // the user's profile resolves names.
        process.arguments = ["-n", "-k", "-S", "-i", "-"]
        process.standardInput = pipe.fileHandleForReading
        try process.run()
        try pipe.fileHandleForReading.close()

        follower = Task { [finished] in
            await CaptureFollower.run(file: capture.file, to: output, isFinished: { finished.withLock { $0 } })
        }
    }

    /// The follower ends on its own once it sees the capture's file renamed. It may miss the
    /// rename (the user moved the final file on meanwhile): the helper's word that this capture
    /// ended ends it too; netd renames before it says so. A newer capture alone doesn't: the old
    /// writer may still be draining. A helper
    /// that is gone, silent or replaced for ten seconds never finishes the file: the follower
    /// then stops at what it has.
    func observe(_ sample: NetworkObservation?) {
        if let sample, sample.runID == runID, !sample.isStale(at: .now) {
            missingSince = nil
            if sample.capture?.id == captureID, sample.capture?.endedAt != nil { finished.withLock { $0 = true } }
        } else if let missingSince {
            if missingSince.duration(to: .now) > .seconds(10) { finished.withLock { $0 = true } }
        } else {
            missingSince = .now
        }
    }
}
