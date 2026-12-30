import Foundation
import LimaKit
import NetworkKit
import Observation
import WirelessKit

/// A long-running limactl command (create/start/stop/...) tied to one instance.
struct Operation: Sendable {
    enum Kind: String, Sendable {
        case create, start, stop, restart, delete, edit
        case snapshotCreate, snapshotApply, snapshotDelete
        case moveDisk, moveDiskBack, separateDisk
        case clone
        case install, rescue
        case runScript
        case pause, resume
        case hibernate
        case rename
        case transfer
        case export, importVM

        var label: String {
            switch self {
            case .create: String(localized: "作成")
            case .start: String(localized: "起動")
            case .stop: String(localized: "停止")
            case .restart: String(localized: "再起動")
            case .delete: String(localized: "削除")
            case .edit: String(localized: "設定変更")
            case .snapshotCreate: String(localized: "スナップショット作成")
            case .snapshotApply: String(localized: "スナップショットの復元")
            case .snapshotDelete: String(localized: "スナップショット削除")
            case .moveDisk: String(localized: "ディスクの移動")
            case .moveDiskBack: String(localized: "ディスクを内蔵に戻す処理")
            case .separateDisk: String(localized: "ディスクの独立")
            case .clone: String(localized: "複製")
            case .install: String(localized: "インストール")
            case .rescue: String(localized: "救出起動")
            case .runScript: String(localized: "スクリプトの実行")
            case .pause: String(localized: "一時停止")
            case .resume: String(localized: "再開")
            case .hibernate: String(localized: "休止")
            case .rename: String(localized: "名前の変更")
            case .transfer: String(localized: "ファイルの転送")
            case .export: String(localized: "仮想マシンの書き出し")
            case .importVM: String(localized: "仮想マシンの読み込み")
            }
        }

        /// "Starting", "Creating"… A separate string rather than label + suffix: English can't
        /// build these by appending (Japanese adds 中).
        var progressLabel: String {
            switch self {
            case .create: String(localized: "作成中")
            case .start: String(localized: "起動中")
            case .stop: String(localized: "停止中")
            case .restart: String(localized: "再起動中")
            case .delete: String(localized: "削除中")
            case .edit: String(localized: "設定変更中")
            case .snapshotCreate: String(localized: "スナップショット作成中")
            case .snapshotApply: String(localized: "スナップショットの復元中")
            case .snapshotDelete: String(localized: "スナップショット削除中")
            case .moveDisk: String(localized: "ディスクを移動中")
            case .moveDiskBack: String(localized: "ディスクを内蔵に戻しています")
            case .separateDisk: String(localized: "ディスクを独立させています")
            case .clone: String(localized: "複製中")
            case .install: String(localized: "インストール中")
            case .rescue: String(localized: "救出起動中")
            case .runScript: String(localized: "スクリプトを実行中")
            case .pause: String(localized: "一時停止しています")
            case .resume: String(localized: "再開しています")
            case .hibernate: String(localized: "休止しています")
            case .rename: String(localized: "名前を変更中")
            case .transfer: String(localized: "ファイルを転送中")
            case .export: String(localized: "書き出し中")
            case .importVM: String(localized: "読み込み中")
            }
        }
    }

    var kind: Kind
    var log: [LogEntry] = []
    let startedAt = Date.now
    var isRunning = true
    var error: String?
    /// Set while limactl is downloading an image or archive.
    var download: DownloadProgress?
    /// 0...1 for operations HanaLima measures itself (moving a disk).
    var fraction: Double?

    /// HanaLima's driver ended the start because the guest had stopped.
    var guestStopped: Bool { log.contains { $0.displayText.contains(BootTrouble.guestStopped) } }
    /// Why the boot with a slow clock failed, in the driver's words.
    var slowClockFailure: String? {
        for text in log.lazy.map(\.displayText) {
            if let range = text.range(of: SlowClock.failurePrefix) { return String(text[range.lowerBound...].prefix { !"\"\\\n".contains($0) }) }
        }
        return nil
    }
}

/// What the sidebar can select.
enum SidebarItem: Hashable {
    case instance(String)
    /// A VM group, by name (docs/12).
    case group(String)
    case disks
    case storage
    case networks
    /// The USB routes (docs/19).
    case usb

    var instanceName: String? {
        if case .instance(let name) = self { name } else { nil }
    }
}

/// An event from `limactl watch`, kept for the log tab.
struct EventRecord: Identifiable, Sendable {
    let id = UUID()
    let date: Date
    let text: String
    let isError: Bool
}

@MainActor
@Observable
final class AppModel {
    enum Availability: Equatable {
        case checking
        case ready(version: String)
        case missing
        case failed(String)
    }

