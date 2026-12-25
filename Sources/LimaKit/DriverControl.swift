import Darwin
import Foundation

/// HanaLima's side channel to its own Lima driver (`lima-driver-hanalima`, docs/09): what Lima's
/// driver interface has no call for. The driver listens on `<instance dir>/hanalima-ctl.sock`
/// while it runs; one request per connection, a JSON object and a newline each way.
///
/// Lima 2.2.1 can't show or capture an external driver's screen (its `RunGUI` call times out
/// after 10 s and `limactl screenshot` only reaches internal drivers), so the driver owns the
/// window and these calls open and capture it.
public enum DriverControl {
    public static let socketName = "hanalima-ctl.sock"
    /// The guest's virtio console, both ways (Lima's QEMU driver uses the same name).
    public static let serialSocketName = "serialv.sock"

    public enum Op: String, Codable, Sendable {
        /// What the driver is doing; answers `state` and `display`.
        case status
        /// Shows the VM's window (and brings it to the front).
        case openScreen
        /// A PNG of the VM's window; fails while the window is hidden.
        case screenshot
        /// Asks the guest to power off (ACPI); the driver pulls the plug after a while.
        case stop
        /// Pulls the plug now.
        case forceStop
        /// Pauses the VM in memory (VZ's pause): the guest's RAM stays in the driver's process
        /// and the guest sees only a jump in time (docs/11). Refused before SSH is set up.
        case pause
        /// Resumes a paused VM.
        case resume
        /// Hibernates (docs/11, stage 2): saves the guest's RAM and devices next to the disk and
        /// powers the VM off; the next start resumes from there. Needs the Mac unlocked; takes
        /// about a second per GiB of memory.
        case hibernate
        /// Detaches the attached USB device `usbDevice` and lets it come back by the routes, as
        /// if it had been plugged in again (docs/19). Drivers that can say so in
        /// `USBRoutingStatus.canReattach`; older ones answer "unknown request".
        case usbReattach
        /// Inspect the fault disk, arm one fault, or clear it (docs/27).
        case faultStatus, faultArm, faultClear
        /// Read the bad-sector table, or add, remove or clear entries (docs/27 chapter 9).
        case faultSectors, faultEditSectors
        /// Run faults in order (docs/27 chapter 11). Cancel with faultClear and its scenarioID.
        case faultScenarioStart
        /// The virtual board (docs/30, chapter 8). All answer `board`; boardTrace also what
        /// happened after event `boardAfter`, from the start if `boardRun` isn't this run.
        /// boardTape records or replays; its errors are the names of `BoardTape.Refusal`.
        /// boardArm puts a fault in and boardClear takes it out; theirs are `BoardFault.Refusal`'s.
        case boardStatus, boardSet, boardTrace, boardTape, boardArm, boardClear
    }

    /// The pid file of a hosted boot (`lima-driver-hanalima --hosted`: the rescue boot and the
    /// installer), distinct from `hanalima.pid` so Lima doesn't take the VM for one of its own.
    public static let hostedPIDName = "hanalima-hosted.pid"

