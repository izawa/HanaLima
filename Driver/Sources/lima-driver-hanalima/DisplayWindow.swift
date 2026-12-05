import AppKit
import Virtualization

/// The VM's screen, in the driver's own process (a `VZVirtualMachineView` can only show a
/// machine of its process). Lima's `RunGUI` isn't used: for external drivers Lima 2.2.1 gives
/// that call 10 seconds, and the host agent exits when it returns. Closing the window hides
/// it; the VM runs on, and HanaLima reopens it over the control socket.
///
/// The driver is a plain executable, so it has no Dock tile of its own: while the window is
/// shown the process is a regular app (Cmd-Tab, keyboard focus) with HanaLima's icon, and it
/// drops out of the Dock again when the window is hidden.
///
/// Whether Mac shortcuts (Cmd-Tab, Shift-Cmd-4, …) go to the guest is a menu choice, kept in
/// the driver's defaults for every VM; the default sends them to the guest, as before.
@MainActor
final class DisplayWindow: NSObject, NSWindowDelegate, NSMenuItemValidation {
    private let window: NSWindow
    private let view = VZVirtualMachineView()
    /// Set by `dismiss()`: the VM is gone, nothing shows or captures any more.
    private(set) var isDismissed = false
    /// Menu items whose shortcuts go to the guest while it gets the Mac shortcuts.
    private var hostShortcutItems: [(item: NSMenuItem, key: String)] = []
    private var keyMonitor: Any?
    /// If set, closing the window calls this instead of hiding it (a hosted boot powers off).
    var onClose: (@MainActor () -> Void)?

    init(title: String, machine: VZMachine.Box, width: Int, height: Int) {
        let size = NSSize(width: CGFloat(width) / 2, height: CGFloat(height) / 2)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = title
        window.contentAspectRatio = NSSize(width: width, height: height)
        window.contentMinSize = NSSize(width: 640, height: 400)
        window.isReleasedWhenClosed = false
        window.delegate = self
        view.virtualMachine = machine.machine
        view.autoresizingMask = [.width, .height]
        view.frame = NSRect(origin: .zero, size: size)
        window.contentView = view
        window.center()
        if let icon = Self.appIcon { NSApplication.shared.applicationIconImage = icon }
        NSApplication.shared.mainMenu = makeMainMenu()
        applySystemKeys(Self.sendsSystemKeys)
        installKeyMonitor()
    }

    // MARK: Menu

    private static let sendsSystemKeysKey = "SendSystemKeysToGuest"

    private static var sendsSystemKeys: Bool {
        UserDefaults.standard.object(forKey: sendsSystemKeysKey) as? Bool ?? true
    }

    /// The menu bar while the window is in front. There is no Quit: quitting the driver would
    /// pull the power from the VM.
    private func makeMainMenu() -> NSMenu {
        let appMenu = NSMenu()
        let hide = appMenu.addItem(withTitle: Self.text("HanaLima を隠す", "Hide HanaLima"),
                                   action: #selector(NSApplication.hide(_:)), keyEquivalent: "")

        let windowMenu = NSMenu(title: Self.text("ウインドウ", "Window"))
        let toggle = windowMenu.addItem(withTitle: Self.text("Mac のショートカットをゲストに送る", "Send Mac Shortcuts to Guest"),
                                        action: #selector(toggleSystemKeys(_:)), keyEquivalent: "")
        toggle.target = self
        windowMenu.addItem(.separator())
        let minimize = windowMenu.addItem(withTitle: Self.text("しまう", "Minimize"),
                                          action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "")
        hostShortcutItems = [(hide, "h"), (minimize, "m")]

        let menu = NSMenu()
        for submenu in [appMenu, windowMenu] {
            menu.addItem(withTitle: submenu.title, action: nil, keyEquivalent: "").submenu = submenu
        }
        NSApplication.shared.windowsMenu = windowMenu
        return menu
    }

    @objc private func toggleSystemKeys(_ sender: NSMenuItem) {
        let sends = !view.capturesSystemKeys
        UserDefaults.standard.set(sends, forKey: Self.sendsSystemKeysKey)
        applySystemKeys(sends)
    }

    /// Cmd-H and Cmd-M are the app's own shortcuts, which `capturesSystemKeys` doesn't cover;
    /// they go to the guest too while it gets the Mac shortcuts.
    private func applySystemKeys(_ sends: Bool) {
        view.capturesSystemKeys = sends
        for (item, key) in hostShortcutItems { item.keyEquivalent = sends ? "" : key }
    }

    /// The VM's view takes Command keys before the menu bar sees them. While the Mac keeps its
    /// shortcuts, the menu gets the first look, and only what it doesn't handle goes to the guest.
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !self.view.capturesSystemKeys, event.window === self.window,
                  event.modifierFlags.contains(.command) else { return event }
            return NSApplication.shared.mainMenu?.performKeyEquivalent(with: event) == true ? nil : event
        }
    }

