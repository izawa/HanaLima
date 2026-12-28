import Foundation

/// A log file of output that the guest can cause. Past the limit it starts over: the guest must
/// not fill the Mac's disk, and readers take a shorter file for a new one. One thread writes.
final class CappedLog: @unchecked Sendable {
    private let file: FileHandle
    private let limit: Int
    private var written = 0

    /// Starts with an empty file.
    init(_ url: URL, limit: Int = 64 << 20) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        file = try FileHandle(forWritingTo: url)
        try? file.truncate(atOffset: 0)
        self.limit = limit
    }

    func write(_ data: Data) {
        if written + data.count > limit { try? file.truncate(atOffset: 0); written = 0 }
        try? file.write(contentsOf: data)
        written += data.count
    }

    func close() { try? file.close() }
}
