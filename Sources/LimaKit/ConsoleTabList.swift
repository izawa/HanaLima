import Foundation

/// The shell tabs of one VM's console, by number ("シェル 1", "シェル 2", …), in strip order.
///
/// A VM has at most `limit` tabs. Past ten sessions on Lima's shared SSH connection, the
/// guest's sshd (MaxSessions) refuses more and ssh falls back to a connection of its own, which
/// works but warns in the terminal; each tab also holds two processes and a pty of the Mac's.
/// The last tab can't be closed (disconnect it instead).
public struct ConsoleTabList: Equatable, Sendable {
    public static let limit = 8

    public private(set) var numbers: [Int] = [1]
    public private(set) var selected = 1

    public init() {}

    public var canAdd: Bool { numbers.count < Self.limit }
    public var canClose: Bool { numbers.count > 1 }

    /// Adds a tab at the end with the smallest free number and selects it; nil at the limit.
    @discardableResult
    public mutating func add() -> Int? {
        guard canAdd else { return nil }
        let number = (1...).first { !numbers.contains($0) }!
        numbers.append(number)
        selected = number
        return number
    }

    /// Closes a tab; if it was selected, selects its right neighbour, else its left.
    public mutating func close(_ number: Int) {
        guard canClose, let index = numbers.firstIndex(of: number) else { return }
        numbers.remove(at: index)
        if selected == number { selected = numbers[min(index, numbers.count - 1)] }
    }

    public mutating func select(_ number: Int) {
        if numbers.contains(number) { selected = number }
    }
}
