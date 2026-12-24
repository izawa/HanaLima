// A small AppKit app that leaves one kind of background work behind and quits normally.
// run.sh builds one bundle per case and reads what macOS says about each after it quit.
import AppKit
import ServiceManagement

let args = CommandLine.arguments
if args.contains("--noop") { exit(0) }  // the SMAppService agent's program

if let i = args.firstIndex(of: "--relay") {
    let gui = "gui/\(getuid())"
    for a in [["bootstrap", gui, args[i+1]], ["bootout", gui + "/" + args[i+2]], ["bootstrap", gui, args[i+1]]] {
        let q = Process(); q.executableURL = URL(fileURLWithPath: "/bin/launchctl"); q.arguments = a
        try? q.run(); q.waitUntilExit(); Thread.sleep(forTimeInterval: 0.5)
    }
    exit(0)
}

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
                case "smappservice", "smrelay":
                    try agent.register()
                    note("ok status \(agent.status.rawValue)")  // 1 enabled, 2 requires approval
                default:
                    let dst = info["ProbePlist"] as! String
                    if kase.hasPrefix("m"), kase.contains("app") {
                        try Data(contentsOf: URL(fileURLWithPath: info["ProbeSrc"] as! String)).write(to: URL(fileURLWithPath: dst), options: .atomic)
                    }
                    if kase.contains("wait") { Thread.sleep(forTimeInterval: 6) }
                    if kase.hasPrefix("mre") {
                        _ = try run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", dst])
                        _ = try run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(Bundle.main.bundleIdentifier!).job"])
                        Thread.sleep(forTimeInterval: kase.contains("slow") ? 6 : 1)
                    }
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
