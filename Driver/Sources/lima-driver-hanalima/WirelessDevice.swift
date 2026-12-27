import Foundation
import NetworkKit
import Virtualization

/// Kept alive in Run, like the other custom devices, on systems older than macOS 27 too.
protocol WirelessSession: AnyObject, Sendable {
    @available(macOS 27, *)
    func configuration() -> VZCustomVirtioDeviceConfiguration
    func close()
}

/// The radio of a VM in a simulated Wi-Fi network (docs/35): the device that Linux's
/// `mac80211_hwsim` finds, virtio ID 29. It passes the guest's messages to the network's helper
/// and back, and understands none of them.
@available(macOS 27, *)
final class WirelessDevice: NSObject, WirelessSession, VZCustomVirtioDeviceConfigurationDelegate, VZCustomVirtioDeviceDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.izawa.HanaLima.driver.wireless", qos: .userInteractive)
    // On `queue` only.
    private var fd: Int32?
    private var isClosed = false
    private var isRunning = false
    private weak var device: VZCustomVirtioDevice?
    private var incoming = RelayQueue()

    /// Throws when the network's helper doesn't take the NIC, so that the VM doesn't start without its radio.
    init(_ wireless: InstanceSpec.Wireless) throws {
        let socket = WirelessNetwork.socket(of: wireless.network)
        do {
            fd = try WirelessRelay.connect(nic: wireless.nic, to: socket)
        } catch {
            throw DriverError("wireless network \(wireless.network): \(error.localizedDescription)")
        }
        super.init()
        let first = fd!
        Thread.detachNewThread { [weak self] in
            var fd = first
            while true {
                // VZ autoreleases what it's given, `queue.sync` runs on this thread, and a thread has
                // no pool of its own: without one, every message stays until the thread ends.
                while autoreleasepool(invoking: { () -> Bool in
                    guard let message = WirelessRelay.read(from: fd) else { return false }
                    self?.queue.sync { self?.receive(message) }
                    return true
                }) {}
                let goesOn = self?.queue.sync { () -> Bool in self?.fd = nil; return self?.isClosed == false } ?? false
                Darwin.close(fd)
                guard goesOn else { return }
                // The helper was replaced or has died. The guest gives up the frames that were with it by itself.
                log("wireless: the helper has gone; connecting again")
                repeat {
                    Thread.sleep(forTimeInterval: 1)
                    guard self?.queue.sync(execute: { self?.isClosed }) == false else { return }
                } while !Self.reconnect(&fd, nic: wireless.nic, to: socket)
                guard self?.queue.sync(execute: { self?.takeOver(fd) }) == true else { _ = Darwin.close(fd); return }
                log("wireless: connected again")
            }
        }
    }

    private static func reconnect(_ fd: inout Int32, nic: UUID, to socket: URL) -> Bool {
        guard let new = try? WirelessRelay.connect(nic: nic, to: socket) else { return false }
        fd = new
        return true
    }

    private func takeOver(_ new: Int32) -> Bool {
        if !isClosed { fd = new }
        return !isClosed
    }

    /// The reading thread then ends, and closes the socket.
    func close() {
        queue.sync {
            isClosed = true
            isRunning = false
            if let fd { shutdown(fd, SHUT_RDWR) }
        }
    }

    func configuration() -> VZCustomVirtioDeviceConfiguration {
        let config = VZCustomVirtioDeviceConfiguration()
        config.deviceID = 29
        config.pciClassID = 0xff
        config.pciSubclassID = 0
        config.virtioQueueCount = 2  // from the guest, to the guest
        config.provider = VZCustomVirtioDeviceDelegateProvider(deviceQueue: queue, delegate: self)
        return config
    }

    // MARK: - VZ, on `queue`

    func customVirtioConfiguration(_ configuration: VZCustomVirtioDeviceConfiguration, didCreateDevice device: VZCustomVirtioDevice) {
        device.delegate = self
    }
    func customVirtioDeviceDidAcceptDriverOk(_ device: VZCustomVirtioDevice) {
        self.device = device
        isRunning = true
        log("wireless: the guest's driver is ready")
    }
    func customVirtioDeviceWillPause(_ device: VZCustomVirtioDevice) { isRunning = false }
    func customVirtioDeviceWillResume(_ device: VZCustomVirtioDevice) { isRunning = true; deliver() }
    func customVirtioDeviceWillStop(_ device: VZCustomVirtioDevice) { isRunning = false }
    func customVirtioDeviceWillReset(_ device: VZCustomVirtioDevice) { isRunning = false; incoming.removeAll() }

    func customVirtioDevice(_ device: VZCustomVirtioDevice, didReceiveNotificationFor queue: VZVirtioQueue) {
        guard queue.queueIndex == 0 else { return deliver() }
        while let element = queue.nextElement() { autoreleasepool { send(element) } }
    }

    private func send(_ element: VZVirtioQueueElement) {
        defer { element.returnToQueue() }
        // The guest passes its whole buffer; the message says how long it is.
        let available = element.readBuffersAvailableByteCount
        guard available <= WirelessRelay.longestMessage, let bytes = try? element.readBytes(withExactLength: available), bytes.count >= 4 else { return }
        let length = Int(bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) })
        guard length >= 16, length <= bytes.count, let fd else { return }
        // A helper that has stopped reading must not hold up the VM: the reading thread then connects again.
        if !WirelessRelay.write(WirelessRelay.framed(Array(bytes.prefix(length))), to: fd) {
            shutdown(fd, SHUT_RDWR)
            self.fd = nil
        }
    }

    // MARK: - From the helper, on `queue`

    private func receive(_ message: [UInt8]) {
        guard !isClosed else { return }
        if !incoming.append(message), let fd {
            log("wireless: the guest takes no answers any more")
            incoming.removeAll()
            shutdown(fd, SHUT_RDWR)
        }
        deliver()
    }

    private func deliver() {
        guard isRunning, !incoming.isEmpty, let queue = device?.queue(at: 1) else { return }
        incoming.drain { message in
            guard let element = queue.nextElement() else { return false }
            if message.count <= element.writeBuffersAvailableByteCount { try? element.write(Data(message)) }
            element.returnToQueue()
            return true
        }
    }
}
