import Foundation
import LimaKit

/// Follows the virtual board of one running VM (docs/30, stage 3A) while its tab is open: the
/// state, what happens between the guest and the board, and the person's changes.
@MainActor @Observable
final class BoardMonitor {
    enum Problem {
        /// The driver is from before there was a tab, or started without the board.
        case notInThisRun
        case noAnswer
    }

    private(set) var status: BoardStatus?
    /// The parts that the USB board is asked for, by address. The status doesn't name them.
    private(set) var realParts: [UInt8: String] = [:]
    private(set) var problem: Problem?
    /// Why the last change may not have been made.
    private(set) var changeError: String?
    /// Changes the driver hasn't confirmed yet, in order: what the controls show meanwhile.
    /// Each with the run it was made in: after a restart a line may be another one.
    private var changes: [(run: UUID, change: Change)] = []
    @ObservationIgnored private var isSending = false

    private enum Change { case value(BoardChange), tape(BoardTapeCommand), arm(BoardFault), clear(UUID) }

    /// One hasn't been answered yet.
    var isSendingTapeCommand: Bool { changes.contains { if case .tape = $0.change { true } else { false } } }
    private(set) var tapeError: String?
    var isSendingFault: Bool {
        changes.contains {
            switch $0.change {
            case .arm, .clear: true
            case .value, .tape: false
            }
        }
    }
    private(set) var faultError: String?

    /// Changes with `log`, which is too large to be observed (each change would copy it).
    private(set) var revision = 0
    @ObservationIgnored private(set) var log = BoardLog()

    var filter = BoardLog.Filter.all { didSet { change { $0.filter = filter } } }
    /// The rows stand still; events are still collected.
    var isFrozen = false { didSet { change { $0.isFrozen = isFrozen } } }

    /// Two events, or one twice: what is marked in the timeline and the list.
    struct Selection: Equatable {
        /// Sequence numbers, in the order they were chosen.
        var from, to: UInt64
        var range: ClosedRange<UInt64> { min(from, to)...max(from, to) }
    }
    var selection: Selection?

    private func change(_ body: (inout BoardLog) -> Void) {
        body(&log)
        if revision != log.revision { revision = log.revision }
        // Too old to be kept.
        if let selection, let first = log.rows.first, selection.range.lowerBound < first.sequence { self.selection = nil }
    }

    // MARK: - The person's changes

    func temperature(_ sensor: BoardStatus.Sensor) -> Double {
        changes.reversed().lazy.compactMap { if case .value(.temperature(sensor.address, let celsius)) = $0.change { celsius } else { nil } }.first ?? sensor.celsius
    }

    func value(_ value: BoardStatus.Part.Value, of address: UInt8) -> Double {
        changes.reversed().lazy.compactMap { if case .value(.value(address, value.name, let new)) = $0.change { new } else { nil } }.first ?? value.value
    }

    func isOutsideHigh(_ line: Int) -> Bool {
        if let high = changes.reversed().lazy.compactMap({ if case .value(.outside(line, let high)) = $0.change { high } else { nil } }).first { return high }
        // A control may be asked once more after the board has got fewer lines.
        guard let lines = status?.lines, lines.indices.contains(line) else { return false }
        return lines[line].outside
    }

    /// Only the latest position of a slider counts. The first change may be on its way already.
    func setTemperature(_ celsius: Double, at address: UInt8) {
        if changes.count > 1, case .value(.temperature(address, _)) = changes.last?.change { changes.removeLast() }
        add(.value(.temperature(address: address, celsius: celsius)))
    }

    func setValue(_ value: Double, of name: String, at address: UInt8) {
        if changes.count > 1, case .value(.value(address, name, _)) = changes.last?.change { changes.removeLast() }
        add(.value(.value(address: address, name: name, value)))
    }

    /// Every one is sent, even if the next undoes it: the guest waits for edges.
    func setOutside(_ high: Bool, of line: Int) {
        add(.value(.outside(line: line, high: high)))
    }

    private func add(_ change: Change) {
        guard let run = status?.runID else { return }
        changeError = nil
        changes.append((run, change))
    }

    func send(_ command: BoardTapeCommand) {
        guard !isSendingTapeCommand else { return }
        tapeError = nil
        add(.tape(command))
    }

    /// `run`: the one whose parts and lines the person chose from.
    func arm(_ target: BoardFault.Target, in run: UUID) { sendFault(.arm(BoardFault(target)), in: run) }
    func clear(_ fault: BoardFault, in run: UUID) { sendFault(.clear(fault.id), in: run) }

