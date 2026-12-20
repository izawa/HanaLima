import Darwin
import Foundation
import LimaKit
import Virtualization

/// Keep the per-boot delegate alive in Run even though custom Virtio requires macOS 27.
protocol FaultDiskSession: AnyObject, Sendable {
    @available(macOS 27, *)
    func configuration() -> VZCustomVirtioDeviceConfiguration
    func control(_ request: DriverControl.Request, afterSend: inout (@Sendable () -> Void)?) -> DriverControl.Response
    func beginStop() -> Bool
    func cancelStop()
    func finish()
}

/// VZ calls the device delegate on this serial queue. Control requests, the timer and
/// shutdown use the same queue; the device never waits for DriverCore in return.
@available(macOS 27, *)
final class FaultBlockDevice: NSObject, FaultDiskSession, VZCustomVirtioDeviceConfigurationDelegate,
                              VZCustomVirtioDeviceDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.izawa.HanaLima.driver.faultDisk")
    private let file: FaultDiskFile
    private let serial: Data
    private var record: FaultDiskRecord
    private let onCut: @Sendable () -> Void
    private let timer: DispatchSourceTimer
    private var state: DiskFaultState
    private var requests: FaultDiskControl
    private var cache = FaultDiskCache()
    private var flushNegotiated = false
    private var held: [(FaultDiskRequest, VZVirtioQueueElement)] = []

    init(disk: InstanceSpec.FaultDisk, runID: String, onCut: @escaping @Sendable () -> Void) throws {
        file = try FaultDiskFile(disk)
        serial = Data(FaultDiskRequest.serial(for: disk.id).utf8)
        record = try FaultDiskRecord(dir: disk.image.deletingLastPathComponent())
        state = DiskFaultState(runID: runID)
        requests = FaultDiskControl(runID: runID)
        self.onCut = onCut
        timer = DispatchSource.makeTimerSource(queue: queue)
        super.init()
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.state.expire(now: .now, date: Date())
            self.drain()
        }
        timer.resume()
    }

    func configuration() -> VZCustomVirtioDeviceConfiguration {
        let config = VZCustomVirtioDeviceConfiguration()
        config.deviceID = 2
        config.pciClassID = 0x01
        config.pciSubclassID = 0x80
        config.virtioQueueCount = 1
        config.optionalFeatures.subset0 = (1 << 2) | (1 << 9)  // SEG_MAX, FLUSH
        var space = Data(count: 24)
        space.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: file.sectors.littleEndian, as: UInt64.self)
            raw.storeBytes(of: UInt32(126).littleEndian, toByteOffset: 12, as: UInt32.self)
        }
        config.deviceSpecificConfiguration = VZVirtioDeviceSpecificConfiguration(configurationData: space)
        config.provider = VZCustomVirtioDeviceDelegateProvider(deviceQueue: queue, delegate: self)
        return config
    }

    func customVirtioConfiguration(_ configuration: VZCustomVirtioDeviceConfiguration, didCreateDevice device: VZCustomVirtioDevice) {
        device.delegate = self
    }

    func customVirtioDeviceDidAcceptDriverOk(_ device: VZCustomVirtioDevice) {
        // Both the firmware and Linux negotiate. Only the current driver counts.
        flushNegotiated = (device.negotiatedFeatures?.subset0 ?? 0) & (1 << 9) != 0
    }

    func customVirtioDeviceWillReset(_ device: VZCustomVirtioDevice) {
        flushNegotiated = false
        state.reset(date: Date())
        drain()
    }

    func customVirtioDevice(_ device: VZCustomVirtioDevice, didReceiveNotificationFor queue: VZVirtioQueue) {
        processBatch(queue)
    }

    private func processBatch(_ queue: VZVirtioQueue) {
        for _ in 0..<64 {
            guard state.phase != .cut, let element = queue.nextElement() else { return }
            autoreleasepool { receive(element) }
        }
        // Yield to control and stop. Notifications stay disabled until nextElement returns nil.
        self.queue.async(execute: DispatchWorkItem { self.processBatch(queue) })
    }

    private func receive(_ element: VZVirtioQueueElement) {
        let request: FaultDiskRequest
        do {
            let header = try element.readBytes(withExactLength: FaultDiskRequest.headerSize)
            request = try FaultDiskRequest(header: header, readableBytes: element.readBuffersAvailableByteCount,
                                           writableBytes: element.writeBuffersAvailableByteCount, capacitySectors: file.sectors)
        } catch {
            reply(element, status: (error as? FaultDiskRequest.Failure)?.status ?? .ioError)
            return
        }
        // Limit guest-controlled allocations before reading either the file or the payload.
        guard request.length <= FaultDiskCache.capacity else {
            reply(element, status: .ioError)
            return
        }

        let decision = state.decide(request.type, now: .now, date: Date())
        drain()  // A hold may have expired. Its requests go first.
        switch decision {
        case .hold: held.append((request, element))
        case .cut: return
        case .ioError: complete(request, element, fail: true)
        case .process: complete(request, element)
        }
        drain()
    }

    /// On release the header has already been consumed and the request already counted.
    private func complete(_ request: FaultDiskRequest, _ element: VZVirtioQueueElement, fail: Bool = false) {
        var status = FaultDiskRequest.Status.ioError
        if !fail {
            do {
                try process(request, element)
                status = .ok
            } catch {
                recordError(error)
            }
        }
        let success = reply(element, status: status)
        if state.complete(request.type, success: success, now: .now, date: Date()) == .cut {
            cut()
            onCut()
        }
    }

    private func process(_ request: FaultDiskRequest, _ element: VZVirtioQueueElement) throws {
        switch request.type {
        case .read:
            var data = try file.read(length: request.length, offset: request.offset)
            try cache.overlay(&data, offset: request.offset)
            try element.write(data)
        case .write:
            let data = try element.readBytes(withExactLength: request.length)
            if flushNegotiated {
                try cache.write(data, offset: request.offset, writer: file)
            } else {
                // A previous driver may have left dirty sectors across a reset.
                if cache.dirtyBytes > 0 { try cache.flush(to: file) }
                try file.write(data, offset: request.offset)
            }
        case .flush:
            try cache.flush(to: file)
        case .getID:
            try element.write(serial.prefix(request.length))
        }
    }

    /// Status is the final writable byte, including on errors and short GET_ID replies.
    @discardableResult
    private func reply(_ element: VZVirtioQueueElement, status: FaultDiskRequest.Status) -> Bool {
        defer { element.returnToQueue() }
        guard var pad = FaultDiskRequest.statusPadding(writableBytes: element.writeBuffersAvailableByteCount) else { return false }
        do {
            if pad > 0 {
                let zeros = Data(count: min(pad, 65536))
                while pad > 0 {
                    let count = min(pad, zeros.count)
                    try element.write(zeros.prefix(count))
                    pad -= count
                }
            }
            var byte = status.rawValue
            try element.writeBuffer(&byte, exactLength: 1)
            return status == .ok
        } catch {
            log("fault disk: can't write status: \(error)")
            return false
        }
    }

    private func recordError(_ error: Error) {
        if let failure = error as? FaultDiskFile.Failure {
            state.recordHostError(failure.operation, errno: failure.code, date: Date())
        }
        log("fault disk: \(error)")
    }

    private func drain() {
        if let action = state.takeHeldAction() {
            let pending = held
            held = []
            if action == .release {
                for (request, element) in pending { complete(request, element) }
            }
        }
        record.append(state.takeEvents())
    }

    private func cut() {
        state.recordPowerCut(droppedBytes: cache.drop(), pressureFlushes: cache.pressureFlushes, date: Date())
        drain()
        record.sync()
    }

    func control(_ request: DriverControl.Request, afterSend: inout (@Sendable () -> Void)?) -> DriverControl.Response {
        queue.sync {
            state.expire(now: .now, date: Date())
            drain()
            defer { drain() }
            switch request.op {
            case .faultStatus:
                let status = state.status(cache: cache, flushNegotiated: flushNegotiated, now: .now, date: Date())
                return .init(ok: true, faultStatus: status)
            case .faultArm:
                guard let arm = request.faultArm else { return .failure("missing faultArm payload") }
                return requests.arm(arm) {
                    do {
                        if try state.arm(arm.fault, flushNegotiated: flushNegotiated, now: .now, date: Date()) == .cut {
                            cut()
                            afterSend = onCut
                        }
                        return .init(ok: true)
                    } catch { return .failure("\(error)") }
                }
            case .faultClear:
                guard let clear = request.faultClear else { return .failure("missing faultClear payload") }
                do { try requests.validate(clear) } catch { return .failure("\(error)") }
                state.clear(now: .now, date: Date())
                return .init(ok: true)
            default: return .failure("unknown request")
            }
        }
    }

    /// A cut that got here first owns the stop. Otherwise release holds before ACPI shutdown.
    func beginStop() -> Bool {
        queue.sync {
            state.stop(now: .now, date: Date())
            drain()
            return state.phase != .cut
        }
    }

    func cancelStop() {
        queue.sync { state.cancelStop() }
    }

    /// The VM is off. No more guest writes can race the final write-back.
    func finish() {
        queue.sync {
            timer.cancel()
            guard state.phase != .cut else { return }
            state.stop(now: .now, date: Date())
            held = []  // A guest-initiated shutdown may have invalidated pending elements.
            do {
                try cache.flush(to: file)
            } catch {
                recordError(error)
                log("fault disk: final flush failed; unflushed data was lost")
            }
            drain()
        }
    }
}

