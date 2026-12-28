import AppKit
import LimaKit
import SwiftTerm

/// The console's terminal. What it shows comes from the guest, which must not reach the Mac
/// through it: no clipboard (OSC 52), no links opened, no Kitty graphics (they read Mac files).
/// Copying and pasting with the keyboard or the menu don't go through here and work as usual.
final class GuestTerminalView: LocalProcessTerminalView {
    private var filter = GuestTerminalFilter()
    private var guestDelegate: GuestTerminalDelegate?

    override init(frame: CGRect) {
        super.init(frame: frame)
        let delegate = GuestTerminalDelegate(view: self)
        guestDelegate = delegate  // terminalDelegate is weak
        terminalDelegate = delegate
        linkReporting = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: filter(slice)[...])
    }
}

/// Passes on what the terminal needs, and nothing else: SwiftTerm's own answers for the clipboard
/// (`LocalProcessTerminalView`'s, which can't be overridden) and links act on the Mac.
private final class GuestTerminalDelegate: TerminalViewDelegate {
    private weak var view: LocalProcessTerminalView?

    init(view: LocalProcessTerminalView) { self.view = view }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        view?.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }
    func setTerminalTitle(source: TerminalView, title: String) { 
        view?.setTerminalTitle(source: source, title: title.filter { $0 != "\u{7f}" })  // GuestTerminalFilter's
    }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func send(source: TerminalView, data: ArraySlice<UInt8>) { view?.send(source: source, data: data) }
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
}
