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
/// the driver's defaults for every VM; the default sends them to the guest, as before. So is
/// whether the guest's display follows the window's size; the default keeps Lima's 1920×1200,
/// scaled into the window (a following display has small text on a Retina screen).
///
/// The window can go full screen (green button, Window menu, Ctrl-Cmd-F or Globe-F). Full screen only takes
/// the window's frame away; the display's size still follows the choice above, so a display
/// that doesn't follow keeps 1920×1200 with black bars. Ctrl-Cmd-F and Globe-F always stay on the
/// Mac, even while the guest gets the Mac shortcuts: they are the keyboard's way out.
@MainActor
final class DisplayWindow: NSObject, NSWindowDelegate, NSMenuItemValidation {
    private let window: NSWindow
    private let view = VZVirtualMachineView()
    /// Set by `dismiss()`: the VM is gone, nothing shows or captures any more.
    private(set) var isDismissed = false
    /// Menu items whose shortcuts go to the guest while it gets the Mac shortcuts.
    private var hostShortcutItems: [(item: NSMenuItem, key: String)] = []
    private let machine: VZMachine.Box
    /// From `windowWillEnterFullScreen` until the window is back (or failed to go).
    private var isFullScreen = false
    /// Between `will` and `did` of a full-screen change; another toggle then is ignored.
    private var isChangingFullScreen = false
    /// The key code of a full-screen key press until that key is let go: a key still held when
    /// the window changes Space can come again, not marked as a repeat.
    private var fullScreenKeyHeld: UInt16?
    /// Hiding a full-screen window leaves its Space empty, so it leaves full screen first.
    private var hidesAfterFullScreen = false {
        didSet { keepsItselfAlive = hidesAfterFullScreen ? self : nil }
    }
    private var activeObserver: NSObjectProtocol?
    /// While a hide waits for full screen to end: the driver may drop the window when its VM stops.
    private var keepsItselfAlive: DisplayWindow?
    /// The display stopped following while full screen: the window gets its opening size back
    /// when it leaves.
    private var restoresOpeningSize = false
    /// If set, closing the window calls this instead of hiding it (a hosted boot powers off).
    var onClose: (@MainActor () -> Void)?

    /// Half the display in points: one guest pixel per screen pixel on a Retina screen.
    private static let openingSize = NSSize(width: CGFloat(VZMachine.displayWidth) / 2, height: CGFloat(VZMachine.displayHeight) / 2)

