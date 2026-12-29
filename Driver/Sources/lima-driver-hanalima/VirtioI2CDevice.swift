import Foundation
import LimaKit
import Virtualization

/// The virtual I2C bus (docs/30), for Linux's stock i2c-virtio: the simulated parts of the
/// definition and, with a USB board, real ones at every other address.
@available(macOS 27, *)
final class VirtioI2CDevice: BoardDevice, @unchecked Sendable {
    private var bus: SimulatedI2CBus
    private var transfer: VirtioI2CTransfer<VZVirtioQueueElement>
    private var timeout: DispatchWorkItem?
    private let faults: BoardFaults
    private let board: USBBoard?

    init(_ definition: BoardDefinition, board: USBBoard?, queue: DispatchQueue, trace: BoardTrace, tape: BoardTape, faults: BoardFaults) {
        self.board = board
        self.faults = faults
        bus = SimulatedI2CBus(definition)
        transfer = VirtioI2CTransfer(record: trace.record)
        super.init(queue: queue, trace: trace, tape: tape)
    }

    override var kind: BoardEvent.Device { .i2c }
    override var isFree: Bool { !transfer.isWaiting && !transfer.isExecuting }
    override func canReceive(from queueIndex: UInt16) -> Bool { !transfer.isExecuting }
    var sensors: [BoardStatus.Sensor] { bus.sensors }
    var parts: [BoardStatus.Part] { bus.parts }
    func setTemperature(_ celsius: Double, at address: UInt8) throws { try bus.setTemperature(celsius, at: address) }
    func setValue(_ value: Double, of name: String, at address: UInt8) throws { try bus.setValue(value, of: name, at: address, time: DispatchTime.now().uptimeNanoseconds) }

    override func configuration() -> VZCustomVirtioDeviceConfiguration {
        let config = makeConfiguration(deviceID: 34, queues: 1)
        config.mandatoryFeatures.subset0 = 1 << 0  // ZERO_LENGTH_REQUEST
        return config
    }

    override func customVirtioDevice(_ device: VZCustomVirtioDevice, didReceiveNotificationFor queue: VZVirtioQueue) {
        drain(device, queue)
        waitForTheRest(device)
    }

    /// Time the guest can't run in must not count against it.
    override func customVirtioDeviceWillPause(_ device: VZCustomVirtioDevice) {
        super.customVirtioDeviceWillPause(device)
        stopWaiting()
    }

    override func customVirtioDeviceWillResume(_ device: VZCustomVirtioDevice) {
        super.customVirtioDeviceWillResume(device)
        waitForTheRest(device)
    }

    override func forget() {
        transfer.reset()
        board?.cancel()
        stopWaiting()
    }

    override func receive(_ element: VZVirtioQueueElement, queueIndex: UInt16) {
        let request = VirtioI2CRequest(header: try? element.readBytes(withExactLength: VirtioI2CRequest.headerSize),
                                       readableBytes: element.readBuffersAvailableByteCount,
                                       writableBytes: element.writeBuffersAvailableByteCount,
                                       payload: { try element.readBytes(withExactLength: $0) })
        answer(transfer.receive(request, element: element, execute: execute))
        stopWaiting()  // Counts from the last request.
    }

    /// A fault for a real part doesn't outlive the part's connection.
    func clearLostFault() {
        guard let board else { return }
        if let fault = faults.clearI2C(unlessAbout: bus.addresses + board.partAddresses) { trace.record(.cleared(fault)) }
    }

    /// Nil when the answers come from the USB board, later.
    private func execute(_ messages: [I2CMessage], time: UInt64) -> [I2CAnswer]? {
        clearLostFault()
        // Before a fault can let a part of it through.
        if board == nil, !tape.isReplaying, let reason = bus.refusal(of: messages) { return refuse(messages, reason) }
        guard let board, !tape.isReplaying, !messages.allSatisfy({ bus.hasPart(at: $0.address) }) else {
            return tape.transfer(messages, time: time) { faults.transfer($0) { bus.transfer($0, time: time) } }
        }
        // No bus has both kinds of parts, so nothing can carry it out as one transfer.
        guard !messages.contains(where: { bus.hasPart(at: $0.address) }) else { return refuse(messages, .unsupported) }
        // Nor is a fault about what the board wouldn't pass on to its part.
        if let reason = board.refusal(of: messages) { return refuse(messages, reason) }
        let faulted = faults.begin(messages)
        guard !faulted.sent.isEmpty else {
            // A fault lets nothing of it through.
            let answers = faults.finish(faulted, [])
            tape.add(messages, answers: answers)
            board.showFault(in: messages, answers)
            return answers
        }
        board.transfer(faulted.sent) { [weak self, epoch] answers in
            guard let self else { return }
            self.queue.async {
                // After a reset or a stop the elements aren't valid any more.
                guard epoch == self.epoch else { return }
                self.later { self.complete(messages, self.faults.finish(faulted, answers)) }
            }
        }
        return nil
    }

    /// Nothing of it is sent.
    private func refuse(_ messages: [I2CMessage], _ reason: I2CAnswer.Failure) -> [I2CAnswer] {
        let answers = messages.indices.map { $0 == 0 ? I2CAnswer.failed(reason) : .skipped }
        tape.add(messages, answers: answers)
        return answers
    }

    private func complete(_ messages: [I2CMessage], _ answers: [I2CAnswer]) {
        tape.add(messages, answers: answers)
        answer(transfer.finish(answers))
        // After the guest has its answer, and before its next transfer.
        board?.showFault(in: messages, answers)
        // The guest doesn't tell again of what it has queued meanwhile.
        guard let device, let queue = device.queue(at: 0) else { return }
        drain(device, queue)
        waitForTheRest(device)
    }

    /// The queue is empty in the middle of a transfer. Linux queues a whole transfer before it
    /// tells the device, so either it is adding the rest right now, or the guest never will and
    /// its program would wait for ever. The time the Mac sleeps doesn't count.
    private func waitForTheRest(_ device: VZCustomVirtioDevice) {
        guard transfer.isWaiting, !isPaused, timeout == nil else { return }
        let work = DispatchWorkItem { [weak self, weak device, epoch] in
            guard let self, epoch == self.epoch else { return }
            self.timeout = nil
            // More may be there without the guest having said so yet: it is still sending.
            if let device, let queue = device.queue(at: 0), self.drain(device, queue) { return self.waitForTheRest(device) }
            log("board: gave up on an I2C transfer without an end")
            self.answer(self.transfer.giveUp())
        }
        timeout = work
        queue.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func stopWaiting() {
        timeout?.cancel()
        timeout = nil
    }
}