    private func sendFault(_ change: Change, in run: UUID) {
        guard !isSendingFault else { return }
        faultError = nil
        changes.append((run, change))
    }

    /// Never sent twice: the state read next tells whether it arrived. Returns what went wrong.
    private func command(_ request: DriverControl.Request, to dir: URL, timeout: TimeInterval = 2, refusal: (String) -> String?) async -> String? {
        do {
            if let board = try await Self.ask(request, dir, timeout: timeout).board { status = board }
            return nil
        } catch let failure as DriverControl.Failure where failure.isRefusal {
            return refusal(failure.description) ?? String(localized: "できませんでした。仮想マシンの状態が変わっています。")
        } catch {
            return String(localized: "操作が届いたか確かめられませんでした。いまの状態を見てください。")
        }
    }

    func clear() {
        selection = nil
        change { $0.clear(through: status?.lastEvent ?? 0) }
    }

    // MARK: - The driver

    /// One request at a time, so that an old answer can't undo what a later one said.
    func follow(_ instanceDir: URL, board: UUID?) async {
        while !Task.isCancelled {
            await sendChanges(instanceDir)
            if await !readMore(instanceDir, board: board) { try? await Task.sleep(for: .milliseconds(100)) }
        }
        // Made just before the tab was closed.
        await sendChanges(instanceDir)
    }

    /// A change stays in the list, for the controls, until it is answered.
    private func sendChanges(_ dir: URL) async {
        // The last one of a closed tab may still be at it.
        guard !isSending else { return }
        isSending = true
        defer { isSending = false }
        while let (run, change) = changes.first {
            switch change {
            case .value(let change): await send(change, in: run, to: dir)
            case .tape(let command):
                // Long enough to read or write the largest recording.
                tapeError = await self.command(.init(op: .boardTape, boardRun: run, boardTape: command), to: dir, timeout: 30) { BoardTape.Refusal(rawValue: $0)?.message }
            case .arm(let fault):
                faultError = await command(.init(op: .boardArm, boardRun: run, boardFault: fault), to: dir) { BoardFault.Refusal(rawValue: $0)?.message }
            case .clear(let id):
                faultError = await command(.init(op: .boardClear, boardRun: run, boardFaultID: id), to: dir) { BoardFault.Refusal(rawValue: $0)?.message }
            }
            changes.removeFirst()
        }
    }

    /// Never sent twice: the state read next tells whether it arrived.
    private func send(_ change: BoardChange, in run: UUID, to dir: URL) async {
        do {
            if let board = try await Self.ask(.init(op: .boardSet, boardRun: run, boardChange: change), dir).board { status = board }
        } catch let failure as DriverControl.Failure where failure.isRefusal {
            changeError = String(localized: "変更できませんでした。仮想マシンか線の状態が変わっています。")
        } catch {
            changeError = String(localized: "変更が届いたか確かめられませんでした。いまの値を見てください。")
        }
    }

    /// Whether there is more to read right away.
    private func readMore(_ dir: URL, board id: UUID?) async -> Bool {
        do {
            let answer = try await Self.ask(.init(op: .boardTrace, boardRun: status?.runID, boardAfter: log.last), dir)
            guard !Task.isCancelled, let board = answer.board, let events = answer.boardEvents else { return false }
            if board.runID != status?.runID {
                // It can't be changed while the VM runs. Without it only the meanings are missing.
                let definition = await Self.definition(dir, id)
                selection = nil
                let revision = log.revision
                log = BoardLog(after: revision, board: definition ?? .init())
                realParts = definition?.realPartNames ?? [:]
                log.isFrozen = isFrozen
                changeError = nil
                tapeError = nil
                faultError = nil
                filter = .all
            }
            if status != board { status = board }
            problem = nil
            change { $0.add(events, status: board) }
            return !events.isEmpty && log.last < board.lastEvent
        } catch {
            guard !Task.isCancelled else { return false }
            problem = (error as? DriverControl.Failure)?.isRefusal == true ? .notInThisRun : .noAnswer
            return false
        }
    }

    @concurrent private nonisolated static func definition(_ dir: URL, _ id: UUID?) async -> BoardDefinition? {
        id.flatMap { try? BoardDefinition.load(instanceDir: dir, id: $0) }
    }

    @concurrent private nonisolated static func ask(_ request: DriverControl.Request, _ dir: URL, timeout: TimeInterval = 2) async throws -> DriverControl.Response {
        try DriverControl.send(request, instanceDir: dir, timeout: timeout)
    }
}
