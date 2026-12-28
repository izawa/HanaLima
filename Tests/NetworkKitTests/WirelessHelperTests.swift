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

    @Test func writesEachMessageOnce() {
        var queue = RelayQueue(), written: [UInt8] = [], writes = 0
        for i in 0..<100 { _ = queue.append(message(3, UInt8(i))) }
        while !queue.isEmpty { written += queue.takeFramed(limit: 500); writes += 1 }
        #expect(writes == 5)  // 21 messages of 24 bytes
        #expect(written == (0..<100).flatMap { WirelessRelay.framed(message(3, UInt8($0))) })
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
        #expect(state.links.first { $0.link.direction == away }?.statistics.failed == 1)
        #expect(try send(0, tag: 4))

        // The first guest beacons as an open access point, and the second lets data show that it is connected.
        func pass(_ frame: [UInt8], from: Int, cookie: UInt8) {
            let t = HwsimMessage.Transmission(radio: Air.firstRadio, frame: frame, flags: 0, attempts: [.init(index: 0, count: 3)], cookie: [cookie, 0, 0, 0, 0, 0, 0, 0], frequency: 2412)
            #expect(WirelessRelay.write(WirelessRelay.framed(HwsimMessageTests.encoded(t)), to: guests[from]))
        }
        pass([0x80, 0, 0, 0] + [UInt8](repeating: 0xff, count: 6) + macs[0].bytes + macs[0].bytes + [0, 0] + [UInt8](repeating: 0, count: 12) + Elements.ht20, from: 0, cookie: 5)
        for tag in 6..<50 where try ask().stations.isEmpty {
            pass([8, 1, 0, 0] + macs[0].bytes + macs[1].bytes + macs[0].bytes + [0, 0, 1], from: 1, cookie: UInt8(tag))
            try await Task.sleep(for: .milliseconds(20))
        }

        // A scenario leaves a record, whose end comes without a frame on the air. One that is refused leaves none.
        let scenario = try LossScenario(tracks: [.init([away], [.init(tenths: 0, dB: 50), .init(tenths: 5, dB: 60)])])
        func run(_ scenario: LossScenario) throws -> WirelessControl.Response {
            let request = WirelessControl.Request(scenario: scenario, names: [nics[0].uuidString: "phone"])
            return try JSONDecoder().decode(WirelessControl.Response.self, from: NetdControl.exchange(JSONEncoder().encode(request), socketPath: control, timeout: 5))
        }
        let runs = dir.appending(path: "wireless/runs/\(network.id.uuidString.lowercased())")
        func records() throws -> [ScenarioRecord] { try ScenarioRecord.files(in: runs).map { try #require(ScenarioRecord(Data(contentsOf: $0))) } }
        #expect(try run(scenario).scenario?.id == scenario.id)
        #expect(try run(LossScenario(tracks: scenario.tracks)).error != nil)
        // Also the same again, whose file is there already.
        #expect(try run(scenario).error != nil)
        #expect(try records().map(\.start.scenario) == [scenario])
        while try ask().scenario != nil { try await Task.sleep(for: .milliseconds(5)) }
        // Whole as soon as the helper says that it is over.
        #expect(try records()[0].end == .init(time: 0.5, wasStopped: false) && records()[0].start.names == [nics[0].uuidString: "phone"])
        #expect(try records()[0].events.count == 1 && records()[0].events.first?.connection?.station == nics[1] && records()[0].events.first?.connection?.time == 0)

        // One in place of another: each record has its own end.
        let long = try LossScenario(tracks: [.init([away], [.init(tenths: 0, dB: 50), .init(tenths: 600, dB: 60)])])
        #expect(try run(long).error == nil)
        let next = try LossScenario(tracks: scenario.tracks)
        _ = try NetdControl.exchange(JSONEncoder().encode(WirelessControl.Request(scenario: next, stops: long.id)), socketPath: control, timeout: 5)
        func end(_ scenario: LossScenario) throws -> ScenarioRecord.End? { try records().first { $0.id == scenario.id }?.end }
        for _ in 0..<100 where try end(next) == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(try end(long)?.wasStopped == true && end(next) == .init(time: 0.5, wasStopped: false))
        #expect(try records().allSatisfy { $0.events.count == 1 })
        // Nor is there one of a request that fails for another reason.
        _ = try NetdControl.exchange(JSONEncoder().encode(WirelessControl.Request(changes: [.init(away, dB: 201)], scenario: LossScenario(tracks: scenario.tracks))), socketPath: control, timeout: 5)
        #expect(try records().count == 3)

        // The NIC may come back once it has gone.
        shutdown(guests[0], SHUT_RDWR)
        for _ in 0..<100 where try ask().connected.count == 2 { try await Task.sleep(for: .milliseconds(20)) }
        close(try WirelessRelay.connect(nic: nics[0], to: socket))
    }

    @Test func keepsTheLastRunsAndSoManyChanges() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "hanalima-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let track = LossScenario.Track([.init(from: UUID(), to: UUID())], [.init(tenths: 0, dB: 50), .init(tenths: 9, dB: 50)])
        let change = ScenarioRecord.Connection(time: 0.1, isConnected: true, station: UUID(), stationAddress: "a", accessPoint: UUID(), accessPointAddress: "b", frequency: 2412, signal: -30)
        var last: UUID?
        for i in 0..<25 {
            let scenario = try LossScenario(tracks: [track])
            let recorder = try ScenarioRecorder(.init(date: .now, scenario: scenario, names: [:]), in: dir) { Issue.record($0) }
            recorder.append(Array(repeating: .init(connection: change), count: i == 24 ? 2003 : 1))
            if i == 24 {
                let other = ScenarioRecord.Connection(time: 0.2, isConnected: true, station: UUID(), stationAddress: "c", accessPoint: change.accessPoint, accessPointAddress: "b", frequency: 2412, signal: -30)
                recorder.append([.init(connection: other)])
            }
            recorder.append([.init(end: .init(time: 0.9, wasStopped: true))])
            recorder.deleteOldest()
            recorder.flush()
            last = scenario.id
        }
        let files = ScenarioRecord.files(in: dir)
        #expect(files.count == ScenarioRecord.runLimit)
        let file = try #require(files.first { $0.lastPathComponent == "\(last!.uuidString.lowercased()).jsonl" })
        var data = try Data(contentsOf: file)
        #expect(ScenarioRecord(data)?.events.count == 2001 && ScenarioRecord(data)?.end?.omitted == 3, "one NIC's share is full, the other's isn't")
        // Cut off in the middle of a line.
        data.removeLast(10)
        #expect(ScenarioRecord(data)?.events.count == 2001 && ScenarioRecord(data)?.end == nil)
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

private extension ScenarioRecord.Event {
    var connection: ScenarioRecord.Connection? { if case .connection(let c) = self { c } else { nil } }
}
