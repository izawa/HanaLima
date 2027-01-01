#if DEBUG
import AppKit
import LimaKit

/// Development aid: with `HANALIMA_SNAPSHOT=/path/prefix`, the app renders each visible window
/// to `<prefix>-<n>.png` after a delay and quits. Works without screen-recording permission
/// because it draws in-process.
///
/// Optional: `HANALIMA_SNAPSHOT_DELAY` (seconds, default 4), `HANALIMA_SNAPSHOT_CREATE=1`
/// (open the create sheet first), `HANALIMA_SNAPSHOT_TAB=<tab name>` (select a detail tab),
/// `HANALIMA_SNAPSHOT_SELECT=disks|storage|networks|group:<name>|<instance>` (sidebar selection),
/// `HANALIMA_SNAPSHOT_ABOUT=1` (open the About panel), `HANALIMA_SNAPSHOT_UPDATE=1` (open the
/// "Check for Updates…" window; `HANALIMA_UPDATE_FEED` chooses what it finds),
/// `HANALIMA_SNAPSHOT_GUIDE=1` (open the "User Guide…" window),
/// `HANALIMA_SNAPSHOT_GROUPRUN=start|stop|hibernate` (with `_SELECT=group:<name>`: open that group-wide operation's sheet),
/// `HANALIMA_SNAPSHOT_START=<instance>` (press Start; only use when a confirmation will stop it),
/// `HANALIMA_SNAPSHOT_DOWNLOAD=<instance>` (show a made-up download in progress for it),
/// `HANALIMA_SNAPSHOT_MOVEDISK=<folder>` (open the move-disk sheet with that destination; use
/// with `_SELECT=<instance>` and `_TAB=設定`), `HANALIMA_SNAPSHOT_RUNNOW=<example id, e.g. basicTools>` (run
/// that provisioning example in the selected, ready instance and show the output sheet),
/// `HANALIMA_SNAPSHOT_BOARD=1` (open the virtual board's edit sheet; use with `_SELECT=<instance>` and `_TAB=設定`), `firmware` opens the sheet that writes an AtomS3 Lite instead,
/// `HANALIMA_SNAPSHOT_BOARD_IMPORT=<YAML file>` (import a defined part into that sheet),
/// `HANALIMA_SNAPSHOT_BOARD_COMPARE=1` (compare the saved recording with the defined parts; use with `_TAB=基板`),
/// `HANALIMA_SNAPSHOT_WIRELESS=<name>` (open the window of that simulated Wi-Fi network; use with `_SELECT=networks`),
/// `HANALIMA_SNAPSHOT_WIRELESS_LOSS=<dB>` (drag all of its sliders there; changes the running network),
/// `HANALIMA_SNAPSHOT_WIRELESS_SCENARIO=<YAML file>` (open the scenario there with this text; with another value, the example)
/// `HANALIMA_SNAPSHOT_WIRELESS_RUN=1` (start it) and `HANALIMA_SNAPSHOT_WIRELESS_RECORD=1` (open the records of the runs),
/// `HANALIMA_SNAPSHOT_SCROLL=bottom` (scroll every window to the end before capturing, for long forms; a number from 0 to 1 is a part of the way).
/// `HANALIMA_SNAPSHOT_ANSIBLE_RUN=1` (run the selected, ready instance's recorded playbook; Settings tab).
/// `HANALIMA_SNAPSHOT_RESCUE=<instance>` (open the rescue window for it; without `HANALIMA_SNAPSHOT` the app
/// stays open, which is how to hold a VM in a rescue boot from the shell).
@MainActor
enum DebugSnapshot {
    static var env: [String: String] { ProcessInfo.processInfo.environment }
    static var requestedTab: String? { env["HANALIMA_SNAPSHOT_TAB"] }
    /// `HANALIMA_SNAPSHOT_SELECT=disks` or `=<instance name>`.
    static var requestedSelection: SidebarItem? {
        guard let s = env["HANALIMA_SNAPSHOT_SELECT"] else { return nil }
        switch s {
        case "disks": return .disks
        case "storage": return .storage
        case "networks": return .networks
        case "usb": return .usb
        case let g where g.hasPrefix("group:"): return .group(String(g.dropFirst("group:".count)))
        default: return .instance(s)
        }
    }

    static func scheduleIfRequested() {
        guard let prefix = env["HANALIMA_SNAPSHOT"] else { return }
        let delay = Double(env["HANALIMA_SNAPSHOT_DELAY"] ?? "") ?? 4
        if env["HANALIMA_SNAPSHOT_DARK"] == "1" { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if env["HANALIMA_SNAPSHOT_ABOUT"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay / 2) { NSApp.orderFrontStandardAboutPanel(nil) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            capture(prefix: prefix)
            // Not NSApp.terminate: an open sheet blocks it.
            ProcessRunner.terminateBackgroundProcesses()
            exit(0)
        }
    }

    private static func capture(prefix: String) {
        let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
        if let to = env["HANALIMA_SNAPSHOT_SCROLL"] {
            for w in windows { scroll(w.contentView, to: Double(to) ?? 1) }
            windows.forEach { $0.contentView?.layoutSubtreeIfNeeded(); $0.displayIfNeeded() }
        }
        if env["HANALIMA_SNAPSHOT_DUMP"] == "1" {
            for w in NSApp.windows {
                print("window \(type(of: w)) title=\(w.title) visible=\(w.isVisible) frame=\(w.frame)")
            }
            for w in windows { dumpTables(w.contentView?.superview) }
        }
        for (i, window) in windows.enumerated() {
            // Render the frame view so the titlebar/toolbar are included.
            guard let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: "\(prefix)-\(i).png"))
            }
        }
    }

    /// Scrolls every vertical scroll view that part of its way, so the rest of a long form can be captured.
    private static func scroll(_ view: NSView?, to part: Double) {
        guard let view else { return }
        if let scroll = view as? NSScrollView, let doc = scroll.documentView, doc.frame.height > scroll.contentSize.height {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: (doc.frame.height - scroll.contentSize.height) * part))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        view.subviews.forEach { self.scroll($0, to: part) }
    }

    /// Prints table/outline views and their visible text, to tell rendering artifacts from real bugs.
    private static func dumpTables(_ view: NSView?) {
        guard let view else { return }
        if let table = view as? NSTableView {
            print("table rows=\(table.numberOfRows) frame=\(table.frame) visible=\(table.visibleRect)")
        }
        // The sidebar's rows are hosted SwiftUI views without text fields: print its items.
        if let outline = view as? SidebarOutlineView {
            for row in 0..<outline.numberOfRows {
                guard let node = outline.item(atRow: row) as? SidebarNode else { continue }
                let indent = String(repeating: "  ", count: outline.level(forRow: row))
                let expanded = node.kind == .group ? (outline.isItemExpanded(node) ? " ▾" : " ▸") : ""
                print("  sidebar: \(indent)\(node.key)\(expanded)\(outline.selectedRow == row ? "  [selected]" : "")")
            }
        }
        if let text = view as? NSTextField, !text.stringValue.isEmpty {
            print("  text: \(text.stringValue)")
        }
        view.subviews.forEach(dumpTables)
    }
}
#endif
