import Dispatch
import Foundation

public enum BoardTapeCommand: String, Codable, Sendable {
    case record
    /// Ends the recording and writes it to the VM's file, in place of the one before.
    case save
    /// Ends the recording without a file.
    case discard
    /// Replays the VM's file.
    case replay
    /// The simulation goes on.
    case endReplay
}

public struct BoardTapeStatus: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case idle, recording, saving, replaying }
    /// Why it ended by itself.
    public enum End: String, Codable, Sendable { case guestRestarted, tooLong, notSaved }

    public let state: State
    /// Entries recorded or replayed so far.
    public let done: Int
    /// Of the recording that is being replayed.
    public let total: Int
    /// The replay has stopped here.
    public let mismatch: BoardMismatch?
    public let lastEnd: End?

    public init(state: State, done: Int = 0, total: Int = 0, mismatch: BoardMismatch? = nil, lastEnd: End? = nil) {
        self.state = state
        self.done = done
        self.total = total
        self.mismatch = mismatch
        self.lastEnd = lastEnd
    }
}

/// Stands between the devices of a board and its simulated parts: lets everything pass, records
/// it, or answers from a recording. Not safe to use from two threads at once.
public final class BoardTape {
    /// The driver answers with the name, and the app says it in the person's language.
    public enum Refusal: String, Error, Sendable {
        /// Recording or replaying already, or not at all.
        case wrongState
        /// A program in the guest holds a line, or is in the middle of a transfer.
        case inUse
        /// The recording is of a board with other lines or wires, or has a bus and this one doesn't.
        case otherBoard
        /// What the guest gets comes from the recording.
        case replaying
        /// A fault is in, of which a recording wouldn't tell.
        case faulted
        case empty, missing, unusable, notSaved
    }

    private enum Mode {
        case idle, recording(BoardRecording, start: UInt64, payload: Int), saving, replaying(BoardReplay)
    }

    private var mode = Mode.idle
    private var lastEnd: BoardTapeStatus.End?
    private let now: () -> UInt64

    public init(now: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) { self.now = now }

    public var isReplaying: Bool { if case .replaying = mode { true } else { false } }

    public var status: BoardTapeStatus {
        switch mode {
        case .idle: .init(state: .idle, lastEnd: lastEnd)
        case .recording(let recording, _, _): .init(state: .recording, done: recording.entries.count)
        case .saving: .init(state: .saving)
        case .replaying(let replay): .init(state: .replaying, done: replay.done, total: replay.total, mismatch: replay.mismatch)
        }
    }

    // MARK: - The person's commands

    /// The lines must be free, so that a replay can begin where the recording did.
    public func record(hasBus: Bool, gpio: BoardDefinition.GPIO?, outside: [Bool]) throws(Refusal) {
        guard case .idle = mode else { throw .wrongState }
        lastEnd = nil
        mode = .recording(BoardRecording(hasBus: hasBus, gpio: gpio, outside: outside), start: now(), payload: 0)
    }

    /// To be written to a file, and then `saved`.
    public func finishRecording() throws(Refusal) -> BoardRecording {
        guard case .recording(let recording, _, _) = mode else { throw .wrongState }
        guard !recording.entries.isEmpty else { throw .empty }
        mode = .saving
        return recording
    }

    public func saved(_ success: Bool) {
        lastEnd = success ? nil : .notSaved
        mode = .idle
    }

    public func discard() throws(Refusal) {
        guard case .recording = mode else { throw .wrongState }
        mode = .idle
    }

    public func replay(_ recording: BoardRecording, hasBus: Bool, gpio: BoardDefinition.GPIO?) throws(Refusal) {
        guard case .idle = mode else { throw .wrongState }
        guard recording.fits(hasBus: hasBus, gpio: gpio) else { throw .otherBoard }
        lastEnd = nil
        mode = .replaying(BoardReplay(recording, now: now()))
    }

    public func endReplay() throws(Refusal) {
        guard case .replaying = mode else { throw .wrongState }
        mode = .idle
    }

    /// Its lines are free again and its programs gone: neither can go on. Whether anything ended.
    public func guestRestarted() {
        switch mode {
        case .idle, .saving: return
        case .recording, .replaying: end(.guestRestarted)
        }
    }

    private func end(_ reason: BoardTapeStatus.End) {
        mode = .idle
        lastEnd = reason
    }

    // MARK: - What passes

    /// `time`: when the simulation is asked, by the clock of the tape.
    public func transfer(_ messages: [I2CMessage], time: UInt64, simulate: ([I2CMessage]) -> [I2CAnswer]) -> [I2CAnswer] {
        if case .replaying(var replay) = mode {
            mode = .idle  // Not a second copy of it while it changes.
            defer { mode = .replaying(replay) }
            return replay.transfer(messages)
        }
        let answers = simulate(messages)
        add(.i2c(messages, answers), time: time)
        return answers
    }

    /// A transfer that was answered elsewhere, but not while replaying.
    public func add(_ messages: [I2CMessage], answers: [I2CAnswer]) { add(.i2c(messages, answers)) }

    /// What to do before a GPIO request, and with it.
    public func prepare(_ request: GPIORequest) -> (inputs: [BoardChange], verdict: GPIOVerdict) {
        guard case .replaying(var replay) = mode else { return ([], .simulate) }
        mode = .idle
        defer { mode = .replaying(replay) }
        return replay.request(request, now: now())
    }

    public func add(_ request: GPIORequest, answer: UInt8?) { add(.gpio(request, answer: answer)) }
    public func addOutside(line: Int, high: Bool) { add(.outside(line: line, high: high)) }

    private func add(_ item: BoardRecording.Item, time: UInt64? = nil) {
        guard case .recording(var recording, let start, var payload) = mode else { return }
        mode = .idle
        recording.entries.append(.init(time: (time ?? now()) - start, item: item))
        payload += item.payload
        mode = .recording(recording, start: start, payload: payload)
        if recording.entries.count > BoardRecording.maxEntries || payload > BoardRecording.maxPayload { end(.tooLong) }
    }

    /// When (in uptime nanoseconds) the replay makes the next change from outside by itself.
    public var nextInput: UInt64? { if case .replaying(let replay) = mode { replay.nextInput } else { nil } }

    public func takeInputs() -> [BoardChange] {
        guard case .replaying(var replay) = mode else { return [] }
        mode = .idle
        defer { mode = .replaying(replay) }
        return replay.takeInputs(now: now())
    }
}