    /// The pid of a hosted boot of `instanceDir` that is still alive, if any. The number is
    /// trusted only if that process is the driver booting this very directory (a pid file left
    /// by a crash may by now belong to anything).
    public static func hostedPID(instanceDir: URL) -> Int32? {
        guard let text = try? String(contentsOf: instanceDir.appending(path: hostedPIDName), encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0, kill(pid, 0) == 0 else { return nil }
        let command = commandLine(of: pid)
        guard command.contains("lima-driver-hanalima"), command.contains("--hosted"),
              command.contains(instanceDir.path.hasSuffix("/") ? String(instanceDir.path.dropLast()) : instanceDir.path) else { return nil }
        return pid
    }

    /// The pid of the driver running `instanceDir` under Lima (`hanalima.pid`), if that
    /// process is alive and is a HanaLima driver (a pid file left by a crash may by now belong
    /// to anything). Lima starts the driver without the folder in its arguments.
    public static func driverPID(instanceDir: URL) -> Int32? {
        guard let text = try? String(contentsOf: instanceDir.appending(path: "hanalima.pid"), encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0, kill(pid, 0) == 0,
              commandLine(of: pid).contains("lima-driver-hanalima") else { return nil }
        return pid
    }

    static func commandLine(of pid: Int32) -> String {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-o", "command=", "-p", "\(pid)"]
        let pipe = Pipe()
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return "" }
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        return String(decoding: out, as: UTF8.self)
    }

    public struct Request: Codable, Sendable {
        public var op: Op
        /// For usbReattach: the device's `registryID`, as `status` gave it.
        public var usbDevice: String?
        /// For usbReattach: the routes' revision the request was approved at; the driver
        /// refuses when it reads another. Nil asks for no such check.
        public var usbRevision: String?
        public var faultArm: FaultDiskArm?
        public var faultClear: FaultDiskClear?
        public var faultEditSectors: FaultSectorsEdit?
        public var faultScenario: FaultScenarioStart?
        /// The run (`BoardStatus.runID`) a change or `boardAfter` is about.
        public var boardRun: UUID?
        public var boardChange: BoardChange?
        public var boardAfter: UInt64?
        public var boardTape: BoardTapeCommand?
        public var boardFault: BoardFault?
        /// The fault to clear.
        public var boardFaultID: UUID?
        public init(op: Op, usbDevice: String? = nil, usbRevision: String? = nil,
                    faultArm: FaultDiskArm? = nil, faultClear: FaultDiskClear? = nil,
                    faultEditSectors: FaultSectorsEdit? = nil, faultScenario: FaultScenarioStart? = nil,
                    boardRun: UUID? = nil, boardChange: BoardChange? = nil, boardAfter: UInt64? = nil, boardTape: BoardTapeCommand? = nil,
                    boardFault: BoardFault? = nil, boardFaultID: UUID? = nil) {
            self.boardFault = boardFault
            self.boardFaultID = boardFaultID
            self.boardTape = boardTape
            self.boardRun = boardRun
            self.boardChange = boardChange
            self.boardAfter = boardAfter
            self.op = op; self.usbDevice = usbDevice; self.usbRevision = usbRevision
            self.faultArm = faultArm
            self.faultClear = faultClear
            self.faultEditSectors = faultEditSectors
            self.faultScenario = faultScenario
        }
    }

    public struct Response: Codable, Equatable, Sendable {
        public var ok: Bool
        public var error: String?
        /// VZ's state name: "running", "stopped", "paused"…, or "none" before Start.
        public var state: String?
        /// Whether the VM has a display (video.display other than "none").
        public var display: Bool?
        /// Whether the window is on screen now.
        public var screenShown: Bool?
        public var png: Data?
        /// A v0.19 driver: the VM is the single USB target and receives every USB accessory.
        /// Newer drivers answer `usbRouting` instead, so the app can tell one still running.
        public var usbTarget: Bool?
        /// The driver receives USB accessories and sends them by `USBRoutes` (docs/19).
        public var usbRouting: USBRoutingStatus?
        /// Whether this run has a fault disk. Older drivers omit this field.
        public var faultDisk: Bool?
        public var faultStatus: FaultDiskStatus?
        /// faultSectors and faultEditSectors: the table after the request, with the run it belongs to.
        public var badSectors: BadSectorTable?
        public var board: BoardStatus?
        public var boardEvents: [BoardEvent]?

        public init(ok: Bool, error: String? = nil, state: String? = nil, display: Bool? = nil,
                    screenShown: Bool? = nil, png: Data? = nil, usbRouting: USBRoutingStatus? = nil,
                    faultDisk: Bool? = nil, faultStatus: FaultDiskStatus? = nil, badSectors: BadSectorTable? = nil,
                    board: BoardStatus? = nil, boardEvents: [BoardEvent]? = nil) {
            self.board = board
            self.boardEvents = boardEvents
            self.badSectors = badSectors
            self.ok = ok
            self.error = error
            self.state = state
            self.display = display
            self.screenShown = screenShown
            self.png = png
            self.usbRouting = usbRouting
            self.faultDisk = faultDisk
            self.faultStatus = faultStatus
        }

        public static func failure(_ message: String) -> Response { Response(ok: false, error: message) }
    }

    public struct Failure: Error, CustomStringConvertible {
        public let description: String
        /// A negative reply is final. A lost reply to an idempotent request can be retried.
        public let isRefusal: Bool
        public init(_ description: String) {
            self.description = description
            isRefusal = false
        }
        fileprivate init(refusal: String) {
            description = refusal
            isRefusal = true
        }
    }

    /// A request line, its newline included; the driver reads no more.
    public static let maxRequestBytes = 64 * 1024

    /// The request's line without the newline; refuses one the driver would not read.
    public static func encode(_ request: Request) throws -> Data {
        let data = try JSONEncoder().encode(request)
        guard data.count + 1 <= maxRequestBytes else { throw Failure("the request is larger than 64 KiB") }
        return data
    }

    public static func socketPath(instanceDir: URL) -> String { instanceDir.appending(path: socketName).path }

    /// Whether the driver's control socket exists (it does only while the driver runs).
    public static func isAvailable(instanceDir: URL) -> Bool {
        FileManager.default.fileExists(atPath: socketPath(instanceDir: instanceDir))
    }

    /// Sends one request and waits for the answer (blocking; call off the main thread). A
    /// response with `ok == false` is thrown as `Failure`.
    public static func send(_ request: Request, instanceDir: URL, timeout: TimeInterval = 10) throws -> Response {
        let response = try exchange(try encode(request), socketPath: socketPath(instanceDir: instanceDir), timeout: timeout)
        let decoded = try JSONDecoder().decode(Response.self, from: response)
        guard decoded.ok else { throw Failure(refusal: decoded.error ?? "the driver refused the request") }
        return decoded
    }

    public static func screenshot(instanceDir: URL) throws -> Data {
        guard let png = try send(Request(op: .screenshot), instanceDir: instanceDir).png else {
            throw Failure("the driver sent no image")
        }
        return png
    }

    /// One line in, one line out, over a unix stream socket.
    static func exchange(_ line: Data, socketPath: String, timeout: TimeInterval) throws -> Data {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure("socket: \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Failure("socket path too long") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes + [0]) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { throw Failure("the driver isn't listening (\(String(cString: strerror(errno))))") }

        let out = [UInt8](line) + [10]
        var sent = 0
        while sent < out.count {
            let n = out.withUnsafeBytes { Darwin.send(fd, $0.baseAddress! + sent, out.count - sent, 0) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw Failure("write to the driver failed") }
            sent += n
        }

        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else {
                if received.isEmpty { throw Failure(n == 0 ? "the driver closed the connection" : "no answer from the driver in \(Int(timeout)) s") }
                return received
            }
            received.append(contentsOf: buffer[0..<n])
            if buffer[n - 1] == 10 { return received }
        }
    }
}

/// What a driver says about the USB accessories it is told of (docs/19, routing): every
/// accessory assigned to HanaLima reaches every driver, attached or not.
public struct USBRoutingStatus: Codable, Equatable, Sendable {
    /// This VM, as routes name it.
    public var me: USBTarget?
    /// The revision of the routes the driver works by; nil while it has none it can read.
    public var revision: String?
    /// Why the routes can't be read (the driver then changes nothing), or why receiving failed.
    public var error: String?
    public var devices: [Device]
    /// The driver takes `usbReattach` (nil from older drivers).
    public var canReattach: Bool?

