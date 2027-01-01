import Dispatch
import Foundation
import IOKit
import Synchronization

/// The USB board with real parts (docs/30, stage 5C), for as long as a VM runs. It is found again
/// when it was unplugged. All blocking happens on a queue of its own.
public final class USBBoard: @unchecked Sendable {
    /// By the number the board tells.
    public enum Kind: UInt8, CaseIterable, Sendable {
        case rp2040Zero = 2, atomS3Lite = 3

        public var name: String {
            switch self {
            case .rp2040Zero: "RP2040-Zero"
            case .atomS3Lite: "AtomS3 Lite"
            }
        }

        /// In the order in which the board tells of them.
        public var pins: [BoardDefinition.Pin] {
            switch self {
            case .rp2040Zero: [.gp14, .gp15, .gp26, .gp27]
            case .atomS3Lite: [.atomG1, .atomG41, .atomG5, .atomG6]
            }
        }

        /// Other devices have it too: `connected` also goes by the product name.
        var usbID: (vendor: Int, product: Int) {
            switch self {
            case .rp2040Zero: (0x2E8A, 0x000A)
            case .atomS3Lite: (0x303A, 0x4001)
            }
        }
    }

    public enum State: String, Codable, Sendable {
        case connected
        /// Not plugged into this Mac, or given to a VM as a USB accessory.
        case missing
        /// It is there, but doesn't answer, or something else uses it.
        case unusable
        /// It is of a kind that this version has no use for, or that the lines' pins aren't of.
        case otherKind
    }

    /// For a pin that can be an output.
    public enum PinChange: Equatable, Sendable {
        /// Make it an output with this value.
        case begin(high: Bool)
        /// Only while it has been an output all the time: a connection that ends lets go of it, and
        /// nobody expects a pin to be driven again by itself when the next one begins.
        case set(high: Bool)
        case release
    }

    /// Well within the second after which the board ends a quiet session.
    private static let interval = DispatchTimeInterval.milliseconds(400)
    /// How long `close` waits. A board that doesn't answer mustn't hold up the end of a VM.
    private static let patience = DispatchTimeInterval.milliseconds(500)

    private let serial: String
    /// Nil when it may be any.
    private let kind: Kind?
    private let path: @Sendable () -> String?
    private let onInputs: @Sendable ([BoardInput]) -> Void
    private let onChange: @Sendable (State) -> Void
    private let queue = DispatchQueue(label: "org.izawa.HanaLima.driver.usb-board", qos: .userInitiated)
    private let current = Mutex(State.missing)
    /// The addresses where a transfer went well since the board was connected.
    private let answered = Mutex(Set<UInt8>())
    /// What `showFault` has for the board, until the queue gets to it.
    private let waitingStrike = Mutex(BoardProtocol.Strike?.none)
    /// Whether there is a port. `state` goes on saying `connected` until the board was looked for again.
    private let hasPort = Mutex(false)
    /// How often `cancel` was called, and `releasePins`.
    private let cancellations = Mutex(0), releases = Mutex(0)
    // On `queue` only.
    private var port: BoardSerialPort? {
        didSet { hasPort.withLock { $0 = port != nil } }
    }
    private var takesStrikes = false
    /// The board's, when it takes changes of them.
    private var pins: [BoardDefinition.Pin] = []
    /// The outputs of this session.
    private var outputs: Set<BoardDefinition.Pin> = []
    /// Reads from the port between the requests.
    private var source: (any DispatchSourceRead)?
    private var timer: (any DispatchSourceTimer)?

    public var state: State { current.withLock(\.self) }

    /// The addresses that are known to be real parts': those that have answered the guest since the
    /// board was connected. While it is away, its parts may be exchanged.
    public var partAddresses: [UInt8] { answered.withLock { $0.sorted() } }

