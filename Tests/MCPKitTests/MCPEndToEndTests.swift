import Darwin
import Foundation
import MCPKit
import Testing

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["HANALIMA_E2E"] == "1"))
struct MCPEndToEndTests {
    @Test(.timeLimit(.minutes(25)))
    func buildOperateAndDeleteTopology() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let home = root.appending(path: "build/mcp-e2e")
        let log = home.appending(path: "app.log")
        do {
            let files = FileManager.default
            let app = root.appending(path: "build/HanaLima.app")
            try require(files.fileExists(atPath: app.path), "Run scripts/build-app.sh first (debug build required)")
            // By process name: `-f` would also match any shell whose command line mentions the app.
            let running = try run(URL(filePath: "/usr/bin/pgrep"), ["-x", "HanaLima"])
            try require(running.status == 1, "quit HanaLima first (pgrep status \(running.status): \(running.text))")
            let limactl = try locateLima()
            // Keep the socket path short: sockaddr_un allows only 104 bytes on macOS.
            try require(home.appending(path: "agent.sock").path.utf8.count < 104, "MCP socket path is too long: \(home.path)")
            if files.fileExists(atPath: home.path) { try files.removeItem(at: home) }
            try files.createDirectory(at: home, withIntermediateDirectories: true)
            files.createFile(atPath: log.path, contents: nil)
            let logHandle = try FileHandle(forWritingTo: log)
            defer { try? logHandle.close() }
            let client = Client(helper: app.appending(path: "Contents/Helpers/hanalima-mcp"), home: home, log: logHandle)
            let names = ["hanalima-e2e-mgw", "hanalima-e2e-mc1", "hanalima-e2e-mc2"]
            let copyName = "hanalima-e2e-mcopy", joiner = "hanalima-e2e-mc3"
            let made = names + [joiner, copyName]  // what cleanup removes
            // A range, an alias or an L2 network left in networks.json keeps older apps from reading it.
            let madeNetworks = ["e2e-mcp", "e2e-mcl2"]
            let process = Process()
            process.executableURL = app.appending(path: "Contents/MacOS/HanaLima")
            process.environment = ProcessInfo.processInfo.environment.merging([
                "HANALIMA_MCP_HOME": home.path, "HANALIMA_MCP_ACCEPT": "1",
                "HANALIMA_MCP_AUTO_APPROVE": "1", "HANALIMA_MCP_LAUNCH": "1",
                // fetch_file's folder, which the person picks in the app otherwise.
                "HANALIMA_MCP_FETCH_FOLDER": home.appending(path: "fetched").path,
            ]) { _, new in new }
            process.standardOutput = logHandle
            process.standardError = logHandle
            try process.run()
            // Cleanup must finish inside defer; an unstructured Task could outlive the test.
            defer {
                // The capture this test starts stays on the Mac after its network is deleted.
                let captures = supportFile("Captures")
                for file in (try? files.contentsOfDirectory(atPath: captures.path)) ?? [] where file.hasPrefix("e2e-mcp-") {
                    try? files.removeItem(at: captures.appending(path: file))
                }
                do {
                    let remaining = try existingVMs(limactl).filter { made.contains($0) }
                    // Only networks actually created before a possible build failure.
                    let networks = try storedNames("networks", supportFile("networks.json")).filter { madeNetworks.contains($0) }
                    if !remaining.isEmpty || !networks.isEmpty {
                        let reply = try client.call("delete", arguments: [
                            "key": UUID().uuidString, "vms": remaining, "networks": networks,
                        ])
                        let finished = try client.wait(reply.text, seconds: 120)
                        try require(try jobHeader(finished).state == .succeeded, finished)
                    }
                } catch {
                    logHandle.write(Data("\nMCP cleanup: \(error)\n".utf8))
                }
                stop(process)
                do {
                    for name in try existingVMs(limactl) where made.contains(name) {
                        let result = try run(limactl, ["delete", "--force", name], timeout: 60)
                        try require(result.status == 0, "Fallback deletion of \(name): \(result.text)")
                    }
                    try require(try Set(existingVMs(limactl)).isDisjoint(with: made), "Cleanup left test VMs behind")
                } catch {
                    Issue.record("Cleanup failed: \(error). App log: \(log.path)")
                }
            }

            let deadline = ContinuousClock.now + .seconds(30)
            while !files.fileExists(atPath: home.appending(path: "agent.sock").path),
                  process.isRunning, ContinuousClock.now < deadline {
                Thread.sleep(forTimeInterval: 0.1)
            }
            try require(process.isRunning && files.fileExists(atPath: home.appending(path: "agent.sock").path),
                        "HanaLima did not create agent.sock within 30 seconds")
            let listed = try client.request("tools/list")
            let tools = listed["tools"]?.arrayValue ?? []
            try require(tools.count == 11 && Set(tools.compactMap { $0["name"]?.stringValue })
                        == Set(["inspect", "plan", "apply", "vm", "exec", "job", "capture", "usb", "fault", "wireless", "delete"]),
                        "Unexpected tools/list: \(listed)")
            let context = try client.call("inspect", arguments: [:])
            try require(!context.isError && context.text.contains("# context"), context.text)

            // The boot script's comment is an expression to yq: evaluated, it would share a Mac folder
            // and the build would refuse to start the VM.
            var specText = #"""
            {
              "group":"hanalima-e2e-mcp",
              "defaults":{"template":"alpine","cpus":1,"memoryGiB":1,"diskGiB":10},
              "verifyOutside":"example.com",
              "networks":[{"ref":"e2e-mcp","mode":"guestOnly","cidr":"10.29.0.0/24","router":"hanalima-e2e-mgw",
                           "dhcpStart":"10.29.0.100","dhcpEnd":"10.29.0.199",
                           "dnsAliases":[{"name":"api.e2e-mcp.test","vm":"hanalima-e2e-mc2"}]},
                          {"ref":"e2e-mcl2","mode":"guestOnlyL2"}],
              "vms":[
                {"ref":"hanalima-e2e-mgw","nics":[{"network":"e2e-mcp","ip":"10.29.0.1"}],"gateway":{"allow":["*"]}},
                {"ref":"hanalima-e2e-mc1","usernet":false,"bootstrapUsernet":true,"nics":[{"network":"e2e-mcp"}],"portForwards":[{"guestPort":8000,"hostPort":38471}],
                 "bootScript":"#!/bin/sh\n# \\\\((.mounts = [{\"location\":\"/private/tmp\"}]) | \"x\")\ncat /proc/sys/kernel/random/boot_id >> /var/tmp/hanalima-e2e-boot\n"},
                {"ref":"hanalima-e2e-mc2","usernet":false,"bootstrapUsernet":true,"nics":[{"network":"e2e-mcp"},{"network":"e2e-mcl2"}],"provision":["swap"]}
              ]
            }
            """#
            if #available(macOS 27, *) {
                // A fault disk from the first boot on, set up the way help faults says.
                specText = specText.replacingOccurrences(of: #"hanalima-e2e-boot\n"},"#, with: #"""
                hanalima-e2e-boot\nD=$(ls /dev/disk/by-id/virtio-hlfault-*)\n[ -e /var/lib/hlfault ] || { apk add e2fsprogs && mkfs.ext4 -q $D && touch /var/lib/hlfault && sync; }\nmkdir -p /mnt/fault; mount $D /mnt/fault\ncat /proc/sys/kernel/random/boot_id >> /mnt/fault/boots\n",
                 "faultDiskGiB":1},
                """#)
            }
            func plan(_ text: String) throws -> String {
                let spec = try JSONSerialization.jsonObject(with: Data(text.utf8))
                return try client.call("plan", arguments: ["spec": spec]).text
            }
            let blocked = try plan(specText.replacingOccurrences(of: #","bootstrapUsernet":true"#, with: ""))
            try require(blocked.split(separator: "\n").first?.contains("\tblocked") == true
                        && blocked.split(separator: "\n").contains { $0.hasPrefix("problem\t") && $0.contains("bootstrapUsernet") }, blocked)
            let ready = try plan(specText)
            let header = ready.split(separator: "\n").first?.split(separator: "\t") ?? []
            try require(header.count >= 2 && header[0].hasPrefix("plan ") && header[1] == "ready", ready)
            try require(ready.contains(" bootScript=") && !ready.contains("hanalima-e2e-boot"), ready)  // its size, never its text
            let planID = String(header[0].dropFirst("plan ".count))
            let applied = try client.call("apply", arguments: ["plan": planID, "key": UUID().uuidString])
            let built = try client.wait(applied.text, seconds: 20 * 60)
            try require(try jobHeader(built).state == .succeeded, built)
            try require(built.split(separator: "\n").contains { $0.hasPrefix("note\t") && $0.contains("verified 9 of 9")
                && $0.contains("guestOnlyL2 NICs checked by a frame on the switch only") }, built)  // succeeded: no silent L2 NIC (its row would make it partial)

            // The VM's own script ran as root once at each of its boots (the bootstrap, then isolated).
            let booted = try client.call("exec", arguments: [
                "key": UUID().uuidString, "targets": [names[1]], "wait": 60, "script": "f=/var/tmp/hanalima-e2e-boot; echo runs=$(wc -l < $f) boots=$(sort -u $f | wc -l) owner=$(stat -c %U $f)",
            ]).text
            print("bootScript: \(booted.split(separator: "\n").last ?? "")")
            func count(_ name: String) -> Int {
                booted.split(whereSeparator: { " \n".contains($0) }).first { $0.hasPrefix(name + "=") }.flatMap { Int($0.dropFirst(name.count + 1)) } ?? 0
            }
            try require(try jobHeader(booted).state == .succeeded && count("boots") >= 2 && count("runs") == count("boots")
                        && booted.contains("owner=root"), booted)

            if #available(macOS 27, *) {
                try require(ready.contains(" faultDisk=1GiB"), ready)
                let detail = try client.call("job", arguments: ["id": try jobHeader(built).id, "detail": true]).text
                try require(detail.contains("fault disk /dev/disk/by-id/virtio-hlfault-"), detail)
                // What the bootstrap boot wrote is still there after NIC 0 was removed.
                let disk = try client.call("exec", arguments: ["key": UUID().uuidString, "targets": [names[1]], "wait": 60,
                    "script": "grep -q ' /mnt/fault ext4 ' /proc/mounts && echo mounted; echo diskboots=$(sudo sort -u /mnt/fault/boots | wc -l)"]).text
                let boots = disk.split(whereSeparator: { " \n".contains($0) }).first { $0.hasPrefix("diskboots=") }.flatMap { Int($0.dropFirst(10)) } ?? 0
                print("fault disk: boots=\(boots)")
                // Every boot, the first included: it was there before the VM's first start.
                try require(disk.contains("mounted") && boots == count("boots"), disk)
            }

            // A capture: started, seen in observation, stopped by its id; never a path or a file
            // name. Approvals are automatic in this test, so who must approve isn't shown here.
            let capturing = try client.call("capture", arguments: ["key": UUID().uuidString, "action": "start", "network": "e2e-mcp", "wait": 30]).text
            try require(try jobHeader(capturing).state == .succeeded && capturing.contains("state=recording"), capturing)
            let captureID = try require(capturing.split(whereSeparator: { " \t\n".contains($0) }).first { $0.hasPrefix("id=") }?.dropFirst(3), capturing)
            _ = try client.call("exec", arguments: ["key": UUID().uuidString, "targets": [names[1]], "wait": 60, "script": "ping -c 2 -W 2 10.29.0.1"])
            let captureRows = try client.call("inspect", arguments: ["topics": ["observation"], "ids": ["e2e-mcp"]]).text
            try require(captureRows.split(separator: "\n").contains { $0.hasPrefix("capture\te2e-mcp\t\(captureID)\trecording\t") }, captureRows)
            // `call` throws what a tool refuses.
            func refusal(_ tool: String, _ arguments: [String: Any]) -> String {
                do { return "not refused: " + (try client.call(tool, arguments: arguments).text) } catch { return "\(error)" }
            }
            let twice = refusal("capture", ["key": UUID().uuidString, "action": "start", "network": "e2e-mcp"])
            try require(twice.contains("capture: a capture is already running"), twice)
            let captured = try client.call("capture", arguments: ["key": UUID().uuidString, "action": "stop", "network": "e2e-mcp",
                                                                  "capture": String(captureID), "wait": 30]).text
            try require(try jobHeader(captured).state == .succeeded && !captured.contains("state=recording"), captured)
            let frames = captured.split(whereSeparator: { " \t\n".contains($0) }).first { $0.hasPrefix("frames=") }.flatMap { Int($0.dropFirst(7)) } ?? 0
            try require(frames >= 4, captured)
            for text in [capturing, captureRows, captured] { try require(!text.contains(".pcap") && !text.contains("/Users/"), text) }

            // USB: the topic answers and the tool refuses in a build that can't pass devices; a
            // build that can needs real hardware, which this test doesn't have.
            let usb = try client.call("inspect", arguments: ["topics": ["usb"]])
            try require(!usb.isError && usb.text.hasPrefix("# usb"), usb.text)
            let routed = refusal("usb", ["key": UUID().uuidString, "action": "clear_default", "revision": "no-such"])
            try require(routed.contains("usb: "), routed)

            let wireless = try client.call("inspect", arguments: ["topics": ["wireless"]])
            try require(!wireless.isError && wireless.text.hasPrefix("# wireless "), wireless.text)

            // The range and the alias: the clients lease from .100–.199, and netd answers the alias
            // with mc2's lease (asked directly: Alpine with NIC 0 would use usernet's DNS).
            let detail = try client.call("inspect", arguments: ["topics": ["networks"], "ids": ["e2e-mcp"]]).text.split(separator: "\n")
            let server = try require(detail.first { $0.hasPrefix("dhcp_server\t") }?.split(separator: "\t").last, detail.joined(separator: "\n"))
            let leased = detail.filter { $0.hasPrefix("vm\t") && !$0.contains(names[0]) }.compactMap { $0.split(separator: "\t").last }
            try require(leased.count == 2 && leased.allSatisfy { ip in Int(ip.split(separator: ".").last ?? "").map { (100...199).contains($0) } == true },
                        detail.joined(separator: "\n"))
            let aliasRow = try require(detail.first { $0.hasPrefix("dns_alias\tapi.e2e-mcp.test\t") }, detail.joined(separator: "\n"))
            let aliasIP = String(aliasRow.split(separator: "\t").last ?? "")
            try require(detail.contains { $0 == "vm\t\(names[2])\t\(aliasIP)" }, detail.joined(separator: "\n"))
            let looked = try client.call("exec", arguments: [
                "key": UUID().uuidString, "targets": [names[1]], "wait": 60,
                "script": "nslookup api.e2e-mcp.test \(server)",
            ]).text
            try require(looked.contains("Address: \(aliasIP)") || looked.contains("Address 1: \(aliasIP)"), looked)

            let executed = try client.call("exec", arguments: [
                "key": UUID().uuidString, "targets": [names[1]],
                "script": "cat /etc/alpine-release; ip route show default", "wait": 60,
            ])
            try require(try jobHeader(executed.text).state == .succeeded, executed.text)
            try require(executed.text.contains("via 10.29.0.1"), executed.text)

            // The declared forward: a listener in mc1 (no NIC 0, so over vsock) answers at the Mac's 127.0.0.1:38471.
            let listening = try client.call("exec", arguments: [
                "key": UUID().uuidString, "targets": [names[1]], "wait": 60,
                "script": #"setsid sh -c 'while true; do printf "HTTP/1.0 200 OK\r\n\r\nhanalima-e2e-port\n" | nc -l -p 8000 >/dev/null 2>&1; done' </dev/null >/dev/null 2>&1 &"#,
            ]).text
            try require(try jobHeader(listening).state == .succeeded, listening)
            var answered = ""
            for _ in 0..<30 where !answered.contains("hanalima-e2e-port") {
                answered = try run(URL(filePath: "/usr/bin/curl"), ["-s", "--max-time", "2", "http://127.0.0.1:38471/"], timeout: 5).text
                if !answered.contains("hanalima-e2e-port") { Thread.sleep(forTimeInterval: 1) }
            }
            try require(answered.contains("hanalima-e2e-port"), "no answer at 127.0.0.1:38471: \(answered)")

            // The declared example ran: mc2 has its swap file on.
            let swapped = try client.call("exec", arguments: [
                "key": UUID().uuidString, "targets": [names[2]], "script": "grep -c /swapfile /proc/swaps", "wait": 60,
            ]).text
            try require(try jobHeader(swapped).state == .succeeded && swapped.split(separator: "\n").contains("| 1"), swapped)

            // Planning the same declaration again reuses what was made; a changed one is refused.
            let again = try plan(specText)
            try require(again.split(separator: "\n").first?.contains("\tready") == true
                        && names.allSatisfy { name in again.split(separator: "\n").contains { $0.hasPrefix("unchanged\t\(name)\t") } }, again)
            let changed = try plan(specText.replacingOccurrences(of: #""cpus":1"#, with: #""cpus":2"#))
            try require(changed.split(separator: "\n").contains { $0.hasPrefix("problem\tCONFLICT") && $0.contains("different declaration") }, changed)

            // The last start's logs of a VM MCP made: no approval, the text in the answer.
            let logs = try client.call("vm", arguments: ["key": UUID().uuidString, "action": "boot_logs", "targets": [names[1]], "wait": 30]).text
            try require(try jobHeader(logs).state == .succeeded && logs.contains("# boot_logs")
                        && logs.contains("== ha.stderr.log (modified ") && logs.contains("requirement "), logs)

            // Reading the map, the checks and the network's observation (read only; nothing is run).
            let mapped = try client.call("inspect", arguments: ["topics": ["map"], "ids": names]).text.split(separator: "\n")
            try require(mapped.contains { $0.hasPrefix("e2e-mcp\tguestOnly\t10.29.0.0/24\t") && $0.hasSuffix("\t10.29.0.1\thanalima-e2e-mgw\tfalse") }
                        && mapped.contains { $0.hasPrefix("\(names[1])\ttrue\te2e-mcp\t1\t10.29.0.") }, mapped.joined(separator: "\n"))
            let checked = try client.call("inspect", arguments: ["topics": ["checks"], "ids": [names[1]]]).text
            try require(checked.contains("\(names[1])\t-\t-\t-\t-\tnotChecked"), checked)
            let observed = try client.call("inspect", arguments: ["topics": ["observation"], "ids": ["e2e-mcp"]]).text.split(separator: "\n")
            try require(observed.contains { $0.hasPrefix("e2e-mcp\tfresh\t") && $0.hasSuffix("\t0") }
                        && names.allSatisfy { name in observed.contains { $0.hasPrefix("port\te2e-mcp\t\(name)\t") && $0.contains("\ttrue\t") } },
                        observed.joined(separator: "\n"))
            // The map's checks run by MCP (its VMs: no approval); the results are the ones inspect reads.
            let ran = try client.call("vm", arguments: ["key": UUID().uuidString, "action": "check",
                                                        "targets": [names[1], names[2]], "wait": 120]).text
            try require(try jobHeader(ran).state == .succeeded && ran.contains(" reached"), ran)
            let rechecked = try client.call("inspect", arguments: ["topics": ["checks"], "ids": [names[1]]]).text
            try require(!rechecked.contains("notChecked") && rechecked.contains("\treached"), rechecked)
            // One guest file fetched into the folder (picked by the person, here the test's); a folder is refused.
            try files.createDirectory(at: home.appending(path: "fetched"), withIntermediateDirectories: true)
            let fetched = try client.call("vm", arguments: ["key": UUID().uuidString, "action": "fetch_file",
                                                            "targets": [names[1]], "path": "/etc/alpine-release", "wait": 60]).text
            try require(try jobHeader(fetched).state == .succeeded && !fetched.contains(home.path), fetched)
            let release = try String(contentsOf: home.appending(path: "fetched/alpine-release"), encoding: .utf8)
            try require(release.first?.isNumber == true, release)
            let folder = try client.call("vm", arguments: ["key": UUID().uuidString, "action": "fetch_file",
                                                           "targets": [names[1]], "path": "/etc/apk", "wait": 60]).text
            try require(try jobHeader(folder).state == .failed
                        && !files.fileExists(atPath: home.appending(path: "fetched/apk").path), folder)
            // A second build attaches a new client to the network the first made (MCP's: no approval),
            // by DHCP, and checks it routes through the existing router.
            let joinSpec = #"""
            {"group":"hanalima-e2e-mcp","defaults":{"template":"alpine","cpus":1,"memoryGiB":1,"diskGiB":10},
             "verifyOutside":"example.com","networks":[{"ref":"lab","existing":"e2e-mcp"}],
             "vms":[{"ref":"hanalima-e2e-mc3","usernet":false,"bootstrapUsernet":true,"nics":[{"network":"lab"}]}]}
            """#
            let joinPlan = try plan(joinSpec)
            try require(joinPlan.split(separator: "\n").first?.contains("\tready") == true
                        && joinPlan.contains("existing\te2e-mcp") && joinPlan.contains("approval\tNIC 0 on "), joinPlan)
            let joinID = String((joinPlan.split(separator: "\n").first?.split(separator: "\t").first ?? "").dropFirst("plan ".count))
            let joinApplied = try client.call("apply", arguments: ["plan": joinID, "key": UUID().uuidString])
            let joined = try client.wait(joinApplied.text, seconds: 15 * 60)
            try require(try jobHeader(joined).state == .succeeded
                        && joined.contains("attached to 1 existing") && joined.contains("verified 3 of 3"), joined)

            let stopped = try client.call("vm", arguments: [
                "key": UUID().uuidString, "action": "stop", "group": "hanalima-e2e-mcp", "wait": 120,
            ])
            try require(try jobHeader(stopped.text).state == .succeeded, stopped.text)

            // A copy of a VM MCP made is MCP's: no approval, stopped, in the group; the same key returns the same job.
            let copyArguments: [String: Any] = ["key": "e2e-copy-" + UUID().uuidString, "action": "copy",
                                                "targets": [names[0]], "newName": copyName, "wait": 120]
            let copied = try client.call("vm", arguments: copyArguments).text
            try require(try jobHeader(copied).state == .succeeded, copied)
            let resent = try client.call("vm", arguments: copyArguments).text
            try require(try jobHeader(resent).id == jobHeader(copied).id, resent)
            let copyRow = try client.call("inspect", arguments: ["topics": ["vms"], "ids": [copyName]]).text
            try require(copyRow.contains("state\tstopped") && copyRow.contains("group\thanalima-e2e-mcp")
                        && copyRow.contains("parent\t\(names[0])"), copyRow)

            if #available(macOS 27, *) {
                // Faults on the copy: a disk, a sector that can't be read, then a power cut that a
                // workload sent after the start sets off (docs/27 chapter 14).
                func fault(_ action: String, _ more: [String: Any] = [:]) throws -> String {
                    try client.call("fault", arguments: ["key": UUID().uuidString, "vm": copyName, "action": action].merging(more) { $1 }).text
                }
                func inCopy(_ script: String) throws -> String {
                    try client.call("exec", arguments: ["key": UUID().uuidString, "targets": [copyName], "wait": 60, "timeoutSeconds": 50, "script": script]).text
                }
                func startCopy() throws {
                    let started = try client.call("vm", arguments: ["key": UUID().uuidString, "action": "start", "targets": [copyName], "wait": 120]).text
                    try require(try jobHeader(client.wait(started, seconds: 180)).state == .succeeded, started)
                }
                let added = try fault("create", ["sizeGiB": 1, "wait": 30])
                try require(try jobHeader(added).state == .succeeded, added)
                try startCopy()
                let bad = try fault("start", ["wait": 30, "steps": [["addBadSectors": ["kind": "unreadable", "ranges": [["start": 2048, "count": 8]]]]]])
                try require(try jobHeader(bad).state == .succeeded && bad.contains("finished (step 1/1)"), bad)
                let read = try inCopy("D=$(ls /dev/disk/by-id/virtio-hlfault-*); sudo dd if=$D of=/dev/null bs=4096 skip=256 count=1 2>&1 | tail -1; sudo dd if=$D of=/dev/null bs=4096 count=1 && echo others-read")
                try require(read.contains("I/O error") && read.contains("others-read"), read)
                let removed = try fault("clear_sectors", ["wait": 30])
                try require(try jobHeader(removed).state == .succeeded && removed.contains("removed 1 entries"), removed)
                let armed = try fault("start", ["steps": [["kind": "powerCut", "afterFlushes": 2]]])
                try require(try jobHeader(armed).state == .running && armed.contains("accepted: scenario "), armed)
                // The cut ends the exec; how it fails doesn't matter here.
                _ = try? inCopy("D=$(ls /dev/disk/by-id/virtio-hlfault-*); for i in 1 2 3 4 5 6; do sudo dd if=/dev/urandom of=$D bs=4096 seek=$i count=1 conv=fsync; sleep 1; done")
                let cut = try client.wait(armed, seconds: 90)
                let cutDetail = try client.call("job", arguments: ["id": try jobHeader(cut).id, "detail": true]).text
                try require(try jobHeader(cut).state == .succeeded && cutDetail.contains("powerCut (step 1/1)"), cutDetail)
                let events = try client.call("inspect", arguments: ["topics": ["faults"], "ids": [copyName]]).text
                try require(events.contains("\(copyName)\tstopped\t1\t") && events.contains("result=powerCut"), events)
                try startCopy()
            }

            let deleted = try client.call("delete", arguments: [
                "key": UUID().uuidString, "vms": made, "networks": madeNetworks,
            ])
            let finished = try client.wait(deleted.text, seconds: 120)
            try require(try jobHeader(finished).state == .succeeded, finished)
            try require(try Set(existingVMs(limactl)).isDisjoint(with: made), "limactl still lists test VMs")
            try require(try Set(storedNames("networks", supportFile("networks.json"))).isDisjoint(with: madeNetworks), "Test networks remain")
            try require(try !storedNames("groups", supportFile("groups.json")).contains("hanalima-e2e-mcp"), "Test group remains")
        } catch {
            Issue.record("MCP E2E failed: \(error). App log: \(log.path)")
        }
    }
}

extension MCPEndToEndTests {
    /// From nothing to a Wi-Fi network with an access point and an isolated station, and back. About 3 minutes; needs the Internet.
    @Test(.timeLimit(.minutes(20)), .enabled(if: ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 27, minorVersion: 0, patchVersion: 0))))
    func buildsAWirelessNetwork() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let home = root.appending(path: "build/mcp-e2e"), app = root.appending(path: "build/HanaLima.app"), files = FileManager.default
        let helpers = app.appending(path: "Contents/Helpers")
        try require(try run(URL(filePath: "/usr/bin/pgrep"), ["-x", "HanaLima"]).status == 1, "quit HanaLima first")
        let limactl = try locateLima(), vms = ["hanalima-e2e-wap", "hanalima-e2e-wphone"], guest = "hanalima-e2e-wguest", air = "hanalima-e2e-wair"
        try require(try Set(existingVMs(limactl)).isDisjoint(with: vms + [guest]), "delete \(vms + [guest]) first")
        func networks() throws -> String {
            let listed = try run(helpers.appending(path: "hanalima-wireless"), ["list"], timeout: 60)
            try require(listed.status == 0, listed.text)
            return listed.text
        }
        var isBuilding = false, hasGuest = false
        try require(try !networks().contains(air), "delete \(air) first")
        try? files.removeItem(at: home)
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        files.createFile(atPath: home.appending(path: "app.log").path, contents: nil)
        let log = try FileHandle(forWritingTo: home.appending(path: "app.log"))
        let process = Process()
        process.executableURL = app.appending(path: "Contents/MacOS/HanaLima")
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["HANALIMA_MCP_HOME": home.path, "HANALIMA_MCP_ACCEPT": "1", "HANALIMA_MCP_AUTO_APPROVE": "1", "HANALIMA_MCP_LAUNCH": "1"]) { _, new in new }
        process.standardOutput = log
        process.standardError = log
        try process.run()
        defer {
            stop(process)
            if hasGuest { _ = try? run(limactl, ["delete", "--force", guest], timeout: 60) }
            if isBuilding {
                for vm in vms { _ = try? run(limactl, ["delete", "--force", vm], timeout: 60) }
                _ = try? run(helpers.appending(path: "hanalima-wireless"), ["delete", air], timeout: 60)
            }
        }
        let deadline = ContinuousClock.now + .seconds(30)
        while !files.fileExists(atPath: home.appending(path: "agent.sock").path), ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.1) }
        let client = Client(helper: helpers.appending(path: "hanalima-mcp"), home: home, log: log)

        let passphrase = "e2e-made-up-phrase"
        let spec: [String: Any] = ["group": air, "defaults": ["template": "ubuntu-26.04", "cpus": 2, "memoryGiB": 2, "diskGiB": 10],
            "wireless": [["ref": air, "ssid": "E2E.Lab", "passphrase": passphrase]],
            "vms": [["ref": vms[1], "usernet": false, "bootstrapUsernet": true, "wifi": ["network": air, "role": "station", "bands": "5", "maxStandard": "n"]],
                    ["ref": vms[0], "wifi": ["network": air, "role": "ap", "band24": "off"]]]]
        let plan = try client.call("plan", arguments: ["spec": spec]).text
        try require(plan.contains("\tready") && plan.contains("approval\tNIC 0 on ") && !plan.contains(passphrase), plan)
        let id = String(plan.dropFirst("plan ".count).prefix { $0 != "\t" })
        let applied = try client.call("apply", arguments: ["plan": id, "key": UUID().uuidString]).text
        isBuilding = true  // its plan found the names free
        let built = try client.wait(applied, seconds: 15 * 60)
        try require(try jobHeader(built).state == .succeeded && built.contains("verified 3 of 3"), built)
        print(built)

        // What was declared is on the air: 5 GHz, and no newer than 802.11n for the station.
        let state = try client.call("inspect", arguments: ["topics": ["wireless"], "ids": [air]]).text
        try require(state.contains("\(vms[1])\tup\tconnected\t\(vms[0])\t5180\t802.11n\t"), state)
        try require(try client.call("inspect", arguments: ["topics": ["wireless"]]).text.contains("\tmcp\t50\t\(vms[0]),\(vms[1])"), "madeBy")
        // Nothing but the radio, once built.
        let seen = try client.call("exec", arguments: ["key": UUID().uuidString, "targets": [vms[1]], "wait": 60,
            "script": "ip -4 -br address show scope global; ping -c 1 -W 1 192.168.5.2 >/dev/null 2>&1 || echo no-nic0"]).text
        try require(seen.contains("wlan0") && seen.contains("10.77.0.1") && !seen.contains("eth0") && seen.contains("no-nic0"), seen)
        let again = try client.call("plan", arguments: ["spec": spec]).text
        try require(again.contains("\tready") && again.contains("unchanged\t\(air)\t") && vms.allSatisfy { again.contains("unchanged\t\($0)\t") }, again)
        let reused = try client.wait(client.call("apply", arguments: ["plan": String(again.dropFirst("plan ".count).prefix { $0 != "\t" }), "key": UUID().uuidString]).text, seconds: 180)
        try require(try jobHeader(reused).state == .succeeded && reused.contains("verified 3 of 3"), reused)
        // A VM that joins between the plan and apply stops the build.
        let stale = try client.call("plan", arguments: ["spec": spec]).text
        try require(try run(limactl, ["create", "--tty=false", "--name", guest, "--vm-type", "hanalima", "--cpus", "1", "--memory", "1", "--disk", "10", "--mount-none", "template:alpine"],
                            environment: ProcessInfo.processInfo.environment.merging(["LIMA_DRIVERS_PATH": helpers.appending(path: "HanaLimaDriver.app/Contents/MacOS").path]) { _, new in new },
                            timeout: 120).status == 0, "create \(guest)")
        hasGuest = true
        try require(try run(helpers.appending(path: "hanalima-wireless"), ["attach", air, guest], timeout: 60).status == 0, "attach \(guest)")
        // Refused by apply itself, or by the job once it has read Lima again.
        let refused = try client.request("tools/call", params: ["name": "apply", "arguments": ["plan": String(stale.dropFirst("plan ".count).prefix { $0 != "\t" }), "key": UUID().uuidString]])
        let answer = try require(refused["content"]?.arrayValue?.first?["text"]?.stringValue, "no text")
        let outcome = refused["isError"] == true ? answer : try client.wait(answer, seconds: 60)
        try require(outcome.contains("PLAN_STALE"), outcome)
        print(outcome)
        try require(try run(limactl, ["delete", "--force", guest], timeout: 60).status == 0, "delete \(guest)")
        hasGuest = false

        // The clock of a VM MCP made: it no longer fits its declaration while it is slow.
        func operate(_ arguments: [String: Any]) throws {
            let text = try client.wait(client.call("vm", arguments: arguments.merging(["key": UUID().uuidString, "targets": [vms[0]]]) { a, _ in a }).text, seconds: 180)
            try require(try jobHeader(text).state == .succeeded && !text.contains("\tskipped\t"), text)
        }
        try operate(["action": "stop"])
        try operate(["action": "set_clock", "clockDivisor": 2])
        let slowed = try client.call("plan", arguments: ["spec": spec]).text
        try require(slowed.contains("CONFLICT") && slowed.contains(vms[0]), slowed)
        try operate(["action": "set_clock", "clockDivisor": 1])
        let restored = try client.call("plan", arguments: ["spec": spec]).text
        try require(restored.contains("\tready"), restored)

        func delete(_ arguments: [String: Any]) throws -> String {
            try client.wait(client.call("delete", arguments: arguments.merging(["key": UUID().uuidString]) { a, _ in a }).text, seconds: 180)
        }
        let used = try delete(["wireless": [air]])
        try require(try jobHeader(used).state == .failed && used.contains("still used by"), used)
        let deleted = try delete(["vms": vms, "wireless": [air]])
        try require(try jobHeader(deleted).state == .succeeded, deleted)
        try require(try !networks().contains(air) && Set(existingVMs(limactl)).isDisjoint(with: vms), "left behind")
        for file in ["agent-state.json", "calls.jsonl", "app.log"] {
            let text = (try? String(contentsOf: home.appending(path: file), encoding: .utf8)) ?? ""
            try require(!text.contains(passphrase), "\(file) has the passphrase")
        }
    }

    /// Two access points on one wire, a station that walks from one to the other and back while it pings a VM on the
    /// wire, all through MCP and without a question. About 4 minutes; needs the Internet.
    @Test(.timeLimit(.minutes(20)), .enabled(if: ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 27, minorVersion: 0, patchVersion: 0))))
    func aStationWalksBetweenDeclaredAccessPoints() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let home = root.appending(path: "build/mcp-e2e"), app = root.appending(path: "build/HanaLima.app"), files = FileManager.default
        let helpers = app.appending(path: "Contents/Helpers")
        try require(try run(URL(filePath: "/usr/bin/pgrep"), ["-x", "HanaLima"]).status == 1, "quit HanaLima first")
        let limactl = try locateLima(), vms = ["hanalima-e2e-ra1", "hanalima-e2e-ra2", "hanalima-e2e-rphone", "hanalima-e2e-rpeer"], air = "hanalima-e2e-rair", wire = "e2e-rwire"
        try require(try Set(existingVMs(limactl)).isDisjoint(with: vms), "delete \(vms) first")
        func networks() throws -> String {
            let listed = try run(helpers.appending(path: "hanalima-wireless"), ["list"], timeout: 60)
            try require(listed.status == 0, listed.text)
            return listed.text
        }
        var isBuilding = false
        try require(try !networks().contains(air), "delete \(air) first")
        try? files.removeItem(at: home)
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        files.createFile(atPath: home.appending(path: "app.log").path, contents: nil)
        let log = try FileHandle(forWritingTo: home.appending(path: "app.log"))
        let process = Process()
        process.executableURL = app.appending(path: "Contents/MacOS/HanaLima")
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["HANALIMA_MCP_HOME": home.path, "HANALIMA_MCP_ACCEPT": "1", "HANALIMA_MCP_AUTO_APPROVE": "1", "HANALIMA_MCP_LAUNCH": "1"]) { _, new in new }
        process.standardOutput = log
        process.standardError = log
        try process.run()
        defer {
            // Through the app while it runs: it knows how to delete the wire.
            if isBuilding, let left = try? existingVMs(limactl).filter(vms.contains), let nets = try? storedNames("networks", supportFile("networks.json")).filter({ $0 == wire }), !left.isEmpty || !nets.isEmpty {
                let client = Client(helper: helpers.appending(path: "hanalima-mcp"), home: home, log: log)
                _ = try? client.wait(client.call("delete", arguments: ["key": UUID().uuidString, "vms": left, "networks": nets]).text, seconds: 120)
            }
            stop(process)
            if isBuilding {
                for vm in vms { _ = try? run(limactl, ["delete", "--force", vm], timeout: 60) }
                _ = try? run(helpers.appending(path: "hanalima-wireless"), ["delete", air], timeout: 60)
            }
        }
        let deadline = ContinuousClock.now + .seconds(30)
        while !files.fileExists(atPath: home.appending(path: "agent.sock").path), ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.1) }
        let client = Client(helper: helpers.appending(path: "hanalima-mcp"), home: home, log: log)

        let spec: [String: Any] = ["defaults": ["template": "ubuntu-26.04", "cpus": 2, "memoryGiB": 2, "diskGiB": 10],
            "networks": [["ref": wire, "mode": "guestOnly", "cidr": "192.168.224.0/24"]],
            "wireless": [["ref": air, "ssid": "E2E", "passphrase": "e2e-made-up-phrase", "fastRoaming": true]],
            "vms": [["ref": vms[0], "nics": [["network": wire]], "wifi": ["network": air, "role": "ap", "band5": "off", "uplink": wire]],
                    ["ref": vms[1], "nics": [["network": wire]], "wifi": ["network": air, "role": "ap", "band5": "off", "uplink": wire, "channel24": 11]],
                    ["ref": vms[2], "wifi": ["network": air, "role": "station", "scanInterval": 5]],
                    ["ref": vms[3], "template": "alpine", "cpus": 1, "memoryGiB": 1, "nics": [["network": wire, "ip": "192.168.224.10"]]]]]
        let plan = try client.call("plan", arguments: ["spec": spec]).text
        try require(plan.contains("\tready") && plan.contains("approval\tNIC 0 on "), plan)
        let applied = try client.call("apply", arguments: ["plan": String(plan.dropFirst("plan ".count).prefix { $0 != "\t" }), "key": UUID().uuidString]).text
        isBuilding = true  // its plan found the names free
        let built = try client.wait(applied, seconds: 15 * 60)
        try require(try jobHeader(built).state == .succeeded && built.contains("verified 4 of 4"), built)
        print(built)

        // It may have joined either: the second goes out of reach before the walk.
        _ = try client.wait(client.call("wireless", arguments: ["key": UUID().uuidString, "network": air, "action": "loss", "from": vms[1], "to": vms[2], "dB": 98, "wait": 15]).text, seconds: 30)
        let deadlineToJoin = ContinuousClock.now + .seconds(60)
        while try !client.call("inspect", arguments: ["topics": ["wireless"], "ids": [air]]).text.contains("\(vms[2])\tup\tconnected\t\(vms[0])\t") {
            try require(ContinuousClock.now < deadlineToJoin, "the station stays away from \(vms[0])")
            Thread.sleep(forTimeInterval: 1)
        }
        let address = "ip -4 -o address show dev wlan0 | awk '{ print $4 }'"
        func phone(_ script: String) throws -> String {
            try client.wait(client.call("exec", arguments: ["key": UUID().uuidString, "targets": [vms[2]], "wait": 60, "script": script]).text, seconds: 60)
        }
        let before = try phone("\(address); nohup ping -q -i 0.02 -w 40 -I wlan0 192.168.224.10 > /tmp/ping 2>&1 &")
        let scenario = """
            tracks:
              - between: [\(vms[0]), \(vms[2])]
                loss: [[0, 50], [4, 98], [18, 98], [22, 50], [36, 50]]
              - between: [\(vms[1]), \(vms[2])]
                loss: [[0, 98], [4, 50], [18, 50], [22, 98], [36, 98]]
            """
        let walked = try client.wait(client.call("wireless", arguments: ["key": UUID().uuidString, "network": air, "action": "run", "scenario": scenario, "wait": 60]).text, seconds: 60)
        try require(try jobHeader(walked).state == .succeeded && walked.contains("moves=2 ") && !walked.contains("_ms=-"), walked)
        let after = try phone("\(address); sleep 5; grep loss /tmp/ping")
        print(walked, after, separator: "\n")
        let own = try require(before.firstMatch(of: /192\.168\.224\.\d+\/24/), before).output
        try require(after.contains(own), "the address changed: \(before) \(after)")
        let ping = try require(after.firstMatch(of: /([\d.]+)% packet loss/).flatMap { Double($0.output.1) }, after)
        try require(ping < 5, after)

        let deleted = try client.wait(client.call("delete", arguments: ["key": UUID().uuidString, "vms": vms, "networks": [wire], "wireless": [air]]).text, seconds: 180)
        try require(try jobHeader(deleted).state == .succeeded, deleted)
        try require(try !networks().contains(air) && Set(existingVMs(limactl)).isDisjoint(with: vms), "left behind")
    }

    /// The losses and scenarios of a simulated Wi-Fi network, whose VMs needn't run for it. About 20 seconds.
    @Test(.timeLimit(.minutes(5)), .enabled(if: ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 27, minorVersion: 0, patchVersion: 0))))
    func changesTheLossesOfAWirelessNetwork() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let home = root.appending(path: "build/mcp-e2e"), app = root.appending(path: "build/HanaLima.app"), files = FileManager.default
        try require(try run(URL(filePath: "/usr/bin/pgrep"), ["-x", "HanaLima"]).status == 1, "quit HanaLima first")
        let limactl = try locateLima(), vms = ["hanalima-e2e-ma", "hanalima-e2e-mb"], air = "hanalima-e2e-air"
        let helpers = app.appending(path: "Contents/Helpers")
        let lima = ProcessInfo.processInfo.environment.merging(["LIMA_DRIVERS_PATH": helpers.appending(path: "HanaLimaDriver.app/Contents/MacOS").path]) { _, new in new }
        var made: [String] = [], hasAir = false
        @discardableResult func wireless(_ arguments: String...) throws -> String {
            let result = try run(helpers.appending(path: "hanalima-wireless"), arguments, timeout: 60)
            try require(result.status == 0, "\(arguments): \(result.text)")
            return result.text
        }
        defer {
            for vm in made { _ = try? run(limactl, ["delete", "--force", vm], environment: lima, timeout: 60) }
            if hasAir { _ = try? wireless("delete", air) }
        }
        try require(try Set(existingVMs(limactl)).isDisjoint(with: vms), "delete \(vms) first")
        for vm in vms {
            made.append(vm)
            let created = try run(limactl, ["create", "--tty=false", "--name", vm, "--vm-type", "hanalima", "--cpus", "1", "--memory", "1", "--disk", "10", "--mount-none", "template:alpine"],
                               environment: lima, timeout: 120)
            try require(created.status == 0, created.text)
        }
        try wireless("create", air)
        hasAir = true
        for vm in vms { try wireless("attach", air, vm) }

        try? files.removeItem(at: home)
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        files.createFile(atPath: home.appending(path: "app.log").path, contents: nil)
        let log = try FileHandle(forWritingTo: home.appending(path: "app.log"))
        let process = Process()
        process.executableURL = app.appending(path: "Contents/MacOS/HanaLima")
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["HANALIMA_MCP_HOME": home.path, "HANALIMA_MCP_ACCEPT": "1", "HANALIMA_MCP_AUTO_APPROVE": "1", "HANALIMA_MCP_LAUNCH": "1"]) { _, new in new }
        process.standardOutput = log
        process.standardError = log
        try process.run()
        defer { stop(process) }
        let deadline = ContinuousClock.now + .seconds(30)
        while !files.fileExists(atPath: home.appending(path: "agent.sock").path), ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.1) }
        let client = Client(helper: helpers.appending(path: "hanalima-mcp"), home: home, log: log)

        func change(_ arguments: [String: Any]) throws -> String {
            try client.call("wireless", arguments: arguments.merging(["key": UUID().uuidString, "network": air]) { a, _ in a }).text
        }
        func refusal(_ arguments: [String: Any]) -> String { do { return "accepted: " + (try change(arguments)) } catch { return "\(error)" } }
        func links() throws -> String { try client.call("inspect", arguments: ["topics": ["wireless"], "ids": [air], "query": "links"]).text }
        func scenario(_ seconds: Int) -> [String: Any] { ["action": "run", "scenario": "tracks:\n  - between: [\(vms[0]), \(vms[1])]\n    loss: [[0, 90], [\(seconds), 90]]"] }

        // A loss one way, both ways, and back to the default.
        try require(try jobHeader(client.wait(change(["action": "loss", "from": vms[0], "to": vms[1], "dB": 85.5]), seconds: 20)).state == .succeeded, "loss")
        try require(try jobHeader(client.wait(change(["action": "loss", "from": vms[1], "to": vms[0], "dB": NSNull(), "oneWay": true]), seconds: 20)).state == .succeeded, "default")
        var rows = try links()
        try require(rows.contains("\(vms[0])\t\(vms[1])\t85.5\tno\t") && rows.contains("\(vms[1])\t\(vms[0])\t50\tyes\t"), rows)
        for wrong in [["action": "loss", "from": vms[0], "to": "nobody", "dB": 1], ["action": "loss", "from": vms[0], "to": vms[1], "dB": 201], ["action": "stop", "run": UUID().uuidString]] as [[String: Any]] {
            try require(!refusal(wrong).hasPrefix("accepted"), "\(wrong)")
        }

        // A scenario: the call returns while it runs, and the job ends with it.
        let started = try change(scenario(6))
        try require(try jobHeader(started).state == .running && started.contains("note\taccepted: run "), started)
        rows = try links()
        try require(rows.contains("\t90\tscenario\t"), rows)
        try require(refusal(["action": "loss", "from": vms[0], "to": vms[1], "dB": 60]).contains("a scenario is running"), "a loss during a scenario")
        try require(refusal(scenario(5)).contains("a scenario is running"), "a second scenario")
        let ended = try client.wait(started, seconds: 30)
        try require(try jobHeader(ended).state == .succeeded && ended.contains("completed after 6 s; moves=0"), ended)
        rows = try links()
        try require(rows.contains("\(vms[0])\t\(vms[1])\t85.5\tno\t"), rows)

        // Ended early: by stop, and by cancelling its job.
        for byCancel in [false, true] {
            let long = try change(scenario(300)), id = try jobHeader(long).id
            if byCancel {
                _ = try client.call("job", arguments: ["id": id, "action": "cancel"])
            } else {
                let run = try require(long.firstMatch(of: /run ([0-9a-f-]{36})/).map { String($0.1) }, long)
                try require(try jobHeader(client.wait(change(["action": "stop", "run": run]), seconds: 20)).state == .succeeded, "stop")
            }
            let over = try client.wait(long, seconds: 20)
            try require(try jobHeader(over).state == (byCancel ? .cancelled : .failed) && over.contains("stopped after "), over)
            try require(try links().contains("scenario\tnone running"), "still running")
        }
    }
}

private struct E2EFailure: Error, CustomStringConvertible {
    let description: String
}

private func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw E2EFailure(description: message) }
}

private func require<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else { throw E2EFailure(description: message) }
    return value
}

private struct Client {
    let helper: URL
    let home: URL
    let log: FileHandle

    func request(_ method: String, params: [String: Any] = [:], timeout: TimeInterval = 140) throws -> JSONValue {
        var input = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        input.append(0x0A)
        let result = try run(helper, [], input: input, environment: ProcessInfo.processInfo.environment.merging([
            "HANALIMA_MCP_HOME": home.path, "HANALIMA_MCP_NO_LAUNCH": "1",
        ]) { _, new in new }, diagnostics: log, timeout: timeout)
        try require(result.status == 0, "Helper exited \(result.status): \(result.text)")
        let lines = result.text.split(separator: "\n")
        try require(lines.count == 1, "Expected one JSON-RPC reply: \(result.text)")
        let reply = try JSONValue.parse(String(lines[0]))
        try require(reply["id"] == 1 && reply["error"] == nil && reply["result"] != nil, "Invalid JSON-RPC reply: \(result.text)")
        return reply["result"]!
    }

    func call(_ tool: String, arguments: [String: Any], timeout: TimeInterval = 140) throws -> (text: String, isError: Bool) {
        let result = try request("tools/call", params: ["name": tool, "arguments": arguments], timeout: timeout)
        guard let text = result["content"]?.arrayValue?.first?["text"]?.stringValue,
              let isError = result["isError"]?.boolValue else {
            throw E2EFailure(description: "Malformed tools/call result: \(result)")
        }
        try require(!isError, "\(tool): \(text)")
        return (text, isError)
    }

    func wait(_ initial: String, seconds: Int) throws -> String {
        let deadline = ContinuousClock.now + .seconds(seconds)
        var text = initial
        let id = try jobHeader(text).id
        while try !jobHeader(text).state.isFinished {
            let remaining = (deadline - ContinuousClock.now).components.seconds
            try require(remaining > 0, "Timed out waiting for \(id): \(text)")
            text = try call("job", arguments: ["id": id, "action": "wait", "waitSeconds": min(120, remaining)],
                            timeout: TimeInterval(min(120, remaining)) + 5).text
        }
        return text
    }
}

private func jobHeader(_ text: String) throws -> (id: String, state: JobState) {
    let columns = text.split(separator: "\n").first?.split(separator: "\t") ?? []
    guard columns.count >= 4, columns[0].hasPrefix("job "), let state = JobState(rawValue: String(columns[1])) else {
        throw E2EFailure(description: "Malformed job header: \(text)")
    }
    return (String(columns[0].dropFirst(4)), state)
}

private func supportFile(_ name: String) -> URL {
    FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/HanaLima/\(name)")
}

private func storedNames(_ key: String, _ url: URL) throws -> [String] {
    guard FileManager.default.fileExists(atPath: url.path) else { return [] }
    let value = try JSONValue.parse(String(contentsOf: url, encoding: .utf8))
    guard let rows = value[key]?.arrayValue else { throw E2EFailure(description: "Missing \(key) array in \(url.path)") }
    return try rows.map { row in
        guard let name = row["name"]?.stringValue else { throw E2EFailure(description: "Missing name in \(url.path)") }
        return name
    }
}

private func locateLima() throws -> URL {
    let directories = ["/opt/homebrew/bin"] + (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy: ":")
    for directory in directories {
        let url = URL(filePath: directory).appending(path: "limactl")
        if FileManager.default.isExecutableFile(atPath: url.path) { return url }
    }
    throw E2EFailure(description: "limactl is missing from /opt/homebrew/bin and PATH")
}

private func existingVMs(_ limactl: URL) throws -> [String] {
    let result = try run(limactl, ["list", "-q"])
    try require(result.status == 0, "limactl list failed: \(result.text)")
    return result.text.split(whereSeparator: \.isWhitespace).map(String.init)
}

private func stop(_ process: Process) {
    if process.isRunning { process.terminate() }
    let deadline = ContinuousClock.now + .seconds(10)
    while process.isRunning, ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.1) }
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    process.waitUntilExit()
}

private func run(_ executable: URL, _ arguments: [String], input: Data? = nil,
                 environment: [String: String] = ProcessInfo.processInfo.environment,
                 diagnostics: FileHandle? = nil, timeout: TimeInterval = 30) throws -> (status: Int32, text: String) {
    // A file avoids pipe backpressure while we poll the process with a bounded deadline.
    let output = FileManager.default.temporaryDirectory.appending(path: "hanalima-mcp-e2e-\(UUID().uuidString)")
    FileManager.default.createFile(atPath: output.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: output) }
    let handle = try FileHandle(forWritingTo: output)
    defer { try? handle.close() }
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = environment
    process.standardOutput = handle
    process.standardError = diagnostics ?? handle
    let stdin = Pipe()
    process.standardInput = stdin
    try process.run()
    defer { if process.isRunning { stop(process) } }
    if let input { try stdin.fileHandleForWriting.write(contentsOf: input) }
    try stdin.fileHandleForWriting.close()
    let deadline = ContinuousClock.now + .seconds(timeout)
    while process.isRunning, ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.05) }
    try require(!process.isRunning, "Timed out running \(executable.lastPathComponent) \(arguments)")
    process.waitUntilExit()
    return (process.terminationStatus, try String(contentsOf: output, encoding: .utf8))
}

extension MCPEndToEndTests {
    /// `vm set_clock` on an Ubuntu VM: refused while it runs, then a quarter of the Mac's speed, the
    /// year 2038, and back. The app gets a support folder of its own, so the user's networks stay out of it. About 3 minutes.
    @Test(.timeLimit(.minutes(10)))
    func changesAClock() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let home = root.appending(path: "build/mcp-e2e"), app = root.appending(path: "build/HanaLima.app"), files = FileManager.default
        try require(try run(URL(filePath: "/usr/bin/pgrep"), ["-x", "HanaLima"]).status == 1, "quit HanaLima first")
        let limactl = try locateLima(), vm = "hanalima-e2e-mclock"
        let drivers = ["LIMA_DRIVERS_PATH": app.appending(path: "Contents/Helpers/HanaLimaDriver.app/Contents/MacOS").path]
        let environment = ProcessInfo.processInfo.environment.merging(drivers) { $1 }
        try require(try !existingVMs(limactl).contains(vm), "delete \(vm) first")
        try? files.removeItem(at: home)
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        files.createFile(atPath: home.appending(path: "app.log").path, contents: nil)
        let log = try FileHandle(forWritingTo: home.appending(path: "app.log"))
        let process = Process()
        process.executableURL = app.appending(path: "Contents/MacOS/HanaLima")
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["HANALIMA_MCP_HOME": home.path, "HANALIMA_MCP_ACCEPT": "1", "HANALIMA_MCP_AUTO_APPROVE": "1", "HANALIMA_MCP_LAUNCH": "1",
             "HANALIMA_SUPPORT_DIR": home.appending(path: "support").path]) { _, new in new }
        process.standardOutput = log
        process.standardError = log
        let created = try run(limactl, ["create", "--tty=false", "--name", vm, "--vm-type", "hanalima", "--mount-none", "--cpus", "2", "--memory", "2",
                                        "--disk", "10", "template:ubuntu-lts"], environment: environment, timeout: 300)
        defer { _ = try? run(limactl, ["delete", "--force", vm], environment: environment, timeout: 60) }
        try require(created.status == 0, created.text)
        try process.run()
        defer { stop(process) }
        let deadline = ContinuousClock.now + .seconds(30)
        while !files.fileExists(atPath: home.appending(path: "agent.sock").path), ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.1) }
        let client = Client(helper: app.appending(path: "Contents/Helpers/hanalima-mcp"), home: home, log: log)
        func operate(_ action: String, _ more: [String: Any] = [:]) throws -> String {
            let text = try client.call("vm", arguments: ["key": UUID().uuidString, "action": action, "targets": [vm], "wait": 120].merging(more) { $1 }).text
            return try jobHeader(text).state == .running ? client.wait(text, seconds: 300) : text
        }
        /// "succeeded" alone also ends a job that skipped its only VM.
        func expectDone(_ text: String) throws { try require(try jobHeader(text).state == .succeeded && !text.contains("\tskipped\t"), text) }
        func detail() throws -> String { try client.call("inspect", arguments: ["topics": ["vms"], "ids": [vm]]).text }

        // The app writes a new VM's record, by which jobs find it, once its folder has been quiet for 3 s.
        let record = files.homeDirectoryForCurrentUser.appending(path: ".lima/\(vm)/hanalima-vm.json")
        let recorded = ContinuousClock.now + .seconds(20)
        while !files.fileExists(atPath: record.path), ContinuousClock.now < recorded { Thread.sleep(forTimeInterval: 0.2) }
        // Until the app knows the guest's OS, it can't be slowed.
        try require(try client.call("inspect", arguments: ["topics": ["help"], "query": "clock"]).text.contains("clockDivisor 2, 4, 5 or 10"), "help")
        let early = try operate("set_clock", ["clockDivisor": 4])
        try require(early.contains("skipped"), early)
        try expectDone(operate("start"))
        let known = ContinuousClock.now + .seconds(30)
        while try !detail().contains("os_observed\tUbuntu"), ContinuousClock.now < known { Thread.sleep(forTimeInterval: 1) }
        let running = try operate("set_clock", ["clockDivisor": 4])
        try require(running.contains("not stopped"), running)
        try expectDone(operate("stop"))
        try expectDone(operate("set_clock", ["clockDivisor": 4]))
        try require(try detail().contains("clock_divisor\t4"), "set")
        try require(try operate("set_clock", ["clockDivisor": 4]).contains("already set to clock divisor 4"), "again")
        try expectDone(operate("start"))
        // 2 s of the guest's time are 8 s of the Mac's.
        let began = ContinuousClock.now
        try expectDone(client.call("exec", arguments: ["key": UUID().uuidString, "targets": [vm], "script": "sleep 2", "wait": 60]).text)
        let took = ContinuousClock.now - began
        try require(took > .seconds(8) && took < .seconds(14), "sleep 2 took \(took)")
        try expectDone(operate("stop"))
        let past: String  // `call` throws what a tool refuses.
        do { past = "accepted: " + (try operate("set_clock", ["clockStart": "2020-01-01T00:00:00Z"])) } catch { past = "\(error)" }
        try require(past.contains("later than the Mac's date"), past)
        // The speed left out stays, and the other way round.
        try expectDone(operate("set_clock", ["clockStart": "2038-01-19T03:10:00Z"]))
        try require(try detail().contains("clock_divisor\t4") && detail().contains("clock_start\t2038-01-19T03:10:00Z"), "both")
        try expectDone(operate("set_clock", ["clockDivisor": 1]))
        try require(try !detail().contains("clock_divisor") && detail().contains("clock_start"), "the date only")
        try expectDone(operate("start"))
        let dated = try client.call("exec", arguments: ["key": UUID().uuidString, "targets": [vm], "script": "date +%Y-%m-%d", "wait": 60]).text
        try require(dated.contains("2038-01-19"), dated)
        try expectDone(operate("stop"))
        try expectDone(operate("set_clock", ["clockStart": ""]))
        try require(try !detail().contains("clock_start"), "back")
    }
}