    struct AlertMessage: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    private(set) var availability: Availability = .checking
    private(set) var instances: [LimaInstance] = []
    private(set) var templates: [LimaTemplate] = []
    var operations: [String: Operation] = [:]
    private(set) var events: [String: [EventRecord]] = [:]
    private(set) var disks: [LimaDisk] = []
    private(set) var networks: LimaNetworks = .defaults
    /// HanaLima's own vmnet networks (served by hanalima-netd).
    var virtualNetworks: [VirtualNetwork] = []
    /// The last change of `networks.json` begun; the next waits for it.
    @ObservationIgnored var networkChange: Task<Void, Never>?
    var networkStates: [String: LaunchAgentManager.State] = [:]
    var networkStatuses: [String: NetworkDaemonStatus] = [:]
    /// Simulated Wi-Fi networks (docs/35), and those whose definition can't be read.
    var wirelessNetworks: [WirelessNetwork] = []
    /// The scenarios being written, by network.
    var wirelessScenarioDrafts: [UUID: String] = [:]
    /// The scenarios started last from this app, by network, with their text.
    var wirelessScenarioRuns: [UUID: (scenario: UUID, yaml: String)] = [:]
    var unreadableWireless: [UUID] = []
    /// macOS's DHCP leases (written by vmnet), for showing VM addresses.
    var dhcpLeases: [DHCPLease] = []
    /// True while a `limactl disk` command runs.
    private(set) var isDiskBusy = false
    /// Space used by Lima's data and download cache (the Storage view measures it on demand).
    var storage: StorageReport?
    var isMeasuringStorage = false
    var isPruningCache = false
    /// VMs whose NIC 0 this run of the app has tried to remove (`applyPendingIsolation`).
    @ObservationIgnored var isolationTried: Set<String> = []
    /// Running instances whose boot has finished (SSH and guest agent are up). `limactl list`
    /// says Running as soon as the VM boots, so readiness comes from the watch `running` event
    /// or from `limactl start` returning.
    private(set) var readyInstances: Set<String> = [] {
        didSet { osTriedSinceReady.formIntersection(readyInstances) }
    }
    /// Listings overlap; only one newer than the last applied counts.
    @ObservationIgnored private var listingsBegun = 0
    @ObservationIgnored private var listingApplied = 0
    /// How far each running VM's boot got, by Lima's own log; read again at every refresh.
    var boots: [String: BootRecord] = [:]
    /// Running VMs whose boot died or seems stuck while Lima waits on (`BootTrouble`).
    var bootTroubles: [String: BootTrouble] = [:]
    @ObservationIgnored var stallWatches: [String: BootWatch] = [:]
    /// VMs being force-stopped by the notice's buttons: the start they end is no failure to report.
    var endingBoots: Set<String> = []
    /// Those whose boot is being checked before that, too.
    var bootEndRequests: Set<String> = []
    /// VMs an MCP build is starting, by record ID.
    var agentBuildBoots: Set<UUID> = []
    var pendingBootEnd: BootEndPrompt?
    /// The boots (by their start) whose "some checks failed" notice was closed.
    var closedBootNotices: [String: Date] = [:]
    /// Ready VMs whose OS has been read, or tried on a sure ready signal, since they became
    /// ready (docs/20). Lima's later `running` events (one per port forward) then don't try
    /// again; a VM only assumed ready at launch may still be booting, so its try doesn't count.
    var osTriedSinceReady: Set<String> = []
    /// VMs asked to be read again while a read ran (docs/20).
    var osCheckAgain: Set<String> = []
    /// VMs whose OS is being read (docs/20).
    var observingOS: Set<String> = []
    /// The last minutes of CPU, disk and memory readings of the VMs whose graphs were on
    /// screen (docs/04, "性能のグラフ"). In memory only; a stopped VM's are dropped.
    var performance: [String: PerformanceHistory] = [:]
    /// Running `hanalima` VMs the driver reports as paused (docs/11). Lima doesn't know about a
    /// pause and keeps listing them as Running, so this comes from the control socket.
    var pausedInstances: Set<String> = []
    /// Bumped by each pause or resume, so a status poll that started before one is discarded.
    var pauseEpochs: [String: Int] = [:]
    /// Stopped VMs with a hibernated state (docs/11, stage 2), from the instance folders.
    var hibernatedInstances: Set<String> = []
    /// The USB board with the real I2C parts of a VM (docs/30), by VM name.
    var usbBoards: [String: String] = [:]
    /// The USB routes (docs/19), from `usb-routes.json` (or v0.19's `usb-target.json`).
    var usbRoutes: Result<USBRoutes, USBRoutes.LoadError> = .success(USBRoutes())
    /// The routes' names for the `hanalima` VMs that have started once (a VM is named by its
    /// folder and `vz-identifier`), by VM name.
    var usbTargets: [String: USBTarget] = [:]
    /// What each running `hanalima` VM's driver last said, by VM name (the USB page and the
    /// overview poll it).
    var usbReports: [String: DriverControl.Response] = [:]
    /// Running `hanalima` VMs whose driver didn't answer the last ask.
    var usbUnreachable: [String] = []
    /// Routes that would take a device away from the VM using it, until the user confirms.
    var pendingUSBRoutes: PendingUSBRoutes?
    /// No driver where launchd's `limactl` finds it (the app isn't in an Applications folder):
    /// a `hanalima` VM can't start at login.
    var loginDriverMissing = false
    @ObservationIgnored private var hasListedOnce = false
    /// The MCP server's app side (docs/14), started by `HanaLimaApp`.
    @ObservationIgnored lazy var agentHost = AgentHost(model: self)

    /// Set when `bootstrap()` has loaded everything once (VMs, networks, templates).
    @ObservationIgnored private(set) var bootstrapFinished = false

