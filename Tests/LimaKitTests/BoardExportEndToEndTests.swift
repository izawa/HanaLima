import Foundation
import Testing
@testable import LimaKit

/// The files a person can save (docs/30, stage 3B), read by a program that knows nothing of
/// HanaLima: sigrok's VCD reader and I2C decoder, in the guest that made the transfers.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"),
       .enabled(if: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
                "Custom virtio devices require macOS 27 or later"),
       .enabled(if: BoardGuest.template != "alpine", "Alpine has no sigrok-cli: set HANALIMA_E2E_TEMPLATE=ubuntu-lts"))
struct BoardExportEndToEndTests {
    @Test(.timeLimit(.minutes(15)))
    func sigrokReadsTheSameBytes() async throws {
        let vm = "hanalima-e2e-bvcd-\(BoardGuest.template)"
        defer { BoardGuest.delete(vm) }
        let guest = try await BoardGuest(vm, board: BoardDefinition(
            i2c: [.init(address: 0x48, celsius: 25), .init(address: 0x49, celsius: -25)], gpio: .init(lines: ["LED", "SENSE out"], wires: [["LED", "SENSE out"]])))
        try await guest.install(command: "i2ctransfer", apk: "i2c-tools", apt: "i2c-tools")
        try await guest.install(command: "gpioset", apk: "libgpiod", apt: "gpiod")
        try await guest.install(command: "sigrok-cli", apk: "", apt: "sigrok-cli")
        let bus = try await guest.findBus()
        func trace(after: BoardStatus? = nil) throws -> (events: [BoardEvent], status: BoardStatus) {
            let answer = try DriverControl.send(.init(op: .boardTrace, boardRun: after?.runID, boardAfter: after?.lastEvent ?? 0), instanceDir: guest.dir)
            return (try #require(answer.boardEvents), try #require(answer.board))
        }

        let before = try trace().status
        try await guest.sh("""
            t() { i2ctransfer -y \(bus) "$@" >/dev/null 2>&1 || true; }
            t w1@0x48 0x00 r2
            t w3@0x48 0x02 0x55 0xAA
            t w1@0x48 0x0f r2@0x48 w1@0x49 0x00 r2@0x49
            t r1@0x48
            t w1@0x50 0x00 r2
            t w3@0x48 0x05 0x01 0x02
            """)
        let transfers = try trace(after: before).events.compactMap { if case .i2c(let transfer) = $0.kind { transfer } else { nil } }
        #expect(transfers.count == 6)
        #expect(transfers.filter(\.succeeded).count == 4)
        for (index, transfer) in transfers.enumerated() {
            for speed in I2CWaveform.Speed.allCases {
                try await put(BoardExport.vcd(I2CWaveform(transfer, speed: speed)), "/run/i2c.vcd", guest)
                let text = try await guest.sh("""
                    sigrok-cli -I vcd -i /run/i2c.vcd -P i2c:scl=SCL_calculated:sda=SDA_calculated -A i2c=addr-data
                    """)
                #expect(text.split(separator: "\n").map(String.init) == Self.expected(transfer), "transfer \(index) at \(speed)")
                print("transfer \(index) at \(speed): \(text.replacing("i2c-1: ", with: "").replacing("\n", with: ", "))")
            }
        }

        // The GPIO lines: the levels another program sees are those of the events.
        let start = try trace().status
        try await guest.sh("timeout 2 gpioset -c $(gpiodetect | awk '/virtio/{print $1}') -t 5ms LED=1 || true")
        var log = BoardLog()
        let gpio = try trace(after: start)
        log.add(gpio.events, status: gpio.status)
        let edges = gpio.events.count { if case .level(line: 0, _, _) = $0.kind { true } else { false } }
        #expect(edges > 20)
        try await put(BoardExport.vcd(log.levels(lineCount: 2), names: gpio.status.lines.map(\.name)), "/run/gpio.vcd", guest)
        let bits = try await guest.sh("sigrok-cli -I vcd:downsample=1000 -i /run/gpio.vcd -C GPIO0_LED -O csv:header=false:label=off 2>/run/err | grep '^[01]' | uniq | wc -l; cat /run/err >&2")
        #expect(Int(bits.trimmingCharacters(in: .whitespaces)).map { abs($0 - edges) <= 1 } == true, "\(bits) levels, \(edges) edges")
    }

    private func put(_ file: Data, _ path: String, _ guest: BoardGuest) async throws {
        try await guest.sh("base64 -d > \(path) <<'EOF'\n\(file.base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed]))\nEOF")
    }

    /// The decoder's words for what the record says.
    private static func expected(_ transfer: I2CRecord) -> [String] {
        var lines: [String] = []
        let sent = transfer.messages.filter { $0.outcome != .skipped }
        for (index, message) in sent.enumerated() {
            let name = message.isRead ? "read" : "write"
            let data = message.data.prefix(message.refusedByte ?? message.data.count)
            lines += [index == 0 ? "Start" : "Start repeat", name.capitalized, "Address \(name): \(String(format: "%02X", message.address))"]
            lines += data.flatMap { ["ACK", "Data \(name): \(String(format: "%02X", $0))"] }
            lines.append(message.isRead || message.outcome == .failed ? "NACK" : "ACK")
        }
        return (lines + ["Stop"]).map { "i2c-1: \($0)" }
    }
}
