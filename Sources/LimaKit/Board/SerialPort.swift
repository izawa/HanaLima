import Darwin
import Foundation

/// A USB serial port that nobody else can open meanwhile. Its calls block.
final class SerialPort {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        /// Another program has the port.
        var isBusy = false
    }

    let descriptor: Int32

    /// `/dev/cu.usbmodem…`. 1200 baud restarts a HanaLima board for a new firmware.
    init(path: String, baud: Int32 = B115200) throws {
        descriptor = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
        // `deinit` runs, and closes it, also when this throws.
        guard descriptor >= 0 else { throw Self.failure("can't open \(path)") }
        var settings = termios()
        // TIOCEXCL keeps out who comes later. Who came before may only have a lock, as esptool does.
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0, ioctl(descriptor, TIOCEXCL) == 0, tcgetattr(descriptor, &settings) == 0 else { throw Self.failure("can't use \(path)") }
        cfmakeraw(&settings)
        settings.c_cflag |= tcflag_t(CLOCAL | CREAD)
        cfsetspeed(&settings, speed_t(baud))
        guard tcsetattr(descriptor, TCSANOW, &settings) == 0, tcflush(descriptor, TCIOFLUSH) == 0 else { throw Self.failure("can't set up \(path)") }
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }

    /// What has arrived; nothing when that isn't anything.
    func read() throws -> ArraySlice<UInt8> {
        var buffer = [UInt8](repeating: 0, count: 1024)
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        if count < 0, errno == EAGAIN || errno == EINTR { return [] }
        guard count > 0 else { throw count == 0 ? Failure(description: "the board is gone") : Self.failure("can't read from the board") }
        return buffer.prefix(count)
    }

    func write(_ bytes: [UInt8], until deadline: ContinuousClock.Instant) throws {
        var rest = bytes[...]
        while !rest.isEmpty {
            try wait(for: POLLOUT, until: deadline)
            let count = rest.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            if count < 0, errno == EAGAIN || errno == EINTR { continue }
            guard count >= 0 else { throw Self.failure("can't write to the board") }
            rest = rest.dropFirst(count)
        }
    }

    func wait(for event: Int32, until deadline: ContinuousClock.Instant) throws {
        while true {
            let left = (deadline - .now) / .milliseconds(1)
            guard left > 0 else { throw Failure(description: "the board doesn't answer") }
            var entry = pollfd(fd: descriptor, events: Int16(event), revents: 0)
            let ready = poll(&entry, 1, Int32(left.rounded(.up)))
            if ready > 0, .now < deadline {
                guard entry.revents & Int16(event) != 0 else { throw Failure(description: "the board is gone") }
                return
            }
            guard ready >= 0 || errno == EINTR else { throw Self.failure("can't wait for the board") }
        }
    }

    private static func failure(_ what: String) -> Failure {
        let code = errno
        return Failure(description: "\(what): \(String(cString: strerror(code)))", isBusy: code == EBUSY || code == EWOULDBLOCK)
    }
}
