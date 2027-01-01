import Foundation
import LimaKit
import Virtualization

/// Keep the per-boot delegates alive in Run even though custom Virtio requires macOS 27.
protocol BoardSession: AnyObject, Sendable {
    @available(macOS 27, *)
    func configurations() -> [VZCustomVirtioDeviceConfiguration]
    /// The requests whose names begin with `board`.
    func control(_ request: DriverControl.Request) async -> DriverControl.Response
    /// Real parts don't stop with the VM.
    var hasHardware: Bool { get }
    func close()
}

/// The virtual I2C bus and GPIO lines of a VM (docs/30), as its definition has them.
@available(macOS 27, *)
final class VirtualBoard: BoardSession {
    private let runID = UUID()
    /// One queue for both devices, their events and the control requests.
    private let queue = DispatchQueue(label: "org.izawa.HanaLima.driver.board")
    // On `queue` only.
    private nonisolated(unsafe) let trace = BoardTrace()
    private nonisolated(unsafe) let tape = BoardTape()
    private nonisolated(unsafe) let faults = BoardFaults()
    private let definition: BoardDefinition
    private let recordingURL: URL
    /// The serial number of the USB board with the real parts.
    private let serial: String?
    private let usbBoard: USBBoard?
    private let i2c: VirtioI2CDevice?
    private let gpio: VirtioGPIODevice?

    private var devices: [BoardDevice] { [i2c, gpio].compactMap(\.self) }

    /// With a USB board there is a bus even if the definition has none, unless the board's own is
    /// used for a line: then nothing is sent there.
    init(_ definition: BoardDefinition, instanceDir: URL, serial: String?) {
        self.definition = definition
        self.serial = serial
        let gpio = definition.gpio.map { [queue, trace, tape] in
            VirtioGPIODevice($0, queue: queue, trace: trace, tape: tape)
        }
        self.gpio = gpio
        usbBoard = serial.map { [queue] serial in
            // The tests put something else in place of the board's serial port.
            var path: (@Sendable () -> String?)?
            if let port = ProcessInfo.processInfo.environment["HANALIMA_BOARD_PORT"] { path = { port } }
            return USBBoard(serial: serial, kind: definition.gpio?.board, path: path) { inputs in
                queue.async { [weak gpio] in gpio?.receive(inputs) }
            } onChange: {
                log("board: the USB board \(serial) is \($0)")
            }
        }
        gpio?.board = usbBoard
        recordingURL = BoardRecording.url(instanceDir: instanceDir)
        let realBus = definition.clockLine == nil ? usbBoard : nil
        i2c = definition.hasBus || realBus != nil
            ? VirtioI2CDevice(definition, board: realBus, queue: queue, trace: trace, tape: tape, faults: faults) : nil
    }

    var hasHardware: Bool { usbBoard != nil }
    func close() { usbBoard?.close() }

    func configurations() -> [VZCustomVirtioDeviceConfiguration] { devices.map { $0.configuration() } }

    @concurrent func control(_ request: DriverControl.Request) async -> DriverControl.Response {
        do {
            if request.op == .boardTape { try await run(request) }
        } catch {
            return .failure("\(error)")
        }
        return queue.sync {
            do {
                i2c?.clearLostFault()
                switch request.op {
                case .boardSet: try change(request)
                case .boardArm: try arm(request)
                case .boardClear: try clear(request)
                default: break
                }
                let events = request.op == .boardTrace ? trace.events(after: request.boardRun == runID ? request.boardAfter ?? 0 : 0) : nil
                let status = BoardStatus(runID: runID, sensors: i2c?.sensors ?? [], parts: i2c?.parts ?? [], lines: gpio?.status ?? [], lastEvent: trace.last,
                                         tape: tape.status, faults: faults.status,
                                         hardware: serial.flatMap { serial in
                                             usbBoard.map { .init(serial: serial, state: $0.state, partAddresses: $0.partAddresses) }
                                         })
                return .init(ok: true, board: status, boardEvents: events)
            } catch {
                return .failure("\(error)")
            }
        }
    }

