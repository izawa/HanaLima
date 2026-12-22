import Foundation
import LimaKit
import MCPKit

/// What the `fault` tool was asked (docs/27 chapter 14). Every fault goes as a scenario; a single
/// fault is a scenario of one step.
public struct FaultCommand: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case create(bytes: Int64)
        case start(FaultScenarioDraft)
        /// End the armed or active fault, or the scenario, whoever started it.
        case clear
        case clearSectors
    }

    public var vm: String
    public var action: Action

    static let sizeRange = 1...4096
    static let defaultSizeGiB = 2

    public init(_ arguments: DeviceArguments) throws {
        typealias Failure = DeviceArguments.Failure
        guard let input = arguments.input.objectValue else { throw Failure.invalid("arguments must be an object") }
        guard let vm = input["vm"]?.stringValue, !vm.isEmpty else { throw Failure.invalid("vm is required") }
        self.vm = vm
        // Exactly the action's arguments: a misplaced one would change nothing, silently.
        func only(_ allowed: String...) throws {
            if let other = input.keys.sorted().first(where: { !(["key", "vm", "action"] + allowed).contains($0) }) {
                throw Failure.invalid("\(other) isn't an argument of this action")
            }
        }
        switch input["action"]?.stringValue {
        case "create":
            try only("sizeGiB")
            guard let size = input["sizeGiB"].map(\.intValue) ?? Self.defaultSizeGiB, Self.sizeRange.contains(size) else {
                throw Failure.invalid("sizeGiB must be an integer in 1...4096")
            }
            action = .create(bytes: Int64(size) << 30)
        case "start":
            try only("steps")
            guard let steps = input["steps"], steps.arrayValue != nil else { throw Failure.invalid("steps (an array) is required for start") }
            guard Self.numbersAreExact(steps) else { throw Failure.invalid("numbers in steps must be whole and below 10^15") }
            do {
                action = .start(try FaultScenarioDraft.parse(json: Data(MCPKit.JSONValue.object(["steps": steps]).jsonString().utf8)))
            } catch {
                throw Failure.invalid(error.english)
            }
            // The decoder takes some for a key left out: a file's null length would mean the whole file.
            guard !Self.hasNull(steps) else { throw Failure.invalid("null in steps: leave the key out instead") }
        case "clear": try only(); action = .clear
        case "clear_sectors": try only(); action = .clearSectors
        default: throw Failure.invalid("action must be create, start, clear or clear_sectors")
        }
    }

    /// JSON numbers arrive as `Double`: a rounded sector or seed would be another one.
    private static func numbersAreExact(_ value: MCPKit.JSONValue) -> Bool {
        switch value {
        case .number: value.intValue != nil
        case .array(let items): items.allSatisfy(numbersAreExact)
        case .object(let fields): fields.values.allSatisfy(numbersAreExact)
        case .null, .bool, .string: true
        }
    }

    private static func hasNull(_ value: MCPKit.JSONValue) -> Bool {
        switch value {
        case .null: true
        case .array(let items): items.contains(where: hasNull)
        case .object(let fields): fields.values.contains(where: hasNull)
        case .number, .bool, .string: false
        }
    }

    public var cutsPower: Bool {
        if case .start(let draft) = action { draft.endsInPowerCut } else { false }
    }

    /// Whether a USB device of the person's is attached to the VM.
    public enum USBUse: Equatable, Sendable {
        case none, attached
        /// The driver didn't say: treated as attached.
        case unknown

        /// From the driver's `status`; `nil`: no answer.
        public init(_ status: DriverControl.Response?) {
            guard let status, status.ok else { self = .unknown; return }
            guard let routing = status.usbRouting else {
                // v0.19's driver takes accessories without saying which it has.
                self = status.usbTarget == nil ? .none : .unknown
                return
            }
            // Also on its way in or out.
            self = routing.devices.contains { [.attaching, .attached, .detaching].contains($0.state) } ? .attached : .none
        }
    }

    /// What MCP made, MCP may break without asking (the user's decision of 2026-12-22), but a
    /// power cut also stops a USB device in the middle of what it was doing, and that is the person's.
    public func needsApproval(owned: Bool, usb: USBUse) -> Bool {
        !owned || (cutsPower && usb != .none)
    }
}