    /// Waits until `bootstrap()` has loaded the VMs, networks and templates (or `timeout`), for
    /// callers that may run before the window has started the model (the MCP server after a
    /// launch by its helper): answering earlier would report an empty Mac.
    /// Returns whether it finished.
    func waitUntilBootstrapped(timeout: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !bootstrapFinished, availability != .missing, clock.now < deadline {
            if case .failed = availability { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return bootstrapFinished
    }
    @ObservationIgnored private var bootstrapStarted = false
    /// Snapshots per instance, loaded when the snapshot tab is shown (QEMU only).
    private(set) var snapshots: [String: [LimaSnapshot]] = [:]
    /// HanaLima's snapshots of VZ instances (see DiskSnapshot), loaded with the snapshot tab.
    var diskSnapshots: [String: [DiskSnapshot]] = [:]
    /// Instances registered to start at login (`limactl autostart`).
    private(set) var autostartInstances: Set<String> = []
    var selection: SidebarItem?
    /// Set by the menu bar to show an instance's console; InstanceDetailView switches tab and clears it.
    var consoleRequest: String?
    /// Set by the menu bar and the File menu to open the create sheet; ContentView clears it.
    var createRequested = false
    /// The VM to copy, from a menu or the toolbar; the window shows the copy sheet for it.
    var copyRequest: CopyRequest?
    /// The VM whose rename sheet is open.
    var renameRequest: RenameRequest?
    var exportRequest: ExportRequest?
    var importRequest: ImportRequest?
    /// The network map's reachability checks (docs/16 §5): the last results by VM, the run in
    /// progress, the open sheet, and the outside address of the last run.
    var mapChecks: [String: MapCheckEntry] = [:]
    var mapCheckRun: MapCheckRun?
    var mapCheckRequest: MapCheckRequest?
    var mapCheckOutside: String?
    /// Guest-only networks' counters and captures (docs/17), by network name, and the networks
    /// whose running helper is too old to report them.
    var observations: [String: ObservationSample] = [:]
    var olderHelpers: Set<String> = []
    /// Looked up again whenever the map appears: Wireshark may be installed meanwhile.
    var wiresharkExecutable = WiresharkViewer.executableURL()
    var liveViewer: WiresharkViewer?
    /// Counts saved or deleted networks, so a check running across one is thrown away.
    @ObservationIgnored var mapCheckNetworkChanges = 0
    /// The VM whose installer should open (see HostedProcess).
    var installRequest: InstallRequest?
    /// The installer run shown in the installer window, if any.
    var installSession: InstallSession?
    /// The VM to boot with HanaLima's own screen (see RescueSession).
    var rescueRequest: RescueRequest?
    /// The rescue boot shown in the rescue window, if any.
    var rescueSession: RescueSession?
    /// A script running in a guest right now, shown in a sheet (see ScriptRun).
    var scriptRun: ScriptRun?
    /// The send or fetch whose sheet is open (see AppModel+FileTransfer).
    var transferRequest: TransferRequest?
    /// `ansible-playbook` on this Mac, once probed (see AppModel+Ansible).
    var ansibleState = AnsibleState()
    /// Sessions whose VM is being stopped after the window closed: a VZVirtualMachine must stay
    /// referenced until it has stopped (it holds the disk open).
    var alert: AlertMessage?
    /// A start/restart waiting for the user to confirm a socket_vmnet + virtual network mix.
    var pendingConflictStart: ConflictPrompt?
    /// A start/restart of an instance whose NIC points at a deleted HanaLima network.
    var pendingDeletedNetworkStart: ConflictPrompt?
    /// A hibernated VM's saved state waiting for the user to confirm discarding it.
    var pendingDiscard: DiscardPrompt?
    /// A stop/restart of a disposable VM waiting for the user to confirm losing its changes.
    var pendingDisposableStop: ConflictPrompt?
    /// The fault disk of each running VM that has one (docs/27, `AppModel+FaultDisk`).
    var faultDiskStates: [String: FaultDiskRuntime] = [:]
    var pendingFaultArm: FaultArmPrompt?
    /// Counts the app's own changes to the files of power cuts, which nothing else announces.
    var faultFilesChanged = 0
    /// A scenario with a power cut or bad sectors, waiting for the user to confirm it.
    var pendingFaultScenario: FaultScenarioPrompt?
    /// Looking at the guest files of a scenario before it starts (not an operation: the checks
    /// before a file is looked at would refuse their own look). One at a time, and none while a
    /// confirmation waits, so a second VM's confirmation can't replace the first.
    var faultScenarioProbe: FaultScenarioProbe?
    /// The last fault form of each VM, kept while the app runs (the form is rebuilt each time a fault ends).
    /// Keyed by `faultArmKey`.
    var faultArmForms: [String: FaultArmForm] = [:]
    /// The scenario YAML being written for each VM, and whether its 障害の指定 shows the scenario (same keys).
    var faultScenarioDrafts: [String: String] = [:]
    var faultScenarioModes: Set<String> = []

    /// The record ID, so a rename keeps the form and a new VM of the same name starts afresh;
    /// the name for a VM without a record yet.
    func faultArmKey(_ name: String) -> String {
        metadata[name].map { $0.id.uuidString } ?? "name:" + name
    }
    var badSectorDisk: BadSectorDisk?
    var badSectorLoadError: String?
    @ObservationIgnored var faultWatchTask: Task<Void, Never>?
    @ObservationIgnored var faultPollIDs: [String: UUID] = [:]
    /// Running instances whose HanaLima network was changed or deleted since they started:
    /// instance name → network names. They keep the old setup until restarted.
    var restartNeeded: [String: Set<String>] = [:]
    /// Networks whose LaunchAgent still runs an older helper build (launchd keeps it until it
    /// exits); the file just saved may be unreadable to it, so its VMs are marked for a restart.
    var staleHelpers: Set<String> = []
    /// Disk moves in progress, so they can be cancelled.
    @ObservationIgnored var diskMoveTasks: [String: Task<Void, Never>] = [:]
    /// A rename under way (`rename`): refreshes wait for it, since halfway the VM's files are in
    /// two folders. `renameGeneration` tells a listing that began before it to throw itself away.
    @ObservationIgnored var renameTask: Task<Void, Never>?
    @ObservationIgnored var renameGeneration = 0
    /// Interrupted renames already retried in this run (`finishInterruptedRenames`).
    @ObservationIgnored var renameRecoveryTried: Set<UUID> = []
    /// VMs whose start-at-login registration is being changed (a rename waits for it).
    var autostartUpdating: Set<String> = []
    /// VMs whose deletion protection is being changed; a rename meanwhile would drop it.
    var protectionUpdating: Set<String> = []
    /// Where each instance's disk is. Kept as state (not read from the file system while
    /// drawing) so every view updates when a drive is plugged in or out.
    var diskPlacements: [String: DiskPlacement] = [:]
    /// HanaLima's record of each VM (id, parent, note), by name. See `InstanceMetadata`.
    var metadata: [String: InstanceMetadata] = [:]
    /// New ones in `metadata` that aren't in the VMs' folders yet.
    @ObservationIgnored var unwrittenMetadata: [String: InstanceMetadata.Unwritten] = [:]
    /// The order of groups and VMs in the sidebar and which groups are expanded (`groups.json`,
    /// docs/12). Membership comes from `metadata`.
    var groupLayout = VMGroupLayout()
    /// A group whose name the sidebar should open for editing (a new group); the sidebar clears it.
    var renamingGroup: String?
    /// VMs being created or copied, by the group they go into, until their record has it.
    var pendingGroups: [String: String] = [:]
    /// A group-wide start/stop/hibernate waiting for the user to confirm its plan in a sheet.
    var groupRunRequest: GroupRunRequest?
    /// Group-wide operations in progress or just finished, by lowercased group name.
    var groupRuns: [String: GroupRunState] = [:]
    /// VMs whose disk link points to another VM's moved disk (a `limactl clone` copies the link),
    /// with the VM that owns it.
    var sharedDiskOwners: [String: String] = [:]
    @ObservationIgnored var volumeObservers: [NSObjectProtocol] = []

    struct DiscardPrompt: Identifiable {
        let id = UUID()
        let name: String
        /// Boot afresh once discarded (the prompt after a failed resume).
        let thenStart: Bool
        let message: String
    }

    struct ConflictPrompt: Identifiable {
        let id = UUID()
        let name: String
        let restart: Bool
        let message: String
    }

    private(set) var client: LimaClient?
    @ObservationIgnored private var lastSSHPort: [String: Int] = [:]
    private var watchTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?

    private static let maxEventsPerInstance = 500
    private static let maxLogLines = 2000

    // MARK: - Lifecycle

    /// Called by both the main window and the menu bar item; only the first call does the work.
    /// The directory of `lima-driver-hanalima`, when build-app.sh put it in: the main executable
    /// of `Contents/Helpers/HanaLimaDriver.app` (its own bundle, for the USB entitlement, docs/19).
    static var driverDirectory: URL? {
        let dir = Bundle.main.bundleURL.appending(path: "Contents/Helpers/HanaLimaDriver.app/Contents/MacOS")
        return FileManager.default.isExecutableFile(atPath: dir.appending(path: DriverInstaller.driverName).path) ? dir : nil
    }

    /// Whether VMs can be created with HanaLima's own driver (`vmType: hanalima`).
    static var hasDriver: Bool { driverDirectory != nil }

    func bootstrap() async {
        guard !bootstrapStarted else { return }
        bootstrapStarted = true
        observeVolumes()
        DiskSnapshot.closeToOthers(limaHome: LimaNetworks.limaHome)
        loadGroupLayout()
        availability = .checking
        guard let url = LimaClient.locate() else {
            availability = .missing
            return
        }
        // limactl finds HanaLima's VM driver (Driver/, docs/09) through LIMA_DRIVERS_PATH.
        var environment = ProcessInfo.processInfo.environment
        if let helpers = Self.driverDirectory {
            environment["LIMA_DRIVERS_PATH"] = [helpers.path, environment["LIMA_DRIVERS_PATH"]].compactMap { $0 }.joined(separator: ":")
        }
        let client = LimaClient(limactlURL: url, environment: environment)
        // And for the terminal's limactl: a link in Lima's own driver directory.
        if let helpers = Self.driverDirectory {
            let bundled = helpers.appending(path: DriverInstaller.driverName)
            Task.detached(priority: .utility) {
                do {
                    if case .installed(let dest) = try DriverInstaller.installIfNeeded(bundled: bundled, limactl: url) {
                        NSLog("HanaLima: placed %@ for limactl", dest.path)
                    }
                } catch { NSLog("HanaLima: driver link for limactl failed: %@", "\(error)") }
                let missing = !DriverInstaller.isPlaced(limactl: url)
                await MainActor.run { self.loginDriverMissing = missing }
            }
        }
        do {
            let version = try await client.version()
            self.client = client
            availability = .ready(version: version)
        } catch {
            availability = .failed(error.localizedDescription)
            return
        }
        await refresh()
        if selection == nil { selection = instances.first.map { .instance($0.name) } }
        #if DEBUG
        if let item = DebugSnapshot.requestedSelection { selection = item }
        #endif
        networks = LimaNetworks.load()
        await setUpVirtualNetworks()
        await setUpWirelessNetworks()
        #if DEBUG
        // After the networks are loaded, so the conflict check sees them.
        if let name = DebugSnapshot.env["HANALIMA_SNAPSHOT_START"] { start(name) }
        if let name = DebugSnapshot.env["HANALIMA_SNAPSHOT_RESCUE"] {
            Task {
                while self.instance(named: name) == nil { try? await Task.sleep(for: .milliseconds(200)) }
                self.rescueRequest = RescueRequest(name: name)
            }
        }
        if let name = DebugSnapshot.env["HANALIMA_SNAPSHOT_INSTALL"] {
            Task {
                while self.instance(named: name) == nil || self.metadata[name] == nil { try? await Task.sleep(for: .milliseconds(200)) }
                self.installRequest = InstallRequest(name: name)
            }
        }
        // A made-up download in progress, to check the banner and the sidebar without downloading.
        if let name = DebugSnapshot.env["HANALIMA_SNAPSHOT_DOWNLOAD"] {
            var op = Operation(kind: .create)
            op.download = DownloadProgress(
                remote: URL(string: "https://cloud-images.ubuntu.com/releases/resolute/release-20260927/ubuntu-26.04-server-cloudimg-arm64.img")!,
                received: 412_000_000, total: 945_530_880, bytesPerSecond: 11_800_000)
            operations[name] = op
        }
        #endif
        await client.terminateOrphanedWatchers()
        startWatching()
        startPolling()
        await reloadTemplates()
        bootstrapFinished = true
    }

    func retryBootstrap() async {
        stopBackgroundTasks()
        client = nil
        bootstrapStarted = false
        await bootstrap()
    }

    private func stopBackgroundTasks() {
        watchTask?.cancel()
        pollTask?.cancel()
        refreshTask?.cancel()
    }

    // MARK: - Queries

    func instance(named name: String?) -> LimaInstance? {
        guard let name else { return nil }
        return instances.first { $0.name == name }
    }

    /// Names shown in the sidebar: real instances plus ones still being created.
    var sidebarNames: [String] {
        let existing = Set(instances.map(\.name))
        let pending = operations.filter { [.create, .clone, .importVM].contains($0.value.kind) && !existing.contains($0.key) }.keys
        return instances.map(\.name) + pending.sorted()
    }

    func isBusy(_ name: String) -> Bool { operations[name]?.isRunning == true }

    /// "作成中" while a command runs (Lima lists a VM being created as stopped), else the state.
    func statusText(of name: String) -> String {
        if let op = operations[name], op.isRunning { return op.kind.progressLabel }
        if isPaused(name) { return String(localized: "一時停止中") }
        if isHibernated(name) { return String(localized: "休止中") }
        if isBooting(name) { return String(localized: "起動処理中") }
        return instance(named: name)?.status.label ?? String(localized: "作成中")
    }

    /// The templates as Lima lists them now (their files are under Homebrew's versioned
    /// folder, so an update while the app runs moves them). Keeps the old list on failure.
    @discardableResult
    func reloadTemplates() async -> Bool {
        guard let client, let fresh = try? await client.templates() else { return false }
        templates = fresh
        return true
    }

    func isReady(_ name: String) -> Bool { readyInstances.contains(name) }

    /// The one way a VM becomes ready (Lima's watch said so, `limactl start` returned, or
    /// `assumed`: the app found it running at launch). Its OS is read once per boot (docs/20).
    func markReady(_ name: String, assumed: Bool = false) {
        readyInstances.insert(name)
        // Started again since, by launchd or in a terminal.
        if let op = operations[name], !op.isRunning, op.guestStopped { operations[name]?.error = nil }
        guard !osTriedSinceReady.contains(name) else { return }
        if !assumed { osTriedSinceReady.insert(name) }
        Task { await observeOS(name) }
    }

    func refresh() async {
        _ = await refreshAndReadList()
    }

    /// Return the fresh list for edits that must verify Lima's effective configuration.
    func refreshAndReadList() async -> [LimaInstance]? {
        guard let client else { return nil }
        var fresh: [LimaInstance]?
        if let renameTask { await renameTask.value }
        let generation = renameGeneration
        listingsBegun += 1
        let listing = listingsBegun
        do {
            let list = try await client.list()
            let freshBoots = await Self.readBoots(list)
            let vitals = await Self.readVitals(list, boots: freshBoots, dead: deadBoots)
            // A rename began meanwhile: this listing may have caught it halfway (it refreshes when done).
            guard generation == renameGeneration, renameTask == nil else { return nil }
            fresh = list
            // One begun later has been applied: this one is older news.
            guard listing > listingApplied else { return list }
            listingApplied = listing
            // A new boot since the last listing: what was ready was the one before. (The same boot's
            // "running" event can come while the logs are being read.)
            let rebooted = Set(freshBoots.filter { name, boot in boots[name].map { $0.startedAt != boot.startedAt } ?? false }.keys)
            if freshBoots != boots { boots = freshBoots }
            updateBootTroubles(vitals, of: list)
            for inst in list {
                if !inst.isRunning {
                    readyInstances.remove(inst.name)
                    restartNeeded[inst.name] = nil
                } else if rebooted.contains(inst.name), case .booting? = boots[inst.name]?.phase {
                    readyInstances.remove(inst.name)
                } else if !isBusy(inst.name), !isReady(inst.name) {
                    // Running before the app was, or its "running" event was missed, or a restart
                    // failed and left it as it was: Lima's log knows. Without a log, a VM that ran
                    // when the app launched is assumed to have booted (the console retries).
                    switch boots[inst.name]?.phase {
                    case .running, .degraded: markReady(inst.name, assumed: !hasListedOnce)
                    case .booting: break
                    case nil: if !hasListedOnce { markReady(inst.name, assumed: true) }
                    }
                }
            }
            readyInstances.formIntersection(list.map(\.name))
            // A stopped or deleted VM's readings aren't the next boot's (or a new VM's of that name).
            let running = Set(list.filter(\.isRunning).map(\.name))
            if performance.keys.contains(where: { !running.contains($0) }) {
                performance = performance.filter { running.contains($0.key) }
            }
            TerminalSessions.shared.keepOnly(running: list)
            if !hasListedOnce { removeStaleImports() }
            hasListedOnce = true
            if list != instances {
                instances = list
                // The Ansible inventory lists every VM, for use from the terminal too (docs/08).
                _ = try? writeAnsibleInventory()
            }
            updateDiskPlacements()
            updateMetadata(list)
            updateGroupLayout()
            updateUSBRoutes()
            updateUSBBoards()
            finishInterruptedRenames()
            invalidateMapChecks()
            reattachHostedBoots()
            applyPendingIsolation()
            await refreshPausedInstances(list)
            updateHibernatedInstances(list)
            let autostart = Set(list.map(\.name).filter { client.isAutostartEnabled($0) })
            if autostart != autostartInstances { autostartInstances = autostart }
        } catch {
            // Transient failures (e.g. an instance dir mid-creation) are retried by polling.
        }
        if let list = try? await client.disks(), list != disks { disks = list }
        return fresh
    }

    /// Coalesces bursts of watch events into a single `limactl list`.
    /// Only the wait is cancelled by a newer call: a refresh that has begun runs to its end (its
    /// own task), so a burst of watch events can't cut a `limactl list` short.
    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await Task { await self.refresh() }.value
        }
    }

