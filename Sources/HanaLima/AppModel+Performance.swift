import Foundation
import LimaKit

/// The readings behind a VM's performance graphs (docs/04, "性能のグラフ"): CPU and disk from
/// the Mac's side, memory from the guest. Taken only while the switch in the VM's overview is on and that
/// overview is open.
extension AppModel {
    private static let hostInterval: Duration = .seconds(2)
    /// How long to wait before asking the guest again after its script ended or couldn't start.
    private static let memoryRetry: Duration = .seconds(10)
    /// A guest that printed no reading for this long isn't answering (a stuck connection): the
    /// shell is ended and started again.
    private static let memorySilence: Duration = .seconds(15)

    @MainActor private final class MemoryRun {
        var lines = 0
        var readings = 0
        var lastReading = ContinuousClock.now
        let started = ContinuousClock.now
    }

    /// Measures `name` until the task is cancelled (its overview was closed) or the VM stops.
    func measurePerformance(_ name: String) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.measureHost(name) }
            group.addTask { await self.measureGuestMemory(name) }
        }
    }

    /// Reads the counters of the process that runs the guest. Nothing runs in the guest, so
    /// this works for any guest OS, for an isolated VM and while paused.
    private func measureHost(_ name: String) async {
        while !Task.isCancelled {
            guard let inst = instance(named: name), inst.isRunning else {
                performance[name] = nil
                return
            }
            let dir = inst.instanceDir
            let qemuPID = inst.vmType?.lowercased() == "qemu" ? inst.driverPID.map(Int32.init(clamping:)) : nil
            let known = performance[name]?.knownProcess
            // The time is taken with the counters: the main actor may be late to pick them up.
            let (reading, time) = await Task.detached {
                (VMProcess.reading(instanceDir: dir, qemuPID: qemuPID, known: known), Date())
            }.value
            guard !Task.isCancelled else { return }
            performance[name, default: PerformanceHistory()].add(reading, cpus: inst.cpus ?? 1, at: time)
            try? await Task.sleep(for: Self.hostInterval)
        }
    }

    /// Keeps one `limactl shell` open that prints the guest's memory every few seconds. Not
    /// before the VM is ready, not while paused (the guest wouldn't answer), Linux only.
    private func measureGuestMemory(_ name: String) async {
        while !Task.isCancelled {
            // The script ends by itself after some minutes: start it again at once, so the
            // graph has no gap. Anything else (the VM stopped, the connection dropped, the
            // guest has no meminfo, nothing was read) waits before the next try.
            var finished = false
            // Asking the driver takes a moment; the graphs may have been closed meanwhile,
            // and making the stream already starts the process.
            if let client, await canReadGuestMemory(name), !Task.isCancelled {
                finished = await readGuestMemory(name, client: client)
            }
            if !finished { try? await Task.sleep(for: Self.memoryRetry) }
        }
    }

    /// One run of the memory script; true when it printed all its readings and ended by itself.
    private func readGuestMemory(_ name: String, client: LimaClient) async -> Bool {
        let run = MemoryRun()
        let stream = client.runScript(in: name, script: GuestMemory.script(clockDivisor: clock(name).divisor), asRoot: false, background: true)
        let reader = Task {
            do {
                for try await line in stream {
                    // A guest that prints more than the script would is not running the script
                    // as written: stop reading it (the caller tries again later).
                    run.lines += 1
                    guard run.lines <= 2 * GuestMemory.readingsPerRun else { return false }
                    guard case .stdout(let text) = line, let reading = GuestMemory.reading(fromLine: text) else { continue }
                    performance[name, default: PerformanceHistory()].add(reading, at: Date())
                    run.readings += 1
                    run.lastReading = .now
                }
                // Ended by itself only if it also took its time: a guest that prints all its
                // readings at once must not have the shell started over and over.
                let expected = Duration.seconds(GuestMemory.interval * GuestMemory.readingsPerRun)
                return !Task.isCancelled && run.readings >= GuestMemory.readingsPerRun
                    && ContinuousClock.now - run.started >= expected / 2
            } catch {
                return false
            }
        }
        let watchdog = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if ContinuousClock.now - run.lastReading > Self.memorySilence { reader.cancel() }
            }
        }
        defer { watchdog.cancel() }
        return await withTaskCancellationHandler { await reader.value } onCancel: { reader.cancel() }
    }

    private func canReadGuestMemory(_ name: String) async -> Bool {
        guard let inst = instance(named: name), inst.isRunning, inst.isLinuxGuest,
              isReady(name), !isPaused(name), !isRenaming(name) else { return false }
        // Right after launch the app doesn't know yet whether the driver has the guest paused.
        guard inst.usesHanaLimaDriver else { return true }
        let dir = inst.instanceDir
        return await Task.detached { Self.driverPaused(instanceDir: dir) }.value == false
    }
}