    /// The file is read and written off the queue: the guest doesn't wait for it.
    private func run(_ request: DriverControl.Request) async throws {
        guard let command = request.boardTape else { throw DriverError("boardTape needs a command") }
        try queue.sync {
            try checkChangeable(request)
            if command == .replay, tape.status.state != .idle { throw BoardTape.Refusal.wrongState }
        }
        let recording: BoardRecording?
        do {
            recording = command == .replay ? try BoardRecording.load(recordingURL) : nil
        } catch {
            log("board: can't replay \(recordingURL.lastPathComponent): \(error)")
            throw (error as? BoardRecording.Unusable) == .missing ? BoardTape.Refusal.missing : .unusable
        }
        let finished = try await whenFree { () throws -> BoardRecording? in
            try checkChangeable(request)
            switch command {
            case .record:
                try checkFree()
                try tape.record(hasBus: i2c != nil, gpio: definition.gpio, outside: gpio?.outsideValues ?? [])
            case .save: return try tape.finishRecording()
            case .discard: try tape.discard()
            case .replay:
                try checkFree()
                guard let recording else { throw BoardTape.Refusal.missing }
                try tape.replay(recording, hasBus: i2c != nil, gpio: definition.gpio)
                trace.record(.replay(true))
                try gpio?.beginReplay(outside: recording.outside)
            case .endReplay:
                try tape.endReplay()
                trace.record(.replay(false))
            }
            return nil
        }
        guard let finished else { return }
        let result = Result { try finished.save(to: recordingURL) }
        queue.sync { tape.saved((try? result.get()) != nil) }
        if case .failure(let error) = result {
            log("board: can't save the recording: \(error)")
            throw BoardTape.Refusal.notSaved
        }
    }