    private func startPolling() {
        pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await refresh()
                await refreshNetworkStates()
                await refreshWirelessNetworks()
            }
        }
    }

    private func startWatching() {
        guard let client else { return }
        watchTask = Task {
            while !Task.isCancelled {
                do {
                    for try await event in client.watch() {
                        record(event)
                        if event.affectsStatus { scheduleRefresh() }
                    }
                } catch {
                    // limactl watch exited; restart below.
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func record(_ event: WatchEvent) {
        if event.event.status.running == true { markReady(event.instance) }
        if event.event.status.exiting == true { readyInstances.remove(event.instance) }
        let text = event.summary(previousSSHPort: lastSSHPort[event.instance])
        if let port = event.event.status.sshLocalPort, port != 0 { lastSSHPort[event.instance] = port }
        if event.event.status.exiting == true { lastSSHPort[event.instance] = nil }
        guard !text.isEmpty else { return }
        var list = events[event.instance, default: []]
        list.append(EventRecord(date: event.event.time ?? .now, text: text,
                                isError: !(event.event.status.errors ?? []).isEmpty))
        if list.count > Self.maxEventsPerInstance { list.removeFirst(list.count - Self.maxEventsPerInstance) }
        events[event.instance] = list
    }

    // MARK: - Actions

    /// Creates the VM; with `diskFolder`, moves its disk there before the first start (Lima
    /// always creates the disk under ~/.lima).
    /// With `installISO`, the VM gets a blank disk (`options` carry the placeholder image) and is
    /// marked "install pending"; `startAfterCreate` then opens the installer instead.
    func create(_ options: CreateOptions, startAfterCreate: Bool, diskFolder: URL? = nil, installISO: URL? = nil,
                isolated: Bool = false, isolateAfterFirstBoot: Bool = false, group: String? = nil) {
        guard let client else { return }
        pendingGroups[options.name] = group
        if installISO != nil {
            do { try InstallSupport.ensurePlaceholderImage() } catch {
                alert = AlertMessage(title: String(localized: "作成の準備ができませんでした"), message: error.localizedDescription)
                return
            }
        }
        selection = .instance(options.name)
        run(.create, on: options.name, client.create(options)) { [weak self] ok in
            guard let self else { return }
            guard ok else { self.pendingGroups[options.name] = nil; return }
            Task {
                if let installISO {
                    await self.recordCreation(of: options.name, template: "iso:\(installISO.lastPathComponent)", pendingISO: installISO)
                    let start = await self.startsAsChosen(options, isolated: isolated) && startAfterCreate
                    if start { self.installRequest = InstallRequest(name: options.name) }
                    return
                }
                await self.recordCreation(of: options.name, template: options.template, pendingIsolation: isolateAfterFirstBoot)
                let start = await self.startsAsChosen(options, isolated: isolated) && startAfterCreate
                if let diskFolder {
                    await self.refresh()  // moveDisk needs the instance listed
                    self.moveDisk(options.name, to: diskFolder, thenStart: start)
                } else if start {
                    self.start(options.name)
                }
            }
        }
    }

    /// Whether the VM just made is as cut off as the sheet said; if not, says what it reaches, and
    /// it isn't started here (the person can start it after that).
    private func startsAsChosen(_ options: CreateOptions, isolated: Bool) async -> Bool {
        guard options.mountNone || isolated || options.setExpressions.contains(CreateOptions.withoutUsernet) else { return true }
        let inst = await refreshAndReadList()?.first { $0.name == options.name }
        let found = inst.map { options.unwanted(in: $0, isolated: isolated) } ?? [.unreadable]
        guard !found.isEmpty else { return true }
        let reasons = found.map { found in
            switch found {
            case .share(let path): String(localized: "共有フォルダ: \(path)")
            case .nic(let kind): String(localized: "NIC: \(kind)")
            case .nic0: String(localized: "NIC 0（Mac の 127.0.0.1、LAN、インターネットに届きます）")
            case .unreadable: String(localized: "設定を読めないので、確かめられません")
            }
        }
        alert = AlertMessage(title: String(localized: "「\(options.name)」は、選んだとおりに切り離されていません"),
                             message: String(localized: "作成画面で外したものが付いているので、起動しませんでした。\n\(reasons.joined(separator: "\n"))\nLima の共通設定（_config の default.yaml と override.yaml）を確かめ、設定タブで外してから起動してください。"))
        return false
    }

    /// Starts `name`. If it would mix socket_vmnet and HanaLima networks, asks first
    /// (see NetworkConflict) unless `confirmed`.
    /// `allowPending`: the installer window finished; a successful start clears the marker.
    func start(_ name: String, confirmed: Bool = false, allowPending: Bool = false) {
        guard !refuseIfDiskUnusable(name, allowPending: allowPending) else { return }
        guard let client, confirmed || !askIfDeletedNetworks(name, restart: false) else { return }
        guard confirmed || !askIfConflicting(name, restart: false) else { return }
        let hibernated = isHibernated(name)
        run(.start, on: name, startStream(name, client: client)) { [weak self] ok in
            if ok, allowPending { self?.clearPendingInstall(name) }
            if !ok, hibernated { self?.offerDiscardAfterFailedResume(name) }
        }
    }

    /// Returns true (and asks the user) if starting `name` would mix socket_vmnet and HanaLima
    /// networks.
    private func askIfConflicting(_ name: String, restart: Bool) -> Bool {
        guard let conflict = networkConflict(starting: name) else { return false }
        pendingConflictStart = ConflictPrompt(name: name, restart: restart, message: conflict.message)
        return true
    }

    func confirmConflictStart(_ prompt: ConflictPrompt) {
        if prompt.restart { restart(prompt.name, confirmed: true, discardConfirmed: true) } else { start(prompt.name, confirmed: true) }
    }

    /// `discardConfirmed`: the user has accepted that a disposable VM's changes go (see
    /// AppModel+Disposable).
    func stop(_ name: String, force: Bool = false, discardConfirmed: Bool = false) {
        guard let client, discardConfirmed || force || !askIfDisposable(name, restart: false) else { return }
        run(.stop, on: name, client.stop(name, force: force))
    }

    func restart(_ name: String, confirmed: Bool = false, discardConfirmed: Bool = false) {
        if let reason = restartBlocker(name) {
            alert = AlertMessage(title: String(localized: "「\(name)」を再起動できません"), message: reason)
            return
        }
        guard discardConfirmed || !askIfDisposable(name, restart: true) else { return }
        guard !refuseIfDiskUnusable(name) else { return }
        guard let client, confirmed || !askIfDeletedNetworks(name, restart: true) else { return }
        guard confirmed || !askIfConflicting(name, restart: true) else { return }
        run(.restart, on: name, client.restart(name))
    }

    /// Restarts `name` and waits; returns the error, or nil. The checks the app asks about
    /// (deleted-network NICs, the socket_vmnet mix) refuse here instead: the person decides
    /// those in the app.
    func restartNow(_ name: String) async -> String? {
        guard let client, let inst = instance(named: name) else { return "not found" }
        if isIsolationPending(name) { return "NIC 0 isn't removed yet: stop it, then start it" }
        if let reason = diskUnusableReason(name) { return reason.title }
        if !deletedNetworkSockets(of: inst).isEmpty { return "it has NICs on deleted networks; restart it in the app" }
        if networkConflict(starting: name) != nil { return "it would mix socket_vmnet and HanaLima networks; restart it in the app" }
        return await perform(.restart, on: name, client.restart(name))
    }

    /// Selects `name` and asks its detail view to show the console.
    func openConsole(_ name: String) {
        selection = .instance(name)
        consoleRequest = name
    }

    // MARK: - Snapshots

    func loadSnapshots(_ name: String) async {
        guard let client else { return }
        let list = (try? await client.snapshots(name)) ?? []
        if snapshots[name] != list { snapshots[name] = list }
    }

    /// limactl can exit 0 without creating anything (see LimaSnapshot), so check the list afterwards.
    func createSnapshot(_ name: String, tag: String) {
        guard let client else { return }
        run(.snapshotCreate, on: name, client.createSnapshot(name, tag: tag)) { [weak self] ok in
            Task { @MainActor in
                guard let self else { return }
                await self.loadSnapshots(name)
                if ok && !(self.snapshots[name] ?? []).contains(where: { $0.tag == tag }) {
                    self.alert = AlertMessage(title: String(localized: "スナップショット「\(tag)」を作成できませんでした"),
                                              message: String(localized: "limactl はエラーを返しませんでしたが、一覧に見つかりません。ログタブの「コマンド出力」を確認してください。"))
                }
            }
        }
    }

    func applySnapshot(_ name: String, tag: String) {
        guard let client else { return }
        run(.snapshotApply, on: name, client.applySnapshot(name, tag: tag)) { [weak self] ok in
            if ok { self?.forgetObservedOS(name) }
            Task { await self?.loadSnapshots(name) }
        }
    }

    func deleteSnapshot(_ name: String, tag: String) {
        guard let client else { return }
        run(.snapshotDelete, on: name, client.deleteSnapshot(name, tag: tag)) { [weak self] _ in
            Task { await self?.loadSnapshots(name) }
        }
    }

    /// Why login start can't be turned on for `name`, or nil.
    func autostartBlocker(_ name: String) -> String? {
        guard loginDriverMissing, instance(named: name)?.usesHanaLimaDriver == true, !autostartInstances.contains(name) else { return nil }
        return String(localized: "HanaLima のドライバーで動く仮想マシンをログイン時に起動するには、HanaLima を「アプリケーション」フォルダに入れて開いてください。")
    }

    func setAutostart(_ name: String, enabled: Bool) async {
        guard let client, !isRenaming(name) else { return }  // the rename moves the registration
        if enabled, let blocker = autostartBlocker(name) {
            alert = AlertMessage(title: String(localized: "「\(name)」の自動起動を有効にできませんでした"), message: blocker)
            return
        }
        autostartUpdating.insert(name)
        defer { autostartUpdating.remove(name) }
        do {
            try await client.setAutostart(name, enabled: enabled)
        } catch {
            // Whole sentences, not a switched word: word order differs between languages.
            alert = AlertMessage(title: enabled
                                     ? String(localized: "「\(name)」の自動起動を有効にできませんでした")
                                     : String(localized: "「\(name)」の自動起動を無効にできませんでした"),
                                 message: error.localizedDescription)
        }
        await refresh()
    }

    /// Why the deletion protection of `name` can't be changed now, or nil.
    func protectionBlocker(_ name: String) -> String? {
        guard instance(named: name) != nil else { return "" }
        return isBusy(name) || protectionUpdating.contains(name)
            ? String(localized: "処理中は削除の禁止を切り替えられません。") : nil
    }

    func setProtected(_ name: String, enabled: Bool) async {
        guard let client, protectionBlocker(name) == nil else { return }
        protectionUpdating.insert(name)
        defer { protectionUpdating.remove(name) }
        do {
            try await client.setProtected(name, enabled: enabled)
        } catch {
            alert = AlertMessage(title: enabled
                                     ? String(localized: "「\(name)」の削除を禁止できませんでした")
                                     : String(localized: "「\(name)」の削除の禁止を外せませんでした"),
                                 message: error.localizedDescription)
        }
        await refresh()
    }

    func delete(_ name: String, force: Bool = false) {
        guard let client else { return }
        let cleanUp = deletionCleanUp(name)
        run(.delete, on: name, client.delete(name, force: force)) { ok in if ok { cleanUp() } }
    }

    /// Deletes `name` (stopping it first) and waits; returns the error, or nil.
    func deleteNow(_ name: String) async -> String? {
        guard let client else { return "HanaLima has no limactl" }
        let cleanUp = deletionCleanUp(name)
        if let error = await perform(.delete, on: name, client.delete(name, force: true)) { return error }
        cleanUp()
        return nil
    }

    /// What deleting `name` leaves for HanaLima to remove (its snapshots, a moved disk), read
    /// before the delete while the VM is still listed.
    private func deletionCleanUp(_ name: String) -> @MainActor () -> Void {
        let placement = instance(named: name).map { diskPlacement(of: $0) } ?? .local
        let dir = instance(named: name).map { URL(filePath: $0.dir, directoryHint: .isDirectory) }
        let shared = sharedDiskOwners[name] != nil, key = dir.flatMap(ExternalDisk.key(instanceDir:))
        let recordID = metadata[name]?.id
        return { [weak self] in
            guard let self else { return }
            if let recordID, let dir {
                DiskSnapshot.removeLocalSnapshots(limaHome: dir.deletingLastPathComponent(), id: recordID)
            }
            if let recordID { self.agentHost.agentState.forgetVM(recordID) }
            if let dir, !shared { self.cleanUpExternalDisk(after: name, placement: placement, key: key, instanceDir: dir) }
            self.operations[name] = nil
            self.events[name] = nil
            let formKey = recordID?.uuidString ?? "name:" + name
            self.faultArmForms[formKey] = nil
            self.faultScenarioDrafts[formKey] = nil
            self.faultScenarioModes.remove(formKey)
            if self.selection == .instance(name) { self.selection = self.instances.first.map { .instance($0.name) } }
        }
    }

    /// Creates a VM and waits (no start); returns the error, or nil. The record is written as by
    /// the create sheet.
    func createNow(_ options: CreateOptions, template: String, group: String?) async -> String? {
        guard let client else { return "HanaLima has no limactl" }
        pendingGroups[options.name] = group
        if let error = await perform(.create, on: options.name, client.create(options)) {
            pendingGroups[options.name] = nil
            return error
        }
        await recordCreation(of: options.name, template: template)
        return nil
    }

    /// Applies `limactl edit --set` expressions. `completion` gets whether it succeeded.
    func edit(_ name: String, set expressions: [String], completion: @escaping @MainActor (Bool) -> Void) {
        guard let client, !expressions.isEmpty else { return completion(true) }
        run(.edit, on: name, client.edit(name, set: expressions), completion: completion)
    }

    /// Replaces lima.yaml wholesale; Lima validates it and rejects invalid configs.
    func replaceConfig(_ name: String, yaml: String, completion: @escaping @MainActor (Bool) -> Void) {
        guard let client else { return completion(false) }
        do {
            let proposed = try JSONValue.parseYAML(yaml)
            let current = try instance(named: name).map { try JSONValue.parseYAML(client.configYAML(of: $0)) }
            if let conflict = FaultDiskPolicy.conflict(in: proposed, replacing: current) {
                alert = AlertMessage(title: String(localized: "\(name) の設定を保存できません"), message: conflict.reason)
                return completion(false)
            }
            let options = proposed["vmOpts"]?["hanalima"]
            if options?["board"] != nil,
               let conflict = BoardRefusal.conflict(vmType: proposed["vmType"]?.stringValue, disposable: options?["disposable"]?.boolValue) {
                alert = AlertMessage(title: String(localized: "\(name) の設定を保存できません"), message: conflict.reason)
                return completion(false)
            }
            if options?["wireless"] != nil, instance(named: name)?.usesHanaLimaDriver == true, 
               LimaInstance.leavesHanaLimaDriver(proposed["vmType"]?.stringValue, replacing: current?["vmType"]?.stringValue) {
                alert = AlertMessage(title: String(localized: "\(name) の設定を保存できません"), message: RadioLimit.switchDriver.reason)
                return completion(false)
            }
            if options?["clockDivisor"]?.intValue ?? 1 != 1,
               LimaInstance.leavesHanaLimaDriver(proposed["vmType"]?.stringValue, replacing: current?["vmType"]?.stringValue) {
                alert = AlertMessage(title: String(localized: "\(name) の設定を保存できません"), message: SlowClockLimit.switchDriver.reason)
                return completion(false)
            }
            if refusesLeavingDriver(name, vmType: proposed["vmType"]?.stringValue, replacing: current?["vmType"]?.stringValue,
                                    usernet: options?["usernet"]?.boolValue) {
                alert = AlertMessage(title: String(localized: "\(name) の設定を保存できません"), message: Self.isolatedDriverReason(pending: isIsolationPending(name)))
                return completion(false)
            }
        } catch {
            alert = AlertMessage(title: String(localized: "\(name) の設定を保存できません"), message: error.localizedDescription)
            return completion(false)
        }
        run(.edit, on: name, client.replaceConfig(name, yaml: yaml), completion: completion)
    }

    func createDisk(_ name: String, sizeGiB: Int, format: String) async -> Bool {
        guard let client else { return false }
        return await runDiskCommand(String(localized: "ディスク「\(name)」の作成"), client.createDisk(name, size: ByteSize.gib(sizeGiB), format: format))
    }

    func resizeDisk(_ name: String, sizeGiB: Int) async -> Bool {
        guard let client else { return false }
        return await runDiskCommand(String(localized: "ディスク「\(name)」のサイズ変更"), client.resizeDisk(name, size: ByteSize.gib(sizeGiB)))
    }

    func deleteDisk(_ name: String) async -> Bool {
        guard let client else { return false }
        return await runDiskCommand(String(localized: "ディスク「\(name)」の削除"), client.deleteDisk(name))
    }

    private func runDiskCommand(_ title: String, _ stream: AsyncThrowingStream<LogEntry, Error>) async -> Bool {
        isDiskBusy = true
        defer { isDiskBusy = false }
        do {
            for try await _ in stream {}
            await refresh()
            return true
        } catch {
            alert = AlertMessage(title: String(localized: "\(title)に失敗しました"), message: error.localizedDescription)
            await refresh()
            return false
        }
    }

    func reloadNetworks() {
        networks = LimaNetworks.load()
    }

    /// After a rename: the event history follows the VM; the selection too.
    func moveNameKeyedState(from old: String, to new: String) {
        events[new] = events.removeValue(forKey: old)
        if selection == .instance(old) { selection = .instance(new) }
    }

    func clearOperation(_ name: String) {
        if operations[name]?.isRunning == false { operations[name] = nil }
    }

    /// Runs a limactl command for `name`, showing its progress. `keepBusy` leaves the operation
    /// running (and skips the refresh) for a `completion` that has more to do and ends it.
    /// The command is made (and so started) only when `name` isn't busy: a stream starts its
    /// process when it is created.
    func run(_ kind: Operation.Kind, on name: String,
             _ stream: @autoclosure () -> AsyncThrowingStream<LogEntry, Error>,
             keepBusy: Bool = false,
             completion: (@MainActor (Bool) -> Void)? = nil) {
        guard begin(kind, on: name) else { return }
        let stream = stream()
        Task {
            let error = await follow(kind, on: name, stream, keepBusy: keepBusy, quiet: false)
            completion?(error == nil)
        }
    }

    /// Like `run`, but waits for the command and returns its error (nil: it succeeded), without
    /// an alert: for group-wide operations, which report all results together (docs/12 5.4).
    /// Returns "busy" without starting anything if `name` is busy.
    /// `keepBusy`: on success `name` stays busy, for a caller that has more to do (a copy).
    func perform(_ kind: Operation.Kind, on name: String,
                 _ stream: @autoclosure () -> AsyncThrowingStream<LogEntry, Error>, keepBusy: Bool = false) async -> String? {
        guard begin(kind, on: name) else { return String(localized: "処理中です。") }
        return await follow(kind, on: name, stream(), keepBusy: keepBusy, quiet: true)
    }

    /// Marks `name` busy with `kind`; false if it already is.
    private func begin(_ kind: Operation.Kind, on name: String) -> Bool {
        guard !isBusy(name) else { return false }
        operations[name] = Operation(kind: kind)
        if [.start, .restart, .stop, .delete].contains(kind) {
            readyInstances.remove(name)
            pausedInstances.remove(name)
        }
        return true
    }

    /// Follows a started command to its end; returns its error, or nil.
    private func follow(_ kind: Operation.Kind, on name: String, _ stream: AsyncThrowingStream<LogEntry, Error>,
                        keepBusy: Bool, quiet: Bool) async -> String? {
        var failure: String?
        // What this boot takes up; a network changed while it boots needs another restart.
        let changedBefore = restartNeeded[name] ?? []
        var monitor: Task<Void, Never>?
        defer { monitor?.cancel() }
        do {
            for try await entry in stream {
                appendLog(entry, to: name)
                // Lima logs "Attempting to download the image" (with the URL), then prints
                // "Downloading the image (<file>)", so other output doesn't mean it's done:
                // the monitor ends by itself when the temp file is renamed into place.
                if entry.message.hasPrefix("Attempting to download"), let location = entry.fields["location"] {
                    monitor?.cancel()
                    operations[name]?.download = nil
                    monitor = monitorDownload(location, for: name)
                }
                // Status flips (Installing → Running etc.) happen mid-command.
                if kind != .delete { scheduleRefresh() }
            }
        } catch {
            let died = [.start, .restart].contains(kind)
                && operations[name]?.guestStopped == true
            let message = died ? [String(localized: "起動の途中で仮想マシンが止まりました。"), operations[name]?.slowClockFailure]
                .compactMap(\.self).joined(separator: "\n\n") : error.localizedDescription
            failure = message
            if endingBoots.contains(name), [.start, .restart].contains(kind) {
                failure = String(localized: "利用者が起動を中止しました。")
            } else if !died, await cameUp(after: kind, on: name, error: message) {
                // The page says how far the boot got (BootNoticeBanner).
                restartNeeded[name]?.subtract(changedBefore)
            } else {
                operations[name]?.error = message
                if !quiet {
                    alert = AlertMessage(title: String(localized: "\(name) の\(kind.label)に失敗しました"), message: message)
                }
            }
        }
        monitor?.cancel()
        operations[name]?.download = nil
        if keepBusy && failure == nil { return nil }
        operations[name]?.isRunning = false
        // `limactl start` only returns after the instance reports READY.
        if failure == nil && (kind == .start || kind == .restart) {
            markReady(name)
            restartNeeded[name]?.subtract(changedBefore)
        }
        await refresh()
        return failure
    }

    private func monitorDownload(_ location: String, for name: String) -> Task<Void, Never> {
        Task {
            for await progress in DownloadMonitor.progress(for: location) {
                guard !Task.isCancelled else { return }
                operations[name]?.download = progress
            }
            if !Task.isCancelled { operations[name]?.download = nil }
        }
    }

    func appendLog(_ entry: LogEntry, to name: String) {
        guard operations[name] != nil else { return }
        operations[name]!.log.append(entry)
        let overflow = operations[name]!.log.count - Self.maxLogLines
        if overflow > 0 { operations[name]!.log.removeFirst(overflow) }
    }
}