    /// Another VM's window may have changed the choice.
    func windowDidBecomeKey(_ notification: Notification) {
        applySystemKeys(Self.sendsSystemKeys)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleSystemKeys(_:)) { item.state = view.capturesSystemKeys ? .on : .off }
        return true
    }

    /// The driver has no string catalog; its few menu titles follow the user's first language.
    private static func text(_ japanese: String, _ english: String) -> String {
        Locale.preferredLanguages.first?.hasPrefix("ja") == true ? japanese : english
    }

    var isShown: Bool { window.isVisible }

    /// False once dismissed.
    @discardableResult
    func show() -> Bool {
        guard !isDismissed else { return false }
        let app = NSApplication.shared
        if app.activationPolicy() != .regular { app.setActivationPolicy(.regular) }
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        window.makeFirstResponder(view)
        return true
    }

    func hide() {
        window.orderOut(nil)
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    /// Takes the VM out of the window before the window goes (a stopped VM renders nothing).
    func dismiss() {
        isDismissed = true
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        view.virtualMachine = nil
        hide()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let onClose { onClose() } else { hide() }
        return false
    }

    /// The window's contents as PNG, the way Lima's vz driver captures it (the view draws on
    /// the GPU; a window capture is what works). Only while the window is on screen.
    func screenshotPNG() throws -> Data {
        guard !isDismissed else { throw DriverError("the VM has stopped") }
        guard window.isVisible else { throw DriverError("the screen window is hidden") }
        guard let image = Self.captureWindow(CGWindowID(window.windowNumber)) else {
            throw DriverError("the window couldn't be captured")
        }
        // The guest's screen only, without the title bar.
        let scale = CGFloat(image.width) / window.frame.width
        let content = view.frame  // in window coordinates, origin at the bottom left
        let rect = CGRect(x: content.minX * scale, y: (window.frame.height - content.maxY) * scale,
                          width: content.width * scale, height: content.height * scale)
        let rep = NSBitmapImageRep(cgImage: image.cropping(to: rect) ?? image)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw DriverError("PNG encoding failed") }
        return png
    }

    /// `CGWindowListCreateImage`, which Lima's vz driver captures with too. The macOS 26 SDK
    /// hides it from code built for 15 and later (ScreenCaptureKit is the replacement, but that
    /// one asks for the screen-recording permission even for the process's own window), while
    /// the function itself is still there; so it's looked up at run time.
    private static func captureWindow(_ id: CGWindowID) -> CGImage? {
        typealias Function = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }  // RTLD_DEFAULT
        let create = unsafeBitCast(symbol, to: Function.self)
        let optionIncludingWindow: UInt32 = 1 << 3
        let boundsIgnoreFraming: UInt32 = 1 << 0
        let shouldBeOpaque: UInt32 = 1 << 1
        return create(.null, optionIncludingWindow, id, boundsIgnoreFraming | shouldBeOpaque)?.takeRetainedValue()
    }

    /// HanaLima's icon, from the bundle the driver is shipped in (`Contents/Helpers/` → `Contents/Resources/`).
    private static var appIcon: NSImage? {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let icns = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/AppIcon.icns")
        return NSImage(contentsOf: icns)
    }
}