    /// `kind` is the one whose pins the lines are: with another, they would be other pins. `path`
    /// finds the board's serial port, or nil. `onChange` is called on a queue of this class,
    /// for the first time when the state isn't `missing`. So is `onInputs`, with all the lines from
    /// the parts, when the board is connected, when one has changed, and with each PING: by its
    /// levels a change that got lost, or that a replay hid, is made up for.
    public init(serial: String, kind: Kind? = nil, path: (@Sendable () -> String?)? = nil, onInputs: @escaping @Sendable ([BoardInput]) -> Void = { _ in },
                onChange: @escaping @Sendable (State) -> Void) {
        self.onInputs = onInputs
        self.serial = serial
        self.kind = kind
        self.path = path ?? { Self.connected()[serial]?.path }
        self.onChange = onChange
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: Self.interval, leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in self?.keepAlive() }
        self.timer = timer
        timer.activate()
    }

    deinit {
        timer?.cancel()
        source?.cancel()
    }

    /// One answer per message, on a queue of this class. A transfer that may have reached a part
    /// isn't sent again.
    public func transfer(_ messages: [I2CMessage], completion: @escaping @Sendable ([I2CAnswer]) -> Void) {
        let count = cancellations.withLock(\.self)
        queue.async {
            completion(self.carryOut(messages) { count == self.cancellations.withLock(\.self) })
        }
    }

    /// The transfers that haven't been sent yet won't be: who asked for them is gone.
    public func cancel() { cancellations.withLock { $0 += 1 } }

    /// Whether it was done, on a queue of this class, and after `onInputs` with what it did to the
    /// lines. One that may have been done isn't sent again.
    public func change(_ pin: BoardDefinition.Pin, _ change: PinChange, completion: @escaping @Sendable (Bool) -> Void) {
        let count = releases.withLock(\.self)
        queue.async {
            completion(self.carryOut(change, on: pin) { count == self.releases.withLock(\.self) })
        }
    }

    /// Lets go of every output before anything that is asked for after this. What was asked for
    /// before and hasn't been sent yet won't be.
    public func releasePins() {
        releases.withLock { $0 += 1 }
        queue.async {
            for pin in self.outputs { _ = self.carryOut(.release, on: pin) { true } }
        }
    }

    /// Tells the board what a fault did to a transfer of the guest's, if it did anything: of the
    /// messages that went to it and their answers alone the board's LED would show a transfer
    /// that went well, or none. `answers` are the guest's. Nobody waits for it, and only the last
    /// one waits to be sent: a guest can have transfers fail much faster than the board takes
    /// word of them, and its LED shows one at a time.
    public func showFault(in messages: [I2CMessage], _ answers: [I2CAnswer]) {
        guard let strike = BoardProtocol.Strike(messages, answers) else { return }
        let isQueued = waitingStrike.withLock { waiting in
            defer { waiting = strike }
            return waiting != nil
        }
        guard !isQueued else { return }
        queue.async {
            let strike = self.waitingStrike.withLock { waiting in
                defer { waiting = nil }
                return waiting
            }
            guard let strike, let port = self.port, self.takesStrikes else { return }
            do { try port.strike(strike) } catch { self.drop() }
        }
    }

    /// Why none of a transfer would get to a part, as far as that shows before it is tried. The
    /// board refuses all of a transfer that is too long for it, or that reads nothing in one of
    /// its messages.
    public func refusal(of messages: [I2CMessage]) -> I2CAnswer.Failure? {
        if !BoardProtocol.fits(messages) || messages.contains(where: { $0.direction == .read(0) }) { return .unsupported }
        return hasPort.withLock(\.self) ? nil : .noBoard
    }

    /// Lets the board go, after the transfer that is under way, and waits a moment for that: a
    /// program that ends before the board was told looks to the board like a Mac that got lost.
    /// Not from this class's queue.
    public func close() {
        cancel()
        releases.withLock { $0 += 1 }
        let isDone = DispatchSemaphore(value: 0)
        queue.async {
            self.timer?.cancel()
            self.timer = nil
            try? self.port?.goodbye()
            self.drop()
            isDone.signal()
        }
        _ = isDone.wait(timeout: .now() + Self.patience)
    }

    private func carryOut(_ messages: [I2CMessage], isWanted: () -> Bool) -> [I2CAnswer] {
        guard BoardProtocol.fits(messages) else { return Self.failed(.unsupported, messages.count) }
        guard let port, isWanted() else { return Self.failed(.noBoard, messages.count) }
        do {
            var result = try port.transfer(messages)
            if result.status == .wrongSession {
                // The Mac slept, for instance. The board says so before it does anything.
                try beginSession(port)
                guard isWanted() else { return Self.failed(.noBoard, messages.count) }
                result = try port.transfer(messages)
            }
            let answers = Self.answers(result, count: messages.count)
            answered.withLock { $0.formUnion(zip(messages, answers).filter { $1.bytes != nil }.map(\.0.address)) }
            return answers
        } catch {
            drop()  // The timer connects again; the guest needn't wait for that.
            return messages.map { _ in .failed(.unknown) }
        }
    }

    private func carryOut(_ change: PinChange, on pin: BoardDefinition.Pin, isWanted: () -> Bool) -> Bool {
        // The end of a session has let go of all of them.
        guard change != .release || outputs.contains(pin) else { return true }
        guard let port, pins.contains(pin), isWanted() else { return false }
        let high: Bool?
        switch change {
        case .begin(let value): high = value
        case .set(let value):
            guard outputs.contains(pin) else { return false }
            high = value
        case .release: high = nil
        }
        do {
            var isDone = try port.drive(UInt8(pin.index), high: high)
            if isDone == nil {
                try beginSession(port)
                if high == nil { return true }
                guard case .begin = change, isWanted() else { return false }
                isDone = try port.drive(UInt8(pin.index), high: high)
            }
            guard isDone == true else { return false }
            if high == nil { outputs.remove(pin) } else { outputs.insert(pin) }
            return true
        } catch {
            drop()  // That lets go of it, whatever became of this.
            return change == .release
        }
    }

    private func keepAlive() {
        guard timer != nil else { return }
        guard let port else { return connect() }
        do {
            // When the board has ended the last session. `carryOut` does the same.
            if try !port.ping() { try beginSession(port) }
        } catch {
            drop()
        }
    }

    /// With the same board: it has let go of its outputs.
    private func beginSession(_ port: BoardSerialPort) throws {
        outputs = []
        _ = try port.hello()
    }

    /// The next connection is the timer's: this one is closed only when its source has ended.
    private func drop() {
        source?.cancel()
        source = nil
        port = nil
        outputs = []
        answered.withLock { $0 = [] }
    }

    /// Not before its serial number is known: the lines of another board aren't for this VM.
    private func listen(to port: BoardSerialPort) {
        port.onInputs = onInputs
        let source = DispatchSource.makeReadSource(fileDescriptor: port.descriptor, queue: queue)
        nonisolated(unsafe) let kept = port  // On `queue` only.
        source.setEventHandler { [weak self] in
            guard let self, self.port === kept else { return }
            do { try kept.receive() } catch { self.drop() }
        }
        source.setCancelHandler { withExtendedLifetime(kept) {} }
        source.activate()
        self.source = source
    }

    /// Anew: a reply to a request of the last session can't be taken for one of this.
    private func connect() {
        var next = State.missing
        if timer != nil, let path = path() {
            next = .unusable
            if let port = try? BoardSerialPort(path: path), let hello = try? port.hello(), hello.id == serial,
               hello.features & BoardProtocol.i2cFeature != 0 {
                next = .otherKind
                if let found = Kind(rawValue: hello.kind), kind == nil || found == kind {
                    next = .connected
                    use(port, hello, found)
                } else {
                    try? port.goodbye()
                }
            }
        }
        if next != state {
            current.withLock { $0 = next }
            onChange(next)
        }
    }

    private func use(_ port: BoardSerialPort, _ hello: BoardProtocol.Hello, _ kind: Kind) {
        self.port = port
        takesStrikes = hello.features & BoardProtocol.strikeFeature != 0
        pins = hello.features & BoardProtocol.outputFeature != 0 ? kind.pins : []
        listen(to: port)
    }

    private static func failed(_ reason: I2CAnswer.Failure, _ count: Int) -> [I2CAnswer] {
        count > 0 ? [.failed(reason)] + Array(repeating: .skipped, count: count - 1) : []
    }

    static func answers(_ result: BoardProtocol.TransferResult, count: Int) -> [I2CAnswer] {
        let done = result.answers.map(I2CAnswer.ok)
        func then(_ answer: I2CAnswer) -> [I2CAnswer] { done + [answer] + Array(repeating: .skipped, count: count - done.count - 1) }
        return switch result.status {
        case .ok: done
        case .malformed, .unsupported: failed(.unsupported, count)
        case .noAddress, .dataRefused: then(.refused(byte: result.byte))
        case .clockHeld: then(.failed(.clockHeld))
        case .stuck: then(.failed(.lineStuck))
        case .timedOut: then(.failed(.unknown))
        case .wrongSession: failed(.noBoard, count)
        }
    }

    // MARK: - Finding boards

    /// The boards on this Mac with their serial ports, by serial number. Opens none of them.
    public static func connected() -> [String: (kind: Kind, path: String)] {
        var boards: [String: (kind: Kind, path: String)] = [:]
        for port in USBSerialPort.connected() {
            guard let kind = Kind.allCases.first(where: { $0.usbID == port.usbID }), port.product == "HanaLima Board" else { continue }
            boards[port.serial] = (kind, port.path)
        }
        return boards
    }
}

/// What macOS says of a serial port on USB.
struct USBSerialPort {
    var usbID: (vendor: Int, product: Int)
    var product: String
    var serial: String
    var path: String

    /// Opens none of them.
    static func connected() -> [USBSerialPort] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOSerialBSDClient"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var ports: [USBSerialPort] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func property(_ key: String) -> Any? {
                IORegistryEntrySearchCFProperty(service, kIOServicePlane, key as CFString, kCFAllocatorDefault,
                                                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
            }
            guard let vendor = property("idVendor") as? Int, let id = property("idProduct") as? Int, let product = property("USB Product Name") as? String,
                  let serial = property("USB Serial Number") as? String, let path = property("IOCalloutDevice") as? String else { continue }
            ports.append(.init(usbID: (vendor, id), product: product, serial: serial, path: path))
        }
        return ports
    }
}