    /// A program that reads a sensor again and again is in the middle of a transfer now and then.
    /// One that has a line keeps it: that is told at once.
    private func whenFree<T>(_ body: () throws -> T) async throws -> T {
        let deadline = ContinuousClock.now + .milliseconds(500)
        while true {
            do {
                return try queue.sync { try body() }
            } catch BoardTape.Refusal.inUse where ContinuousClock.now < deadline && queue.sync(execute: { gpio?.isFree != false }) {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    /// For a recording or a replay to begin.
    private func checkFree() throws {
        i2c?.clearLostFault()
        guard !faults.isActive else { throw BoardTape.Refusal.faulted }
        guard devices.allSatisfy(\.isFree) else { throw BoardTape.Refusal.inUse }
    }

    private func checkChangeable(_ request: DriverControl.Request) throws {
        guard request.boardRun == runID else { throw DriverError("the VM has been started again") }
        guard devices.allSatisfy(\.canChange) else { throw DriverError("the VM is paused or stopping") }
    }

    private func change(_ request: DriverControl.Request) throws {
        guard let change = request.boardChange else { throw DriverError("boardSet needs boardChange") }
        try checkChangeable(request)
        guard !tape.isReplaying else { throw BoardTape.Refusal.replaying }
        switch change {
        case .temperature(let address, let celsius):
            guard let i2c else { throw DriverError("the board has no I2C bus") }
            try i2c.setTemperature(celsius, at: address)
        case .value(let address, let name, let value):
            guard let i2c else { throw DriverError("the board has no I2C bus") }
            try i2c.setValue(value, of: name, at: address)
        case .outside(let line, let high):
            guard let gpio else { throw DriverError("the board has no GPIO lines") }
            try gpio.setOutside(high, of: line)
        }
    }

    private func arm(_ request: DriverControl.Request) throws {
        guard let fault = request.boardFault else { throw DriverError("boardArm needs boardFault") }
        try checkChangeable(request)
        guard tape.status.state == .idle else { throw BoardFault.Refusal.tapeInUse }
        try faults.arm(fault, on: definition, realParts: usbBoard?.partAddresses ?? [])
        trace.record(.armed(fault))
        if case .gpio(let line, let kind) = fault.target { gpio?.setFault((line, kind)) }
    }

    private func clear(_ request: DriverControl.Request) throws {
        guard let id = request.boardFaultID else { throw DriverError("boardClear needs boardFaultID") }
        try checkChangeable(request)
        let fault = try faults.clear(id)
        trace.record(.cleared(fault))
        if !fault.isI2C { gpio?.setFault(nil) }
    }
}

/// What the devices of a board have in common. VZ calls the delegate on `queue`.
///
/// Every element the guest sends must go back to it or be kept until it resets the device or the
/// VM stops: VZ raises an exception (which ends the driver) if one is freed while the VM runs.
@available(macOS 27, *)
class BoardDevice: NSObject, VZCustomVirtioDeviceConfigurationDelegate, VZCustomVirtioDeviceDelegate, @unchecked Sendable {
    let queue: DispatchQueue
    let trace: BoardTrace
    let tape: BoardTape
    private(set) var isPaused = false
    private var hasStopped = false
    /// Work left for later is only for the epoch it was left in: a reset or a stop ends it, and
    /// the queue and the elements such work would use aren't valid any more.
    private(set) var epoch = 0
    private var afterPause: [() -> Void] = []
    /// Since the guest first told it of something.
    private(set) weak var device: VZCustomVirtioDevice?

    init(queue: DispatchQueue, trace: BoardTrace, tape: BoardTape) {
        self.tape = tape
        self.queue = queue
        self.trace = trace
    }

    final var canChange: Bool { !isPaused && !hasStopped }

    /// How many elements to take from a queue in one go. The tests make it 1: Linux hardly ever
    /// queues as many as 64.
    private static let batch = ProcessInfo.processInfo.environment["HANALIMA_BOARD_BATCH"].flatMap(Int.init).map { max($0, 1) } ?? 64

    var kind: BoardEvent.Device { fatalError("a device must say what it is") }
    func configuration() -> VZCustomVirtioDeviceConfiguration { fatalError("a device must say what it is") }
    func receive(_ element: VZVirtioQueueElement, queueIndex: UInt16) { fatalError("a device must answer") }
    /// The guest's elements are not valid any more.
    func forget() {}
    /// Whether to take the next element from a queue. Who makes it true again drains the queue.
    func canReceive(from queueIndex: UInt16) -> Bool { true }
    /// No program in the guest is in the middle of anything.
    var isFree: Bool { true }

    final func makeConfiguration(deviceID: UInt16, queues: UInt16) -> VZCustomVirtioDeviceConfiguration {
        let config = VZCustomVirtioDeviceConfiguration()
        config.deviceID = deviceID
        config.pciClassID = 0xff  // Linux goes by the virtio ID.
        config.pciSubclassID = 0
        config.virtioQueueCount = queues
        config.provider = VZCustomVirtioDeviceDelegateProvider(deviceQueue: queue, delegate: self)
        return config
    }

    final func customVirtioConfiguration(_ configuration: VZCustomVirtioDeviceConfiguration, didCreateDevice device: VZCustomVirtioDevice) {
        device.delegate = self
    }

    func customVirtioDevice(_ device: VZCustomVirtioDevice, didReceiveNotificationFor queue: VZVirtioQueue) { drain(device, queue) }

    func customVirtioDeviceWillPause(_ device: VZCustomVirtioDevice) {
        isPaused = true
        trace.setPaused(true)
    }

    func customVirtioDeviceWillResume(_ device: VZCustomVirtioDevice) {
        isPaused = false
        trace.setPaused(false)
        defer { afterPause = [] }
        afterPause.forEach { later($0) }
    }

    final func customVirtioDeviceWillReset(_ device: VZCustomVirtioDevice) {
        epoch += 1
        afterPause = []
        forget()
        trace.record(.reset(kind))
        if tape.isReplaying { trace.record(.replay(false)) }
        tape.guestRestarted()
    }

    final func customVirtioDeviceWillStop(_ device: VZCustomVirtioDevice) {
        epoch += 1
        hasStopped = true
        afterPause = []
        forget()
    }

    /// Whether there was anything.
    @discardableResult
    final func drain(_ device: VZCustomVirtioDevice, _ queue: VZVirtioQueue) -> Bool {
        self.device = device
        for count in 0..<Self.batch {
            guard canReceive(from: queue.queueIndex), let element = queue.nextElement() else { return count > 0 }
            autoreleasepool { receive(element, queueIndex: queue.queueIndex) }
        }
        // Yield to the other device and to a stop: a guest can keep a queue from ever being empty.
        // Notifications stay disabled until nextElement returns nil.
        later { self.customVirtioDevice(device, didReceiveNotificationFor: queue) }
        return true
    }

    /// Not after a reset or a stop, and not during a pause.
    @discardableResult
    final func later(at uptime: UInt64? = nil, _ work: @escaping () -> Void) -> DispatchWorkItem {
        let item = DispatchWorkItem { [weak self, epoch] in
            guard let self, epoch == self.epoch else { return }
            if self.isPaused { self.afterPause.append(work) } else { work() }
        }
        if let uptime {
            queue.asyncAfter(deadline: DispatchTime(uptimeNanoseconds: uptime), execute: item)
        } else {
            queue.async(execute: item)
        }
        return item
    }

    final func answer(_ replies: [VirtioReply<VZVirtioQueueElement>]) {
        for reply in replies {
            do {
                if let data = reply.data { try reply.element.write(data) }
            } catch {
                log("board: can't answer a request: \(error)")
            }
            reply.element.returnToQueue()
        }
    }
}