private struct FaultDiskFile: FaultDiskWriter {
    struct Failure: Error {
        let operation: DiskFaultEvent.HostError.Operation
        let code: Int32
    }

    private let handle: FileHandle
    let sectors: UInt64

    init(_ disk: InstanceSpec.FaultDisk) throws {
        let fd = open(disk.image.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw DriverError("open \(disk.image.path): \(String(cString: strerror(errno)))") }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        sectors = try disk.capacitySectors(fd: fd)
    }

    func read(length: Int, offset: Int64) throws -> Data {
        var data = Data(count: length)
        let n = data.withUnsafeMutableBytes { pread(handle.fileDescriptor, $0.baseAddress, length, offset) }
        guard n == length else { throw Failure(operation: .read, code: n < 0 ? errno : EIO) }
        return data
    }

    func write(_ data: Data, offset: Int64) throws {
        let n = data.withUnsafeBytes { pwrite(handle.fileDescriptor, $0.baseAddress, $0.count, offset) }
        guard n == data.count else { throw Failure(operation: .write, code: n < 0 ? errno : EIO) }
    }

    func sync() throws {
        guard fsync(handle.fileDescriptor) == 0 else { throw Failure(operation: .sync, code: errno) }
    }
}

/// The event log contains counters and fault metadata only.
private struct FaultDiskRecord {
    private let handle: FileHandle
    private let encoder = JSONEncoder()
    private var linesSinceTrim = 0

