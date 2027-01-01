import Foundation
import Synchronization
import Testing
@testable import LimaKit

@Suite struct USBBoardTests {
    private static let readID = [I2CMessage(address: 0x6B, .write([0])), I2CMessage(address: 0x6B, .read(1))]
    private static let id: [I2CAnswer] = [.ok([]), .ok([5])]

    private static func transfer(_ board: USBBoard, _ messages: [I2CMessage] = readID) async -> [I2CAnswer] {
        await withCheckedContinuation { continuation in board.transfer(messages) { continuation.resume(returning: $0) } }
    }

    private static func wait(_ board: USBBoard, for state: USBBoard.State) async throws {
        for _ in 0..<1000 where board.state != state { try await Task.sleep(for: .milliseconds(5)) }
        try #require(board.state == state)
    }

    /// Through a quiet time longer than a session lasts, and a session that ended all the same.
    @Test func keepsTheSession() async throws {
        let fake = try FakeUSBBoard()
        defer { fake.close() }
        let board = USBBoard(serial: FakeUSBBoard.serial, path: { fake.path }) { _ in }
        try await Self.wait(board, for: .connected)
        #expect(await Self.transfer(board) == Self.id)
        try await Task.sleep(for: .seconds(1.3))
        #expect(await Self.transfer(board) == Self.id)
        #expect(fake.hellos.withLock(\.self) == 1)

        // The transfer that finds the session ended is carried out in the next one, once.
        for _ in 0..<5 {
            let before = fake.transfers.withLock(\.self)
            fake.endsSession.withLock { $0 = true }
            #expect(await Self.transfer(board) == Self.id)
            #expect(fake.transfers.withLock(\.self) == before + 1)
        }
        // A PING that finds it ended begins the next one as well: the board isn't let go of, which
        // would fail the transfers until it is found again.
        for _ in 0..<3 {
            fake.endsSession.withLock { $0 = true }
            try await Task.sleep(for: .seconds(0.45))
            #expect(await Self.transfer(board) == Self.id)
        }
        #expect(await Self.transfer(board, [I2CMessage(address: 0x6B, .read(513))]) == [.failed(.unsupported)])
        board.close()
        #expect(await Self.transfer(board) == [.failed(.noBoard), .skipped])
    }

    /// The transfer isn't sent again, and later ones are answered.
    @Test func givesUpOnATransferWithoutAnAnswer() async throws {
        let fake = try FakeUSBBoard()
        defer { fake.close() }
        let board = USBBoard(serial: FakeUSBBoard.serial, path: { fake.path }) { _ in }
        try await Self.wait(board, for: .connected)
        fake.behavior.withLock { $0 = .swallows }
        let start = ContinuousClock.now
        #expect(await Self.transfer(board) == [.failed(.unknown), .failed(.unknown)])
        #expect((.seconds(0.9) ... .seconds(1.6)).contains(ContinuousClock.now - start))
        #expect(fake.transfers.withLock(\.self) == 1)
        fake.behavior.withLock { $0 = .answers }
        try await Task.sleep(for: .seconds(0.6))
        #expect(await Self.transfer(board) == Self.id)
    }

