import Darwin
import Foundation
import Synchronization

/// Streams a capture that is still being written (docs/17) into a viewer's standard input:
/// from its first byte, through the records written meanwhile, to its end. The capture has
/// ended once its writer renamed `<file>.partial` to `<file>` (the open file is then the final
/// one), or when the caller says so (`isFinished`, for a helper that went away).
public enum CaptureFollower {
    public enum Result: Equatable, Sendable {
        case completed, viewerClosed, cancelled
        case failed(String)
    }

    /// Runs `follow` on a thread of its own (it blocks on the file and the pipe); cancelling the
    /// task stops it.
    public static func run(file: String, to output: FileHandle, isFinished: @escaping @Sendable () -> Bool,
                           sleep: @escaping @Sendable () -> Void = { Thread.sleep(forTimeInterval: 0.2) }) async -> Result {
        let cancelled = Mutex(false)
        nonisolated(unsafe) let output = output
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Thread.detachNewThread {
                    continuation.resume(returning: follow(file: file, to: output, isFinished: isFinished,
                                                          isCancelled: { cancelled.withLock { $0 } }, sleep: sleep))
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// Call on a background thread. Takes ownership of the output handle and closes it on return.
    /// The caller must set F_SETNOSIGPIPE before handing over the pipe.
    public static func follow(file: String, to output: FileHandle, isFinished: () -> Bool,
                              isCancelled: () -> Bool, sleep: () -> Void = { Thread.sleep(forTimeInterval: 0.2) }) -> Result {
        defer { try? output.close() }
        let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        var input = open(file + ".partial", flags)
        if input < 0 && errno == ENOENT { input = open(file, flags) }
        guard input >= 0 else { return failure(errno) }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0 else { return failure(errno) }
        guard info.st_mode & S_IFMT == S_IFREG else { return failure(EINVAL) }
        guard info.st_uid == getuid() else { return failure(EACCES) }

        // A full pipe must still let the user stop the view.
        let fd = output.fileDescriptor
        let outputFlags = fcntl(fd, F_GETFL)
        guard outputFlags >= 0, fcntl(fd, F_SETFL, outputFlags | O_NONBLOCK) == 0 else { return failure(errno) }
        var pipe = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var renamed = false  // kept: the final file may be moved on before the viewer drains it
        while !isCancelled() {
            // Asked before the read: a record written after it is read before the end counts.
            renamed = renamed || isFinal(input, path: file)
            let finished = renamed || isFinished()
            let count = read(input, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { return failure(errno) }
            if count == 0 {
                if finished { return .completed }
                // Notice a closed reader even when the capture has no new frames to write.
                if poll(&pipe, 1, 0) > 0, pipe.revents & Int16(POLLHUP | POLLERR) != 0 { return .viewerClosed }
                sleep()
                continue
            }

            var offset = 0
            while offset < count {
                if isCancelled() { return .cancelled }
                let written = buffer.withUnsafeBytes { write(fd, $0.baseAddress! + offset, count - offset) }
                if written < 0 {
                    switch errno {
                    case EINTR: continue
                    case EAGAIN:
                        if poll(&pipe, 1, 200) < 0 && errno != EINTR { return failure(errno) }
                        continue
                    case EPIPE: return .viewerClosed
                    default: return failure(errno)
                    }
                }
                offset += written
            }
        }
        return .cancelled
    }

    /// Whether `path` names the open file: the writer renamed it there, so nothing more comes.
    private static func isFinal(_ fd: Int32, path: String) -> Bool {
        var open = stat(), named = stat()
        return fstat(fd, &open) == 0 && lstat(path, &named) == 0 && open.st_dev == named.st_dev && open.st_ino == named.st_ino
    }

    private static func failure(_ code: Int32) -> Result {
        .failed(NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription)
    }
}