    init(dir: URL) throws {
        let path = dir.appending(path: "hanalima-fault-events.jsonl").path
        let fd = open(path, O_RDWR | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw DriverError("open \(path): \(String(cString: strerror(errno)))") }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw DriverError("expected a regular event log at \(path)")
        }
        try trim(keeping: 199)
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
    }

    /// Ignore a partial line left by a driver that died during a write.
    private mutating func trim(keeping count: Int) throws {
        try handle.seek(toOffset: 0)
        let data = try handle.readToEnd() ?? Data()
        let end = data.lastIndex(of: 10).map { $0 + 1 } ?? 0
        let lines = data[..<end].split(separator: 10)
        let start = lines.suffix(count).first?.startIndex ?? end
        if start > 0 || end != data.count {
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: data[start..<end])
        }
        linesSinceTrim = 0
    }

    mutating func append(_ events: [DiskFaultEvent]) {
        for event in events {
            do {
                var line = try encoder.encode(event)
                line.append(10)
                try handle.write(contentsOf: line)
                linesSinceTrim += 1
                if linesSinceTrim > 400 { try trim(keeping: 200) }
            } catch {
                log("fault disk: can't record \(event.kind): \(error)")
            }
        }
    }

    func sync() {
        if fsync(handle.fileDescriptor) != 0 { log("fault disk: can't sync event log: \(String(cString: strerror(errno)))") }
    }
}
