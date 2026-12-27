import Foundation
import Testing
@testable import NetworkKit

@Suite struct RelayQueueTests {
    private func message(_ command: UInt8, _ tag: UInt8 = 0) -> [UInt8] { [UInt8](repeating: 0, count: 16) + [command, tag, 0, 0] }

    @Test func keepsAnswersWhenFramesPileUp() {
        var queue = RelayQueue()
        for i in 0..<3000 {
            let taken = [queue.append(message(2)), queue.append(message(3, UInt8(i % 251)))]
            #expect(taken == [true, true])
        }
        #expect(queue.droppedFrames == UInt64(3000 - RelayQueue.frameLimit))
        var answers: [UInt8] = []
        queue.drain { if $0[16] == 3 { answers.append($0[17]) }; return true }
        #expect(answers == (0..<3000).map { UInt8($0 % 251) } && queue.isEmpty)
        // There is room again.
        let dropped = queue.droppedFrames
        _ = queue.append(message(2))
        #expect(queue.droppedFrames == dropped)
    }

    @Test func keepsWhatIsNotTaken() {
        var queue = RelayQueue(), room = 3, taken: [UInt8] = []
        for i in 0..<5 { _ = queue.append(message(3, UInt8(i))) }
        let take: ([UInt8]) -> Bool = { m in
            guard room > 0 else { return false }
            room -= 1
            taken.append(m[17])
            return true
        }
        queue.drain(take)
        room = 5
        queue.drain(take)
        #expect(taken == [0, 1, 2, 3, 4])
    }

    @Test func givesUpOnAGuestThatTakesNoAnswers() {
        var queue = RelayQueue()
        let taken = (0...RelayQueue.resultLimit).map { _ in queue.append(message(3)) }
        #expect(taken.last == false && taken.dropLast().allSatisfy(\.self))
    }
}

/// The helper with two made-up guests, over its real sockets. No VM and no launchd.
@Suite struct WirelessHelperTests {
    /// Next to the test bundle, where the build puts it.
    private static let helper: URL? = {
        final class Here {}
        var dir = Bundle(for: Here.self).bundleURL
        while dir.pathExtension != "xctest", dir.path != "/" { dir.deleteLastPathComponent() }
        let url = dir.deletingLastPathComponent().appending(path: "hanalima-netd")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }()

