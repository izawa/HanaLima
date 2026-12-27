import Foundation
import NetworkKit
import Observation
import WirelessKit

/// Talks to the helper of one network while its window is open: one request at a time, each with
/// the newest of the losses asked for since the last, so that a slider can't outrun it.
@MainActor @Observable
final class WirelessMonitor {
    private(set) var response: WirelessControl.Response?
    private(set) var failure: String?
    private var waiting: [LossTable.Direction: Double] = [:]
    private var sent: [LossTable.Direction: Double] = [:]

    /// What the helper hasn't answered yet.
    var asked: [LossTable.Change] { sent.merging(waiting) { $1 }.map { .init($0, dB: $1) } }

    func set(_ directions: [LossTable.Direction], dB: Double) {
        for direction in directions { waiting[direction] = dB }
    }

    /// Until the task is cancelled. The first request also registers the network.
    func run(_ id: UUID, _ tool: WirelessNetworks) async {
        var isRegistered = false
        while !Task.isCancelled {
            sent = waiting
            waiting = [:]
            let changes = sent.isEmpty ? nil : sent.map { LossTable.Change($0, dB: $1) }
            do {
                response = try await Self.send(changes, to: id, isRegistered ? nil : tool)
                isRegistered = true
                failure = nil
            } catch {
                failure = AppModel.wirelessMessage(error)
                response = nil
                isRegistered = false
            }
            sent = [:]
            for _ in 0..<20 where waiting.isEmpty && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        }
    }

    /// Waits until everything asked for has reached the helper, or has failed.
    func settle() async {
        while !asked.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
    }

    @concurrent private nonisolated static func send(_ changes: [LossTable.Change]?, to id: UUID, _ tool: WirelessNetworks?) async throws -> WirelessControl.Response {
        if let tool { try tool.ask(id, changes) } else { try WirelessControl.send(.init(changes: changes), to: id) }
    }
}
