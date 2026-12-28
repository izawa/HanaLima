import Foundation
import NetworkKit

/// Serves one simulated Wi-Fi network (docs/35): each connection is a VM's radio, whose frames go
/// through the `Air` they share. Never returns.
func serveWireless(_ id: UUID, socket: String?, control: String?, idleTimeout: TimeInterval) -> Never {
    let network: WirelessNetwork, losses: LossTable
    do {
        network = try WirelessNetwork.load(id)
        losses = try network.lossTable()
    } catch {
        fail("cannot use \(WirelessNetwork.definition(of: id).path): \(error)")
    }
    guard let listener = socket.map(bindSocket) ?? launchdSocket() else { fail("no launchd socket; pass --socket PATH to run standalone") }
    signal(SIGPIPE, SIG_IGN)
    let hub = WirelessHub(id, air: Air(losses: losses, seed: .random(in: .min ... .max)))
    log("wireless network \(network.name): ready")
    if let control = control.map(bindSocket) ?? (socket == nil ? launchdSocket("Control") : nil) {
        Thread.detachNewThread { serveControl(control, limit: WirelessControl.requestLimit) { hub.answer($0) } }
    }
    Thread.detachNewThread {
        while idleTimeout > 0 {
            Thread.sleep(forTimeInterval: 10)
            if hub.idleTime > idleTimeout { log("idle for \(Int(idleTimeout))s, exiting"); exit(0) }
        }
    }
    while true {
        let fd = accept(listener, nil, nil)
        if fd < 0 {
            if errno == EINTR { continue }
            fail("accept: \(String(cString: strerror(errno)))")
        }
        Thread.detachNewThread { hub.serve(fd) }
    }
}

/// Connects the `Air` to the clock and the VMs.
private final class WirelessHub: @unchecked Sendable {
    /// How long the clock sleeps while something is on the air. At least: frames follow each other
    /// within tens of microseconds, and come out in small groups, as real radios send them too.
    /// At most: a shorter frame may start on another frequency meanwhile.
    private static let steps = 100.0...500.0

    private let lock = NSCondition()
    private let id: UUID
    private var air: Air
    /// Of the scenario that runs or ran last.
    private var recorder: ScenarioRecorder?
    private var clients: [Air.PortID: WirelessClient] = [:]
    private var lastPort = 0
    private var idleSince = WirelessHub.now

    init(_ id: UUID, air: Air) {
        self.id = id
        self.air = air
        let clock = Thread { [self] in runClock() }
        clock.qualityOfService = .userInteractive
        clock.start()
    }

