// A small AppKit app that leaves one kind of background work behind and quits normally.
// run.sh builds one bundle per case and reads what macOS says about each after it quit.
import AppKit
import ServiceManagement

let args = CommandLine.arguments
if args.contains("--noop") { exit(0) }  // the SMAppService agent's program

let info = Bundle.main.infoDictionary!
let kase = info["ProbeCase"] as! String, dir = info["ProbeDir"] as! String
let agent = SMAppService.agent(plistName: "\(Bundle.main.bundleIdentifier!).job.plist")

func note(_ text: String) { try? text.write(toFile: "\(dir)/\(kase).result", atomically: true, encoding: .utf8) }

func run(_ tool: String, _ arguments: [String], wait: Bool = true) throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    try process.run()
    if wait { process.waitUntilExit() }
    return process
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            if args.contains("--unregister") {
                try agent.unregister()
            } else {
                switch kase {
                case "none": note("ok")
                case "child":
                    note("pid \(try run("/bin/sleep", ["120"], wait: false).processIdentifier)")
                case "smappservice":
                    try agent.register()
                    note("ok status \(agent.status.rawValue)")  // 1 enabled, 2 requires approval
                default:
                    let launchctl = try run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", info["ProbePlist"] as! String])
                    note(launchctl.terminationStatus == 0 ? "ok" : "failed \(launchctl.terminationStatus)")
                }
            }
        } catch { note("failed \(error.localizedDescription)") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { NSApp.terminate(nil) }
    }
}

let delegate = Delegate()
NSApplication.shared.delegate = delegate
NSApp.run()