    /// The guest restarted, or the VM stopped, before its transfer was sent.
    @Test(arguments: [false, true]) func cancelsWhatIsNotSent(closes: Bool) async throws {
        let fake = try FakeUSBBoard()
        defer { fake.close() }
        let board = USBBoard(serial: FakeUSBBoard.serial, path: { fake.path }) { _ in }
        try await Self.wait(board, for: .connected)
        fake.behavior.withLock { $0 = .waits(0.5) }
        async let sent = Self.transfer(board)
        try await fake.waitForTransfer()
        async let queued = Self.transfer(board)
        try await Task.sleep(for: .milliseconds(100))
        if closes { board.close() } else { board.cancel() }
        #expect(await sent == Self.id)
        #expect(await queued == [.failed(.noBoard), .skipped])
        #expect(fake.transfers.withLock(\.self) == 1)
        if !closes { #expect(await Self.transfer(board) == Self.id) }
    }

    /// When `close` returns, the board has been told, so the program may end right after. A board
    /// that hangs doesn't hold that up for long.
    @Test(arguments: [false, true]) func saysGoodbye(hangs: Bool) async throws {
        let fake = try FakeUSBBoard()
        defer { fake.close() }
        let board = USBBoard(serial: FakeUSBBoard.serial, path: { fake.path }) { _ in }
        try await Self.wait(board, for: .connected)
        if hangs { fake.behavior.withLock { $0 = .dead } }
        let start = ContinuousClock.now
        board.close()
        #expect(ContinuousClock.now - start < .seconds(hangs ? 0.9 : 0.3))
        #expect(fake.goodbyes.withLock(\.self) == (hangs ? 0 : 1))
    }

    /// What a fault did to a transfer is for the board's LED. A board that wouldn't understand
    /// isn't told.
    @Test(arguments: [false, true]) func tellsOfFaults(isOld: Bool) async throws {
        let fake = try FakeUSBBoard(isOld: isOld)
        defer { fake.close() }
        let board = USBBoard(serial: FakeUSBBoard.serial, path: { fake.path }) { _ in }
        try await Self.wait(board, for: .connected)
        board.showFault(in: Self.readID, [.struck, .skipped])
        board.showFault(in: Self.readID, Self.id)
        // In the order of the calls: the transfer is behind the fault.
        #expect(await Self.transfer(board) == Self.id)
        board.showFault(in: [I2CMessage(address: 0x10, .write([1])), I2CMessage(address: 0x6B, .read(1))], [.ok([]), .altered([1], original: [5])])
        #expect(await Self.transfer(board) == Self.id)
        #expect(fake.strikes.withLock(\.self) == (isOld ? [] : [[1, 0x6B, 3], [2, 0x6B, 2]]))
        #expect(fake.hellos.withLock(\.self) == 1 && board.state == .connected)
        // A board whose session has ended doesn't take word of a fault. That is no reason to let
        // go of it: the transfer behind begins the next session, as it would without the fault.
        fake.endsSession.withLock { $0 = true }
        board.showFault(in: Self.readID, [.struck, .skipped])
        #expect(await Self.transfer(board) == Self.id)
        #expect(fake.hellos.withLock(\.self) == 2 && board.state == .connected)
        // Nor is it an error that the board is away.
        fake.behavior.withLock { $0 = .dead }
        try await Self.wait(board, for: .unusable)
        board.showFault(in: Self.readID, [.struck, .skipped])
        #expect(await Self.transfer(board, []) == [], "nothing to do, and nothing to fail")
    }

    /// The parts are those that have answered, until it is away.
    @Test func learnsItsParts() async throws {
        let fake = try FakeUSBBoard()
        defer { fake.close() }
        let board = USBBoard(serial: FakeUSBBoard.serial, path: { fake.path }) { _ in }
        try await Self.wait(board, for: .connected)
        _ = await Self.transfer(board, [I2CMessage(address: 0x4A, .write([0])), I2CMessage(address: 0x48, .read(2))])
        #expect(board.partAddresses == [0x48, 0x4A])
        fake.missing.withLock { $0 = [0x49] }
        _ = await Self.transfer(board, [I2CMessage(address: 0x10, .write([])), I2CMessage(address: 0x49, .read(2)), I2CMessage(address: 0x11, .read(2))])
        #expect(board.partAddresses == [0x10, 0x48, 0x4A])
        fake.behavior.withLock { $0 = .dead }
        try await Self.wait(board, for: .unusable)
        #expect(board.partAddresses.isEmpty)
        fake.behavior.withLock { $0 = .answers }
        try await Self.wait(board, for: .connected)
        #expect(board.partAddresses.isEmpty)
    }

    /// A guest can have transfers fail much faster than the board takes word of them. Only the last
    /// one waits, so the next transfer, or the goodbye, is never far behind.
    @Test func tellsOfTheLastFaultOnly() async throws {
        let fake = try FakeUSBBoard()
        defer { fake.close() }
        let board = USBBoard(serial: FakeUSBBoard.serial, path: { fake.path }) { _ in }
        try await Self.wait(board, for: .connected)
        fake.behavior.withLock { $0 = .waits(0.3) }
        async let busy = Self.transfer(board)
        try await fake.waitForTransfer()
        for _ in 0..<3000 { board.showFault(in: Self.readID, [.struck, .skipped]) }
        board.showFault(in: Self.readID, [.ok([]), .altered([1], original: [5])])
        #expect(await busy == Self.id)
        fake.behavior.withLock { $0 = .answers }
        let start = ContinuousClock.now
        #expect(await Self.transfer(board) == Self.id)
        #expect(ContinuousClock.now - start < .seconds(0.2))
        #expect(fake.strikes.withLock(\.self) == [[2, 0x6B, 3]])
    }

    /// What the driver can know of a transfer before it asks a fault about it.
    @Test func tellsWhatItWouldNotPassOn() async throws {
        let fake = try FakeUSBBoard(), isThere = Mutex(false)
        defer { fake.close() }
        let board = USBBoard(serial: FakeUSBBoard.serial, path: { isThere.withLock(\.self) ? fake.path : nil }) { _ in }
        let tooLong = [I2CMessage(address: 0x6B, .read(513))]
        #expect(board.refusal(of: Self.readID) == .noBoard)
        #expect(board.refusal(of: tooLong) == .unsupported)
        isThere.withLock { $0 = true }
        try await Self.wait(board, for: .connected)
        #expect(board.refusal(of: Self.readID) == nil && board.refusal(of: tooLong) == .unsupported)
        // A write of nothing is how a guest looks for a part. A read of nothing can't be ended.
        #expect(board.refusal(of: [I2CMessage(address: 0x6B, .write([]))]) == nil)
        #expect(board.refusal(of: Self.readID + [I2CMessage(address: 0x6B, .read(0))]) == .unsupported)
        // From the moment the port is let go of, not only once the board was looked for again.
        fake.behavior.withLock { $0 = .dead }
        _ = await Self.transfer(board)
        #expect(board.refusal(of: Self.readID) == .noBoard)
    }

    /// What it says of its lines: at the start, between requests, and after a transfer that took long.
    @Test func tellsOfItsLines() async throws {
        let fake = try FakeUSBBoard(), heard = Mutex<[[BoardInput]]>([])
        defer { fake.close() }
        fake.change(1)
        let board = USBBoard(serial: FakeUSBBoard.serial, path: { fake.path }) { inputs in
            // Each PING repeats the levels.
            heard.withLock { if inputs.contains(where: { $0.edges > 0 }) || $0.isEmpty { $0.append(inputs) } }
        } onChange: { _ in }
        func wait(for expected: [[BoardInput]]) async throws {
            for _ in 0..<200 where heard.withLock(\.count) < expected.count { try await Task.sleep(for: .milliseconds(5)) }
            #expect(heard.withLock(\.self) == expected)
        }
        let low = BoardInput(isHigh: false, edges: 0), high = BoardInput(isHigh: true, edges: 0)
        let first = [low, high, low, low]
        try await wait(for: [first])
        let start = ContinuousClock.now
        fake.change(0)
        let second = [BoardInput(isHigh: true, edges: 1), high, low, low]
        try await wait(for: [first, second])
        #expect(ContinuousClock.now - start < .milliseconds(200))  // Not with the next PING.

        fake.behavior.withLock { $0 = .waits(0.3) }
        async let sent = Self.transfer(board)
        try await fake.waitForTransfer()
        fake.change(1, edges: 2)
        #expect(await sent == Self.id)
        try await wait(for: [first, second, [high, BoardInput(isHigh: true, edges: 2), low, low]])
        #expect(board.state == .connected)
    }

    @Test func whatALineShows() {
        func values(_ isHigh: Bool, _ edges: Int, after previous: Bool) -> [Bool] { BoardInput(isHigh: isHigh, edges: edges).values(after: previous) }
        #expect(values(true, 1, after: false) == [true])
        #expect(values(true, 7, after: false) == [true, false, true])
        #expect(values(false, 3, after: true) == [false, true, false])
        #expect(values(false, 2, after: false) == [true, false])
        #expect(values(true, 40, after: true) == [false, true])
        // The first word of a session, and one that changed while nobody was connected.
        #expect(values(false, 0, after: false) == [])
        #expect(values(true, 0, after: false) == [true])
    }

    @Test func noticesABoardThatComesAndGoes() async throws {
        let fake = try FakeUSBBoard()
        defer { fake.close() }
        let box = Box()
        let board = USBBoard(serial: FakeUSBBoard.serial, path: { box.path.withLock(\.self) }) { state in box.states.withLock { $0.append(state) } }
        #expect(await Self.transfer(board) == [.failed(.noBoard), .skipped])
        box.path.withLock { $0 = fake.path }
        try await Self.wait(board, for: .connected)
        fake.behavior.withLock { $0 = .dead }
        try await Self.wait(board, for: .unusable)
        box.path.withLock { $0 = nil }
        try await Self.wait(board, for: .missing)
        box.path.withLock { $0 = fake.path }
        fake.behavior.withLock { $0 = .answers }
        try await Self.wait(board, for: .connected)
        #expect(await Self.transfer(board) == Self.id)
        #expect(box.states.withLock(\.self) == [.connected, .unusable, .missing, .connected])
    }

    /// Another board on the same port, perhaps after a mistake in the search.
    private static func change(_ board: USBBoard, _ pin: BoardDefinition.Pin, _ change: USBBoard.PinChange) async -> Bool {
        await withCheckedContinuation { done in board.change(pin, change) { done.resume(returning: $0) } }
    }

    @Test func drivesPins() async throws {
        let fake = try FakeUSBBoard(), heard = Mutex<[BoardInput]>([])
        defer { fake.close() }
        let board = USBBoard(serial: FakeUSBBoard.serial, path: { fake.path }) { inputs in heard.withLock { $0 = inputs } } onChange: { _ in }
        defer { board.close() }
        func outputs() -> [Int: Bool] { fake.outputs.withLock(\.self) }
        func levels() -> [Bool] { heard.withLock { $0.map(\.isHigh) } }
        try await Self.wait(board, for: .connected)
        // Nothing is there to be changed or let go of.
        #expect(await !Self.change(board, .gp26, .set(high: true)))
        #expect(await Self.change(board, .gp26, .release))
        #expect(fake.drives.withLock(\.self) == 0)

        // The other end of the wire has the value before the answer is there.
        #expect(await Self.change(board, .gp26, .begin(high: true)))
        #expect(levels() == [false, false, true, true] && outputs() == [2: true])
        #expect(await Self.change(board, .gp26, .set(high: false)))
        #expect(levels() == [false, false, false, false] && outputs() == [2: false])
        #expect(await Self.change(board, .gp14, .begin(high: true)))
        #expect(await Self.change(board, .gp26, .release))
        #expect(outputs() == [0: true])

        // A session that ended took the outputs along; only one that begins anew comes back.
        fake.endsSession.withLock { $0 = true }
        #expect(await !Self.change(board, .gp14, .set(high: true)))
        #expect(outputs() == [:])
        #expect(await !Self.change(board, .gp14, .set(high: true)))
        fake.endsSession.withLock { $0 = true }
        #expect(await Self.change(board, .gp14, .begin(high: true)))
        #expect(outputs() == [0: true])

        // What wasn't sent yet when the guest restarted never is.
        fake.behavior.withLock { $0 = .waits(0.3) }
        async let slow = Self.transfer(board)
        try await fake.waitForTransfer()
        async let late = Self.change(board, .gp26, .begin(high: true))
        try await Task.sleep(for: .milliseconds(50))
        let drives = fake.drives.withLock(\.self)
        board.releasePins()
        #expect(await !late)
        _ = await slow
        fake.behavior.withLock { $0 = .answers }
        #expect(await Self.change(board, .gp26, .begin(high: false)))
        #expect(outputs() == [2: false] && fake.drives.withLock(\.self) == drives + 2)

        // Without an answer nobody knows, so the connection ends, and with it all outputs.
        fake.behavior.withLock { $0 = .swallows }
        #expect(await !Self.change(board, .gp26, .set(high: true)))
        fake.behavior.withLock { $0 = .answers }
        let sent = fake.drives.withLock(\.self)
        for _ in 0..<200 where !outputs().isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(outputs() == [:])
        #expect(await !Self.change(board, .gp26, .set(high: true)))
        #expect(fake.drives.withLock(\.self) == sent)

        // Letting go works also when the board doesn't answer: the end of the connection does it.
        try await Self.wait(board, for: .connected)
        #expect(await Self.change(board, .gp26, .begin(high: true)))
        fake.behavior.withLock { $0 = .swallows }
        #expect(await Self.change(board, .gp26, .release))
    }

    /// It wouldn't answer, and the connection would end for that.
    @Test func asksNoOutputsOfABoardWithoutThem() async throws {
        let fake = try FakeUSBBoard(isOld: true)
        defer { fake.close() }
        let board = USBBoard(serial: FakeUSBBoard.serial, path: { fake.path }) { _ in }
        defer { board.close() }
        try await Self.wait(board, for: .connected)
        #expect(await !Self.change(board, .gp14, .begin(high: true)))
        #expect(await Self.transfer(board) == Self.id)
        #expect(fake.drives.withLock(\.self) == 0)
    }

    /// Its lines would be other pins.
    @Test func refusesAnotherKindOfBoard() async throws {
        let fake = try FakeUSBBoard(kind: 1)
        defer { fake.close() }
        let board = USBBoard(serial: FakeUSBBoard.serial, path: { fake.path }) { _ in }
        defer { board.close() }
        try await Self.wait(board, for: .otherKind)
        #expect(board.refusal(of: Self.readID) == .noBoard)
        #expect(await Self.transfer(board) == [.failed(.noBoard), .skipped])
        #expect(await !Self.change(board, .gp14, .begin(high: true)))
        #expect(fake.transfers.withLock(\.self) == 0 && fake.drives.withLock(\.self) == 0)
    }

    /// Lines that are pins of one kind must not become those of the other.
    @Test(arguments: [nil, USBBoard.Kind.rp2040Zero, .atomS3Lite], USBBoard.Kind.allCases)
    func takesTheKindThatThePinsAreOf(_ wanted: USBBoard.Kind?, _ kind: USBBoard.Kind) async throws {
        let fake = try FakeUSBBoard(kind: kind.rawValue)
        defer { fake.close() }
        let board = USBBoard(serial: FakeUSBBoard.serial, kind: wanted, path: { fake.path }) { _ in }
        defer { board.close() }
        let fits = wanted == nil || wanted == kind
        try await Self.wait(board, for: fits ? .connected : .otherKind)
        let output = kind.pins.first { $0.canBeOutput }!
        // The other kind has a pin in the same place.
        let other = BoardDefinition.Pin.allCases.first { $0.board != kind && $0.index == output.index }!
        #expect(await !Self.change(board, other, .begin(high: true)))
        #expect(await Self.change(board, output, .begin(high: true)) == fits)
        #expect(fake.outputs.withLock(\.self) == (fits ? [output.index: true] : [:]))
    }

    @Test func refusesAnotherBoard() async throws {
        let fake = try FakeUSBBoard()
        defer { fake.close() }
        let board = USBBoard(serial: "FFFFFFFFFFFFFFFF", path: { fake.path }) { _ in }
        try await Self.wait(board, for: .unusable)
        #expect(await Self.transfer(board) == [.failed(.noBoard), .skipped])
    }

    @Test func tellsWhatBecameOfEachMessage() {
        func answers(_ status: BoardProtocol.TransferResult.Status, _ message: Int?, _ byte: Int?, _ done: [[UInt8]]) -> [I2CAnswer] {
            USBBoard.answers(.init(status: status, message: message, byte: byte, answers: done), count: 3)
        }
        #expect(answers(.ok, nil, nil, [[], [5], []]) == [.ok([]), .ok([5]), .ok([])])
        #expect(answers(.noAddress, 1, 0, [[]]) == [.ok([]), .refused(byte: 0), .skipped])
        #expect(answers(.dataRefused, 0, 2, []) == [.refused(byte: 2), .skipped, .skipped])
        #expect(answers(.unsupported, 2, nil, []) == [.failed(.unsupported), .skipped, .skipped])
        #expect(answers(.clockHeld, 2, 1, [[], [5]]) == [.ok([]), .ok([5]), .failed(.clockHeld)])
        #expect(answers(.stuck, 0, nil, []) == [.failed(.lineStuck), .skipped, .skipped])
        #expect(answers(.timedOut, 1, nil, [[]]) == [.ok([]), .failed(.unknown), .skipped])
        #expect(answers(.wrongSession, nil, nil, []) == [.failed(.noBoard), .skipped, .skipped])
    }

    /// All a failed transfer leaves in a recording can be read back, and says the same to the guest.
    @Test func recordsFailures() throws {
        let messages = Self.readID + [I2CMessage(address: 0x6B, .read(2))]
        let tape = BoardTape()
        try tape.record(hasBus: true, gpio: nil, outside: [])
        let failures: [[I2CAnswer]] = [[.failed(.unknown), .failed(.unknown), .failed(.unknown)], [.ok([]), .failed(.clockHeld), .skipped], [.ok([]), .refused(byte: 0), .skipped]]
        for answers in failures { tape.add(messages, answers: answers) }
        let recording = try BoardRecording(tape.finishRecording().encoded())
        tape.saved(true)
        try tape.replay(recording, hasBus: true, gpio: nil)
        for answers in failures {
            #expect(tape.transfer(messages, time: DispatchTime.now().uptimeNanoseconds) { _ in Issue.record("not from the recording"); return [] }.map(\.bytes) == answers.map(\.bytes))
            #expect(recording.entries.contains { $0.item == .i2c(messages, answers) })
        }
        #expect(tape.status.mismatch == nil)
        for answers in failures.prefix(2) {
            let record = I2CRecord(Array(zip(messages, answers)).map { ($0, $1) }, duration: 0)
            #expect(record.messages.contains { $0.failure != nil } && !record.succeeded)
            #expect(throws: I2CWaveform.Impossible.notDone) { try I2CWaveform(record, speed: .standard) }
        }
    }

    @Test func oneBoardForOneVM() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "board-routes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        func target(_ name: String) throws -> USBTarget {
            let dir = folder.appending(path: name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(UUID().uuidString.utf8).write(to: dir.appending(path: "vz-identifier"))
            return try #require(USBTarget(instanceDir: dir))
        }
        let a = try target("a"), b = try target("b")
        var routes = try BoardRoutes.load(support: folder)
        #expect(routes == BoardRoutes())
        routes.assign("1", to: a)
        routes.assign("2", to: b)
        routes.assign("3", to: a)
        #expect(routes.targets == ["3": a, "2": b])
        try routes.save(support: folder)
        #expect(try BoardRoutes.load(support: folder).serial(for: b) == "2")
        // A VM made again in the same folder, as a copy or a renamed one, is another VM.
        let again = try target("b")
        #expect(routes.serial(for: again) == nil)
        routes.assign(nil, to: a)
        #expect(routes == BoardRoutes())
        try Data("{\"version\":2,\"targets\":{}}".utf8).write(to: folder.appending(path: "board-routes.json"))
        #expect(throws: BoardRoutes.Unusable.self) { try BoardRoutes.load(support: folder) }
    }

    private final class Box: Sendable {
        let path = Mutex<String?>(nil), states = Mutex<[USBBoard.State]>([])
    }
}