extension FaultScenario.Problem {
    /// For MCP; the app words it in the person's language.
    public var english: String {
        switch self {
        case .syntax(let detail): "steps: \(detail)"
        case .stepCount(let count): "steps must be 1-64 (got \(count))"
        case .invalid(let step, let detail): "step \(step): \(detail)"
        case .waitRange(let step): "step \(step): waitSeconds must be 1-3600"
        case .powerCutNotLast(let step): "step \(step): powerCut can only be the last step"
        case .needsFlush(let step): "step \(step): the guest doesn't use FLUSH on this disk, so powerCut and afterFlushes can't be used"
        }
    }
}

extension GuestFileExtents.Failure {
    public var english: String {
        switch self {
        case .relativePath: "the path must start with /"
        case .notFound: "no such file"
        case .notRegular: "not a regular file"
        case .permission: "the login user can't read the file"
        case .noFaultDisk: "the guest doesn't see the fault disk"
        case .notOnFaultDisk: "the file isn't on the fault disk"
        case .unsupportedFilesystem(let type): "the file system \(FaultInspection.reason(type)) isn't supported; only ext4 is"
        case .noFilefrag: "the guest has no filefrag (e2fsprogs)"
        case .malformed: "the guest's answer couldn't be read"
        case .emptySelection: "offset and length select nothing in the file"
        case .notAllocated(.notPlaced?): "that part has no sectors yet; run sync in the guest first"
        case .notAllocated(.unwritten?): "that part is allocated but never written"
        case .notAllocated(.notOwn?): "that part is shared, compressed, encrypted or inline, so its sectors don't hold just its content"
        case .notAllocated(nil): "that part has a hole without sectors"
        case .tooManyRanges: "that part is in too many fragments; select less"
        }
    }
}

/// How a `fault` job words a scenario it follows.
public enum FaultScenarioReport {
    /// For the job's `current`: changes with the step and the phase only, so waiting clients
    /// aren't woken by a countdown.
    public static func progress(_ scenario: FaultScenarioStatus, phase: DiskFaultState.Phase) -> String {
        let doing = switch phase {
        case .armed: "armed, waiting for its trigger"
        case .active: "fault active"
        case .cut: "power cut"
        case .idle: scenario.waitRemainingSeconds == nil ? "between faults" : "waiting"
        }
        return "step \(scenario.step)/\(scenario.total): \(doing)"
    }

    /// `asked`: the power cut the scenario ends in; `cut` and `image`: what the log says about it.
    public static func result(vm: String, _ result: FaultScenarioRun.Result, step: Int, total: Int, failure: String? = nil,
                              asked: DiskFaultSpec? = nil, cut: DiskFaultEvent? = nil, image: DiskFaultEvent? = nil) -> JobTargetResult {
        let (outcome, message) = switch result {
        case .finished: ("done", "finished")
        case .powerCut: powerCut(asked, cut, image: image)
        case .cancelled: ("failed", "cancelled")
        case .triggerNotMet: ("failed", "triggerNotMet: the step's trigger wasn't reached within 30 minutes")
        case .vmStopped: ("failed", "vmStopped: the VM stopped before the end")
        case .reset: ("failed", "reset: the guest restarted before the end")
        case .failed: ("failed", "failed" + (failure.map { ": " + FaultInspection.reason($0) } ?? ""))
        }
        return JobTargetResult(target: vm, outcome: outcome, message: "\(message) (step \(step)/\(total)); counts and events: inspect faults")
    }

    /// The VM stopped, but a cut whose outcome is unknown or unrecorded isn't a usable result.
    private static func powerCut(_ asked: DiskFaultSpec?, _ event: DiskFaultEvent?, image: DiskFaultEvent?) -> (String, String) {
        guard let event else { return ("unverified", "powerCut, but its event isn't in the log: what became of the writes is unknown") }
        if event.droppedBytes == nil { return ("failed", "powerCut, but writing back failed: what the disk kept is unknown") }
        if let error = event.cutInfo?.saveError { return ("failed", "powerCut, but its record wasn't saved: " + FaultInspection.reason(error)) }
        if asked?.recordCut == true, event.cut == nil || event.cutInfo?.recordID == nil { return ("unverified", "powerCut, but its record isn't in the log") }
        let done = "powerCut" + (event.cutInfo?.recordID.map { ", record \($0.uuidString.lowercased())" } ?? "")
        guard asked?.keepImage == true else { return ("done", done) }
        if let error = image?.cutInfo?.imageError { return ("failed", done + ", but the disk wasn't kept: " + FaultInspection.reason(error)) }
        guard let id = image?.cutInfo?.imageID, id == event.cutInfo?.recordID else { return ("unverified", done + ", but whether the disk was kept isn't in the log") }
        return ("done", done + ", disk kept as \(id.uuidString.lowercased())")
    }
}