    public init(me: USBTarget?, revision: String?, error: String?, devices: [Device], canReattach: Bool? = nil) {
        self.canReattach = canReattach
        self.me = me
        self.revision = revision
        self.error = error
        self.devices = devices
    }

    public struct Device: Codable, Equatable, Sendable {
        /// The accessory's IORegistry ID, hex: this connection only (it changes when the device
        /// is enumerated again).
        public var registryID: String
        public var identity: USBDeviceIdentity
        /// Where the routes send it, and by which rule; or why it is held.
        public var destination: USBTarget?
        public var rule: USBRouteDecision.Rule?
        public var hold: USBRouteDecision.Hold?
        public var state: State
        public var error: String?

        public init(registryID: String, identity: USBDeviceIdentity, destination: USBTarget?,
                    rule: USBRouteDecision.Rule?, hold: USBRouteDecision.Hold?, state: State, error: String?) {
            self.registryID = registryID
            self.identity = identity
            self.destination = destination
            self.rule = rule
            self.hold = hold
            self.state = state
            self.error = error
        }
    }

    public enum State: String, Codable, Sendable {
        /// Known, not attached to this VM.
        case observed
        /// Ours, waiting: the VM can't take it now (paused, stopping), or another VM may still
        /// be letting it go.
        case waiting
        case attaching
        case attached
        case detaching
    }
}
