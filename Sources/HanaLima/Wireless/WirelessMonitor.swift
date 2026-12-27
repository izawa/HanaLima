import Foundation
import NetworkKit
import Observation
import WirelessKit

/// Talks to the helper of one network while its window is open: one request at a time, each with
/// the newest of the losses asked for since the last, so that a slider can't outrun it.
@MainActor @Observable
final class WirelessMonitor {
    private(set) var response: WirelessControl.Response?
    /// When `response` came, on a clock that stops while the Mac sleeps, as the helper's does.
    private(set) var answered = SuspendingClock.now
    private(set) var failure: String?
    private var waiting: [LossTable.Direction: Double] = [:]
    private var sent: [LossTable.Direction: Double] = [:]
    private var isRunning = false
    /// Counts the changes that never reached the helper.
    private var lost = 0
    /// Counts the answers and failures.
    private var rounds = 0
    private var isHurried = false

    /// What the helper hasn't answered yet.
    var asked: [LossTable.Change] { sent.merging(waiting) { $1 }.map { .init($0, dB: $1) } }

    func set(_ directions: [LossTable.Direction], dB: Double) {
        for direction in directions { waiting[direction] = dB }
    }

    /// Until the task is cancelled. The first request also registers the network.
    func run(_ id: UUID, _ tool: WirelessNetworks) async {
        var isRegistered = false
        isRunning = true
        defer { isRunning = false }
        // What was asked for just before the window closed still goes out.
        while !Task.isCancelled || !waiting.isEmpty {
            sent = waiting
            waiting = [:]
            let changes = sent.isEmpty ? nil : sent.map { LossTable.Change($0, dB: $1) }
            do {
                // In a task of its own: closing the window cancels this one.
                response = try await Task { [id, tool = isRegistered ? nil : tool] in try await Self.send(changes, to: id, tool) }.value
                answered = .now
                isRegistered = true
                failure = nil
            } catch {
                failure = AppModel.wirelessMessage(error)
                response = nil
                isRegistered = false
                if changes != nil { lost += 1 }
            }
            sent = [:]
            rounds += 1
            for _ in 0..<20 where waiting.isEmpty && !isHurried && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        }
    }

    /// Waits until everything asked for has reached the helper. False when something didn't.
    func settle() async -> Bool {
        let before = lost
        while !asked.isEmpty, isRunning { try? await Task.sleep(for: .milliseconds(50)) }
        return asked.isEmpty && lost == before
    }

    /// Waits for the state as it is from now on.
    func refresh() async {
        // The next answer may be to a question asked before.
        let enough = rounds + 2
        isHurried = true
        defer { isHurried = false }
        while rounds < enough, isRunning { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @concurrent private nonisolated static func send(_ changes: [LossTable.Change]?, to id: UUID, _ tool: WirelessNetworks?) async throws -> WirelessControl.Response {
        if let tool { try await tool.ask(id, changes) } else { try WirelessControl.send(.init(changes: changes), to: id) }
    }
}