    @Test(.timeLimit(.minutes(1))) func carriesFramesBetweenGuests() async throws {
        let helper = try #require(Self.helper)
        let dir = URL(filePath: "/tmp/hlw-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let network = WirelessNetwork(name: "test"), nics = (0..<2).map { _ in UUID() }
        let definition = dir.appending(path: "wireless/\(network.id.uuidString.lowercased()).json")
        try FileManager.default.createDirectory(at: definition.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(network).write(to: definition)
        let socket = dir.appending(path: "s"), control = dir.appending(path: "c").path

        let process = Process()
        process.executableURL = helper
        process.arguments = ["--wireless", network.id.uuidString, "--socket", socket.path, "--control", control]
        process.environment = ["HANALIMA_SUPPORT_DIR": dir.path]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        defer { process.terminate(); process.waitUntilExit() }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: control) { try await Task.sleep(for: .milliseconds(20)) }

        func ask(_ changes: [LossTable.Change]? = nil) throws -> WirelessControl.Response {
            try JSONDecoder().decode(WirelessControl.Response.self, from: NetdControl.exchange(JSONEncoder().encode(WirelessControl.Request(changes: changes)), socketPath: control, timeout: 5))
        }
        let guests = try nics.map { try WirelessRelay.connect(nic: $0, to: socket) }
        defer { guests.forEach { close($0) } }
        for fd in guests { NetdControl.setTimeouts(read: 5, write: 5, of: fd) }
        // A copy of a VM has the same NIC.
        #expect(throws: NetdControl.Failure.self) { close(try WirelessRelay.connect(nic: nics[0], to: socket)) }

        let macs = [MACBytes([2, 0, 0, 0, 0, 1])!, MACBytes([2, 0, 0, 0, 0, 2])!]
        /// Sends data from one guest to the other and waits for the answer.
        func send(_ from: Int, tag: UInt8) throws -> Bool {
            let frame: [UInt8] = [8, 0, 0, 0] + macs[1 - from].bytes + macs[from].bytes + macs[0].bytes + [0, 0, tag]
            let t = HwsimMessage.Transmission(radio: Air.firstRadio, frame: frame, flags: 0, attempts: [.init(index: 0, count: 3)],
                                              cookie: [tag, 0, 0, 0, 0, 0, 0, 0], frequency: 2412)
            #expect(WirelessRelay.write(WirelessRelay.framed(HwsimMessageTests.encoded(t)), to: guests[from]))
            while true {
                let message = try #require(WirelessRelay.read(from: guests[from]))
                guard HwsimMessage.isResult(message) else { continue }
                #expect(attributes(message)[8] == t.cookie)
                return attributes(message)[4]!.le32(0) & 4 != 0
            }
        }
        _ = try send(1, tag: 1)  // tells the air where the second guest's address is
        #expect(try send(0, tag: 2))
        #expect(attributes(try #require(WirelessRelay.read(from: guests[1])))[3]?.last == 2)

        let away = LossTable.Direction(from: nics[0], to: nics[1])
        #expect(try ask([.init(away, dB: 200)]).losses == [.init(away, dB: 200)])
        #expect(try !send(0, tag: 3))
        #expect(throws: NetdControl.Failure.self) { if let error = try ask([.init(away, dB: 201)]).error { throw NetdControl.Failure(message: error) } }
        let state = try ask([.init(away, dB: nil)])
        #expect(state.losses.isEmpty && Set(state.connected.map(\.id)) == Set(nics))
        #expect(state.links.first { $0.direction == away }?.statistics.failed == 1)
        #expect(try send(0, tag: 4))

        // More than the helper writes in one go: each frame arrives once.
        _ = try #require(WirelessRelay.read(from: guests[1]))
        for i in 0..<400 {
            let frame: [UInt8] = [8, 0, 0, 0] + macs[1].bytes + macs[0].bytes + macs[0].bytes + [UInt8(i & 255), UInt8(i >> 8)] + [UInt8](repeating: 0, count: 1500)
            let t = HwsimMessage.Transmission(radio: Air.firstRadio, frame: frame, flags: 0, attempts: [.init(index: 11, count: 3)],
                                              cookie: [0, 0, 0, 0, 0, 0, 0, 0], frequency: 2412)
            #expect(WirelessRelay.write(WirelessRelay.framed(HwsimMessageTests.encoded(t)), to: guests[0]))
        }
        var arrived: [Int] = []
        while arrived.last != 399 {
            let message = try #require(WirelessRelay.read(from: guests[1])), frame = try #require(attributes(message)[3])
            arrived.append(Int(frame[22]) | Int(frame[23]) << 8)
        }
        #expect(arrived == Array(0..<400))

        // The NIC may come back once it has gone.
        shutdown(guests[0], SHUT_RDWR)
        for _ in 0..<100 where try ask().connected.count == 2 { try await Task.sleep(for: .milliseconds(20)) }
        close(try WirelessRelay.connect(nic: nics[0], to: socket))
    }

    @Test func theSocketPathsAreShortEnough() {
        // For a user name of up to 23 characters.
        #expect(WirelessNetwork.control(of: UUID()).path.utf8.count - NetworkPaths.supportDirectory.path.utf8.count + "/Users//Library/Application Support/HanaLima".utf8.count + 23 <= 103)
    }

    @Test func readsAddresses() {
        #expect(MACBytes(string: "02:00:00:00:00:ff")?.next.description == "02:00:00:00:00:00")
        for bad in ["", "02:00:00:00:00", "02:00:00:00:00:00:00", "2:0:0:0:0:0", "02:00:00:00:00:zz", "02:00:00:00:00:0'"] { #expect(MACBytes(string: bad) == nil) }
    }
}