    /// Microseconds that don't jump.
    private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1000 }

    /// Not idle until a scenario is over, with or without VMs.
    var idleTime: TimeInterval { lock.withLock { clients.isEmpty ? (Self.now - max(idleSince, air.scenarioEnd ?? 0)) / 1e6 : 0 } }

    /// Lets the air go on at the times it asks for.
    private func runClock() {
        while true {
            lock.lock()
            while air.nextDue == nil { lock.wait() }
            let now = Self.now, due = air.nextDue!
            if due <= now { pass(air.advance(to: now)) }
            lock.unlock()
            var wait = timespec(tv_sec: 0, tv_nsec: Int(min(max(due - now, Self.steps.lowerBound), Self.steps.upperBound) * 1000))
            nanosleep(&wait, nil)
        }
    }

    /// Only with the lock held, so that messages keep their order.
    private func pass(_ outputs: [Air.Output]) {
        for (port, some) in Dictionary(grouping: outputs, by: \.port) { clients[port]?.send(some.map(\.message)) }
        let record = air.takeRecord()
        if !record.isEmpty { recorder?.append(record) }
    }

    /// One VM, until it goes.
    func serve(_ fd: Int32) {
        defer { close(fd) }
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid(),
              let hello = WirelessRelay.read(from: fd).flatMap({ try? JSONDecoder().decode(WirelessRelay.Hello.self, from: Data($0)) }) else {
            return log("a connection that isn't a VM's")
        }
        let client = WirelessClient(fd: fd)
        let port: Air.PortID? = lock.withLock {
            lastPort += 1
            guard hello.version == WirelessRelay.version, air.connect(lastPort, nic: hello.nic) else { return nil }
            // Before any frame from the air.
            client.send([Self.encoded(.init())])
            clients[lastPort] = client
            return lastPort
        }
        guard let port else {
            let refusal = hello.version == WirelessRelay.version
                ? "another VM is using this wireless NIC (a copy?)" : "the VM's driver speaks version \(hello.version), this helper \(WirelessRelay.version)"
            client.send([Self.encoded(.init(refusal: refusal))])
            log("NIC \(hello.nic) refused: \(refusal)")
            return client.finish()
        }
        log("NIC \(hello.nic) connected")
        while let message = WirelessRelay.read(from: fd) {
            guard let transmission = HwsimMessage.transmission(message) else { continue }
            lock.lock()
            let wasIdle = air.nextDue == nil
            pass(air.submit(transmission, from: port, now: Self.now))
            if wasIdle { lock.signal() }
            lock.unlock()
        }
        lock.withLock {
            let now = Self.now
            var outputs = air.advance(to: now)
            air.disconnect(port, at: now)
            outputs.removeAll { $0.port == port }
            pass(outputs)
            clients[port] = nil
            if clients.isEmpty { idleSince = Self.now }
        }
        client.finish()
        log("NIC \(hello.nic) disconnected")
    }

    private static func encoded(_ answer: WirelessRelay.Answer) -> [UInt8] { Array((try? JSONEncoder().encode(answer)) ?? Data()) }

    /// The control socket's answer to one line.
    func answer(_ line: Data) -> Data? {
        let response: WirelessControl.Response
        if let request = try? JSONDecoder().decode(WirelessControl.Request.self, from: line) {
            // Before the lock: the air doesn't wait for the disk.
            var recorder: ScenarioRecorder?
            if let scenario = request.scenario {
                do {
                    recorder = try ScenarioRecorder(.init(date: .now, scenario: scenario, names: request.names ?? [:]), in: ScenarioRecord.directory(of: id)) {
                        log("can't write the record of the scenario: \($0.localizedDescription)")
                    }
                } catch {
                    return try? JSONEncoder().encode(WirelessControl.Response(error: "can't make the record of the scenario: \(error.localizedDescription)"))
                }
            }
            response = lock.withLock {
                let now = Self.now
                pass(air.advance(to: now))
                defer { pass([]) }
                do {
                    if let changes = request.changes { try air.change(changes, at: now) }
                    if let id = request.stops, air.scenario(at: now)?.id == id {
                        air.stopScenario(at: now)
                        log("scenario stopped")
                    }
                    if let scenario = request.scenario {
                        // An end just now belongs to the record before.
                        pass([])
                        try air.run(scenario, at: now)
                        self.recorder = recorder
                        recorder?.deleteOldest()
                        // So that its end is written when it comes, also without a frame on the air.
                        DispatchQueue.global().asyncAfter(deadline: .now() + scenario.duration) { [self] in lock.withLock { pass(air.advance(to: Self.now)) } }
                        log("scenario \(scenario.id) started, \(scenario.duration) s")
                    }
                    return .init(air, now: now)
                } catch {
                    recorder?.discard()
                    if error is Air.ScenarioRunning { return .init(error: "a scenario is running; stop it first") }
                    return .init(error: "a loss must be from \(Int(LossTable.range.lowerBound)) to \(Int(LossTable.range.upperBound)) dB")
                }
            }
            // Whoever hears that none runs may look at the record next.
            if response.scenario == nil || request.stops != nil { lock.withLock { self.recorder }?.flush() }
        } else {
            response = .init(error: "bad request")
        }
        return try? JSONEncoder().encode(response)
    }
}

/// The way to one VM. It has a thread of its own, so that a slow VM holds up nobody else.
private final class WirelessClient: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSCondition()
    private var queue = RelayQueue()
    private var isOver = false
    private let done = DispatchSemaphore(value: 0)

    init(fd: Int32) {
        self.fd = fd
        let writer = Thread { [self] in write() }
        writer.qualityOfService = .userInteractive
        writer.start()
    }

    func send(_ messages: [[UInt8]]) {
        lock.lock()
        for message in messages where !queue.append(message) {
            log("a VM takes no answers any more; ending its connection")
            shutdown(fd, SHUT_RDWR)
            break
        }
        lock.signal()
        lock.unlock()
    }

    private func write() {
        while true {
            lock.lock()
            while queue.isEmpty, !isOver { lock.wait() }
            let bytes = queue.takeFramed()
            lock.unlock()
            guard !bytes.isEmpty, WirelessRelay.write(bytes, to: fd) else { break }
        }
        // The reader may still wait for the VM.
        shutdown(fd, SHUT_RDWR)
        done.signal()
    }

    /// Sends what is left, then ends the thread; the socket may be closed after this.
    func finish() {
        lock.withLock { isOver = true; lock.signal() }
        done.wait()
    }
}
