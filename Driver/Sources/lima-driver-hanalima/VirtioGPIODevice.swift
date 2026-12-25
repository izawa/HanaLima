import Foundation
import LimaKit
import Virtualization

/// The virtual GPIO lines (docs/30), for Linux's stock gpio-virtio.
@available(macOS 27, *)
final class VirtioGPIODevice: BoardDevice, @unchecked Sendable {
    private var gpio: VirtioGPIO<VZVirtioQueueElement>
    private let names: [String]
    /// The lines that are pins of the USB board.
    private let pins: [(line: Int, pin: BoardDefinition.Pin)]
    /// With the real parts. Set once, before the VM starts.
    var board: USBBoard?
    private struct Waiting {
        let request: GPIORequest, bytes: Data?, writable: Int, element: VZVirtioQueueElement
        let toOutput: Bool
    }
    /// The request that waits for the board. Linux has no time limit for an answer, so the next
    /// requests can wait for this one.
    private var waiting: Waiting?
    private var nextInput: (time: UInt64, work: DispatchWorkItem)?
    private var nextFlip: (step: Int, work: DispatchWorkItem)?

    init(_ definition: BoardDefinition.GPIO, queue: DispatchQueue, trace: BoardTrace, tape: BoardTape) {
        gpio = VirtioGPIO(definition, record: trace.record)
        names = definition.lines
        pins = names.enumerated().compactMap { line, name in definition.pins?[name].map { (line, $0) } }
        super.init(queue: queue, trace: trace, tape: tape)
    }

    override var kind: BoardEvent.Device { .gpio }
    var status: [BoardStatus.Line] { gpio.status(names: names) }
    override var isFree: Bool { gpio.isFree && waiting == nil }
    override func canReceive(from queueIndex: UInt16) -> Bool { queueIndex != 0 || waiting == nil }
    var outsideValues: [Bool] { gpio.outsideValues }

    func setOutside(_ high: Bool, of line: Int) throws {
        guard board == nil || !pins.contains(where: { $0.line == line }) else { throw DriverError("gpio line \(line) is a pin of the USB board") }
        try set(high, of: line)
    }

    private func set(_ high: Bool, of line: Int) throws {
        answer(try gpio.setOutside(high, of: line))
        tape.addOutside(line: line, high: high)
        waitForFlip()
    }

    // MARK: - Real parts

    /// The board tells of all its lines. A replay goes by its recording only.
    func receive(_ inputs: [BoardInput]) {
        guard canChange, !tape.isReplaying else { return }
        // A line that is about to become an output changes by that, and not from outside.
        let skipped = waiting.flatMap { $0.toOutput ? $0.request.line : nil }
        for (line, pin) in pins where inputs.indices.contains(pin.index) && line != skipped {
            for high in inputs[pin.index].values(after: gpio.outsideValues[line]) {
                do { try set(high, of: line) } catch { log("board: can't pass on a real input: \(error)") }
            }
        }
    }

    // MARK: - Faults

    func setFault(_ fault: (line: Int, kind: BoardFault.GPIOKind)?) {
        answer(gpio.setFault(fault))
        waitForFlip()
    }

    /// Call after anything that can begin or end a change that settles.
    private func waitForFlip() {
        guard gpio.bounceStep != nextFlip?.step else { return }
        nextFlip?.work.cancel()
        nextFlip = gpio.flipInterval.map { [step = gpio.bounceStep] interval in
            // From now: one that is late doesn't make the next come sooner.
            (step, later(at: DispatchTime.now().uptimeNanoseconds + interval) { [weak self] in
                // One that fell due during a pause can't be cancelled any more.
                guard let self, step == self.gpio.bounceStep else { return }
                self.answer(self.gpio.flip())
                self.waitForFlip()
            })
        }
    }

    // MARK: - Replay

    /// The lines are free, so nothing notices the values.
    func beginReplay(outside: [Bool]) throws {
        for (line, high) in outside.enumerated() { answer(try gpio.setOutside(high, of: line)) }
        waitForInput()
    }

    private func waitForInput() {
        let time = tape.nextInput
        guard time != nextInput?.time else { return }
        nextInput?.work.cancel()
        nextInput = time.map { time in
            (time, later(at: time) { [weak self] in
                guard let self else { return }
                self.nextInput = nil
                self.make(self.tape.takeInputs())
                self.waitForInput()
            })
        }
    }

    private func make(_ inputs: [BoardChange]) {
        for case .outside(let line, let high) in inputs {
            do { answer(try gpio.setOutside(high, of: line)) } catch { log("board: can't replay an input: \(error)") }
        }
    }

    override func configuration() -> VZCustomVirtioDeviceConfiguration {
        let config = makeConfiguration(deviceID: 41, queues: 2)
        config.optionalFeatures.subset0 = 1 << 0  // IRQ
        config.deviceSpecificConfiguration = VZVirtioDeviceSpecificConfiguration(configurationData: gpio.configuration)
        return config
    }

    override func receive(_ element: VZVirtioQueueElement, queueIndex: UInt16) {
        let isEvent = queueIndex == 1
        let size = isEvent ? VirtioGPIO<VZVirtioQueueElement>.eventSize : VirtioGPIO<VZVirtioQueueElement>.requestSize
        let bytes = element.readBuffersAvailableByteCount == size ? try? element.readBytes(withExactLength: size) : nil
        let writable = element.writeBuffersAvailableByteCount
        guard !isEvent else { return answer(gpio.waitForInterrupt(bytes, writableBytes: writable, element: element)) }
        let request = gpio.lineRequest(bytes, writableBytes: writable)
        guard let request, let board, !tape.isReplaying, let (pin, change) = gpio.pinChange(for: request) else {
            let prepared = request.map(tape.prepare)
            make(prepared?.inputs ?? [])
            return finish(request, bytes, writable, element, prepared?.verdict ?? .simulate)
        }
        waiting = Waiting(request: request, bytes: bytes, writable: writable, element: element, toOutput: request.type == 3 && change != .release)
        board.change(pin, change) { [weak self, epoch] isDone in
            guard let self else { return }
            self.queue.async {
                // After a reset or a stop the element isn't valid any more.
                guard epoch == self.epoch else { return }
                self.later { self.goOn(isDone) }
            }
        }
    }

    private func goOn(_ isDone: Bool) {
        guard let done = waiting else { return }
        waiting = nil
        finish(done.request, done.bytes, done.writable, done.element, isDone ? .simulate : .refuse)
        // The guest doesn't tell again of what it has queued meanwhile.
        if let device, let requests = device.queue(at: 0) { drain(device, requests) }
    }

    private func finish(_ request: GPIORequest?, _ bytes: Data?, _ writable: Int, _ element: VZVirtioQueueElement, _ verdict: GPIOVerdict) {
        let replies = gpio.request(bytes, writableBytes: writable, element: element, verdict: verdict)
        if let request, let reply = replies.last?.data { tape.add(request, answer: reply.first == 0 ? reply.last : nil) }
        answer(replies)
        waitForInput()
        waitForFlip()
    }

    override func forget() {
        if gpio.heldCount > 0 { log("board: the guest left \(gpio.heldCount) GPIO interrupts waiting") }
        gpio.reset()
        waiting = nil
        board?.releasePins()
        nextInput?.work.cancel()
        nextInput = nil
        nextFlip?.work.cancel()
        nextFlip = nil
    }
}
