import Foundation

/// Which VM uses which USB board (docs/30, stage 5C). Kept on the Mac rather than with the VM, and
/// by the VM's machine identifier: a copy of the VM must not work the real parts too.
public struct BoardRoutes: Codable, Equatable, Sendable {
    public struct Unusable: Error, CustomStringConvertible {
        public let description: String
    }

    static let fileName = "board-routes.json"

    private var version = 1
    /// By the board's serial number.
    public private(set) var targets: [String: USBTarget] = [:]

    public init() {}

    public func serial(for target: USBTarget) -> String? { targets.first { $0.value == target }?.key }

    /// A VM has one board at most, and a board one VM. Forgets the VMs that are gone.
    public mutating func assign(_ serial: String?, to target: USBTarget) {
        targets = targets.filter { $0.value != target && $0.value.matches(instanceDir: URL(filePath: $0.value.instanceDir)) }
        if let serial { targets[serial] = target }
    }

    /// `support` is the app's Application Support folder.
    public static func load(support: URL) throws -> BoardRoutes {
        let file = support.appending(path: fileName)
        guard let data = try CheckedFile.read(file, limit: 1 << 20) else { return BoardRoutes() }
        guard let routes = try? JSONDecoder().decode(BoardRoutes.self, from: data), routes.version == 1 else {
            throw Unusable(description: "\(fileName) is damaged or of a newer HanaLima")
        }
        return routes
    }

    public func save(support: URL) throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try CheckedFile.write(encoder.encode(self), to: support.appending(path: Self.fileName), replacing: true)
    }
}