    init(title: String, machine: VZMachine.Box) {
        let size = Self.openingSize
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        self.machine = machine
        super.init()
        window.title = title
        window.contentMinSize = NSSize(width: 640, height: 400)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.backgroundColor = .black  // the bars beside a display that doesn't follow
        window.delegate = self
        view.virtualMachine = machine.machine
        view.autoresizingMask = [.width, .height]
        view.frame = NSRect(origin: .zero, size: size)
        window.contentView = view
        window.center()
        if let icon = Self.appIcon { NSApplication.shared.applicationIconImage = icon }
        NSApplication.shared.mainMenu = makeMainMenu()
        applySystemKeys(Self.sendsSystemKeys)
        applyFollowsWindow(Self.followsWindow, initial: true)
        (NSApplication.shared as? DriverApplication)?.keyEventFilter = { [weak self] in self?.takesKeyEvent($0) ?? false }
        // A key let go in another app never comes back up here; one still held will.
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let held = self.fullScreenKeyHeld,
                      !CGEventSource.keyState(.combinedSessionState, key: held) else { return }
                self.fullScreenKeyHeld = nil
            }
        }
    }

    // MARK: Menu

    private static let sendsSystemKeysKey = "SendSystemKeysToGuest"

    private static var sendsSystemKeys: Bool {
        UserDefaults.standard.object(forKey: sendsSystemKeysKey) as? Bool ?? true
    }

    private static let followsWindowKey = "ResizeGuestDisplayToWindow"

    private static var followsWindow: Bool { UserDefaults.standard.bool(forKey: followsWindowKey) }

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
        let follow = windowMenu.addItem(withTitle: Self.text("ウインドウに合わせて解像度を変える", "Resize Guest Display to Window"),
                                        action: #selector(toggleFollowsWindow(_:)), keyEquivalent: "")
        follow.target = self
        windowMenu.addItem(.separator())
        // AppKit's own item (the window titles it, in the languages the bundle declares), so the
        // system's Globe-F reaches it too.
        let fullScreen = windowMenu.addItem(withTitle: Self.text("フルスクリーンにする", "Enter Full Screen"),
                                            action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.control, .command]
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

    @objc private func toggleFollowsWindow(_ sender: NSMenuItem) {
        let follows = !view.automaticallyReconfiguresDisplay
        UserDefaults.standard.set(follows, forKey: Self.followsWindowKey)
        applyFollowsWindow(follows)
    }

    private func toggleFullScreen() {
        guard !isChangingFullScreen else { return }
        window.toggleFullScreen(nil)
    }

    /// Following, the guest gets the window's size. Not following, the display goes back to its
    /// configured size, and so does the window (on leaving full screen, if it is full screen).
    private func applyFollowsWindow(_ follows: Bool, initial: Bool = false) {
        guard initial || follows != view.automaticallyReconfiguresDisplay else { return }
        view.automaticallyReconfiguresDisplay = follows
        applyWindowShape()
        if follows { restoresOpeningSize = false }
        guard !follows, !initial else { return }
        machine.resetDisplaySize()
        if isFullScreen { restoresOpeningSize = true } else { restoreOpeningSize() }
    }

    /// The window keeps the display's 16:10 unless the guest follows it or it fills the screen.
    private func applyWindowShape() {
        if view.automaticallyReconfiguresDisplay || isFullScreen {
            window.contentResizeIncrements = NSSize(width: 1, height: 1)  // clears the aspect ratio
        } else {
            window.contentAspectRatio = NSSize(width: VZMachine.displayWidth, height: VZMachine.displayHeight)
        }
    }

    /// The size the window opens with, keeping its top-left corner.
    private func restoreOpeningSize(animate: Bool = true) {
        restoresOpeningSize = false
        var frame = window.contentRect(forFrameRect: window.frame)
        let size = Self.openingSize
        frame.origin.y += frame.height - size.height
        frame.size = size
        window.setFrame(window.frameRect(forContentRect: frame), display: true, animate: animate)
    }

    // MARK: Full screen

    func windowWillEnterFullScreen(_ notification: Notification) {
        isFullScreen = true
        isChangingFullScreen = true
        applyWindowShape()
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        isChangingFullScreen = false
        if hidesAfterFullScreen { window.toggleFullScreen(nil) }
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        windowIsBack()
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        isChangingFullScreen = true
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        windowIsBack()
    }

    /// Out of full screen, or it never got there.
    private func windowIsBack() {
        isFullScreen = false
        isChangingFullScreen = false
        applyWindowShape()
        if restoresOpeningSize { restoreOpeningSize(animate: !hidesAfterFullScreen) }
        if hidesAfterFullScreen { finishHiding() }
    }

    /// Still full screen: hide it anyway rather than keep it on screen.
    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        isChangingFullScreen = false
        if hidesAfterFullScreen { finishHiding() }
    }

    /// Cmd-H and Cmd-M are the app's own shortcuts, which `capturesSystemKeys` doesn't cover;
    /// they go to the guest too while it gets the Mac shortcuts.
    private func applySystemKeys(_ sends: Bool) {
        view.capturesSystemKeys = sends
        for (item, key) in hostShortcutItems { item.keyEquivalent = sends ? "" : key }
    }

    /// The VM's view takes Command keys before the menu bar sees them. While the Mac keeps its
    /// shortcuts, the menu gets the first look, and only what it doesn't handle goes to the guest.
    /// The full-screen keys are the Mac's either way. True when the event is the Mac's and isn't dispatched.
    /// Called by `DriverApplication.sendEvent`: the view takes key events in an event monitor
    /// of its own, which can run before any monitor of ours.
    private func takesKeyEvent(_ event: NSEvent) -> Bool {
        guard !isDismissed else { return false }
        // The whole press is the Mac's, in whatever window it ends while the window changes Space.
        if let held = fullScreenKeyHeld, event.keyCode == held {
            if event.type == .keyUp { fullScreenKeyHeld = nil }
            return true
        }
        guard event.window === window else { return false }
        switch event.type {
        case .keyDown where Self.isFullScreenKey(event):
            guard !event.isARepeat else { return false }  // the guest already has this key down
            fullScreenKeyHeld = event.keyCode
            toggleFullScreen()
            return true
        case .keyDown:
            return !view.capturesSystemKeys && event.modifierFlags.contains(.command)
                && NSApplication.shared.mainMenu?.performKeyEquivalent(with: event) == true
        default:
            return false
        }
    }

    /// Ctrl-Cmd-F or Globe-F (the system's full-screen keys). F as the layout types it with
    /// Command, as for menu shortcuts (a layout without Latin letters has Latin ones there).
    private static func isFullScreenKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.shift, .control, .option, .command, .function])
        return (flags == [.control, .command] || flags == .function)
            && event.characters(byApplyingModifiers: .command)?.lowercased() == "f"
    }

    /// Another VM's window may have changed the choice.
    func windowDidBecomeKey(_ notification: Notification) {
        applySystemKeys(Self.sendsSystemKeys)
        applyFollowsWindow(Self.followsWindow)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleSystemKeys(_:)) { item.state = view.capturesSystemKeys ? .on : .off }
        if item.action == #selector(toggleFollowsWindow(_:)) { item.state = view.automaticallyReconfiguresDisplay ? .on : .off }
        return true
    }

    /// The driver has no string catalog; its few menu titles follow the language the bundle was
    /// opened in (its Info.plist declares en and ja), as AppKit's own items do.
    private static func text(_ japanese: String, _ english: String) -> String {
        Bundle.main.preferredLocalizations.first == "ja" ? japanese : english
    }

    var isShown: Bool { window.isVisible }

    /// False once dismissed.
    @discardableResult
    func show() -> Bool {
        guard !isDismissed else { return false }
        hidesAfterFullScreen = false
        let app = NSApplication.shared
        if app.activationPolicy() != .regular { app.setActivationPolicy(.regular) }
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        window.makeFirstResponder(view)
        return true
    }

    /// A full-screen window leaves full screen first and is hidden when it is back.
    func hide() {
        guard isFullScreen else { return finishHiding() }
        hidesAfterFullScreen = true
        if !isChangingFullScreen { window.toggleFullScreen(nil) }
    }

    private func finishHiding() {
        hidesAfterFullScreen = false
        window.orderOut(nil)
        NSApplication.shared.setActivationPolicy(.accessory)
    }

    /// Takes the VM out of the window before the window goes (a stopped VM renders nothing).
    func dismiss() {
        isDismissed = true
        (NSApplication.shared as? DriverApplication)?.keyEventFilter = nil
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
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

/// The driver's application object, so that the display window sees key events before any
/// event monitor does (`sendEvent` runs them).
final class DriverApplication: NSApplication {
    /// True when it took the event, which then isn't dispatched.
    var keyEventFilter: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown || event.type == .keyUp, keyEventFilter?(event) == true { return }
        super.sendEvent(event)
    }
}
