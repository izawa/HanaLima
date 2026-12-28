import Foundation
import LimaKit
import SwiftTerm
import Testing

/// Against SwiftTerm's own parser: whatever the guest prints, no Kitty graphics command is run.
/// A command that is run answers, which is how the test sees it.
struct GuestTerminalFilterTests {
    private final class Host: TerminalDelegate {
        var sent: [UInt8] = []
        var title = ""
        func setTerminalTitle(source: Terminal, title: String) { self.title = title }
        func send(source: Terminal, data: ArraySlice<UInt8>) { sent += data }
        var answered: Bool { String(decoding: sent, as: UTF8.self).contains("_G") }
    }

    private static let command = "a=q,i=31,s=1,v=1,f=24;AAAA"

    private func answers(_ chunks: [[UInt8]], filtered: Bool) -> Bool {
        let host = Host()
        let terminal = Terminal(delegate: host)
        var filter = GuestTerminalFilter()
        for chunk in chunks { terminal.feed(byteArray: filtered ? filter(chunk) : chunk) }
        return host.answered
    }

    @Test(arguments: [
        [0x1b, 0x5f, 0x47], [0x1b, 0x00, 0x18, 0x7f, 0x5f, 0x0a, 0x47],  // ESC _ G, with controls between
        [0x1b, 0x5d, 0x9f, 0x47], [0x1b, 0x5b, 0x9f, 0x0d, 0x47], [0x1b, 0x50, 0x71, 0x9f, 0x47],  // 0x9F in OSC, CSI, DCS
        [0x1b, 0x5b, 0x31, 0x3f, 0xc3, 0x9f, 0x47],  // part of valid UTF-8, in a CSI being ignored
    ] as [[UInt8]])
    func kittyGraphicsNeverRun(start: [UInt8]) {
        let bytes = start + Array(Self.command.utf8) + [0x1b, 0x5c]
        #expect(answers([bytes], filtered: false), "SwiftTerm runs it, or the test sees nothing")
        #expect(!answers([bytes], filtered: true))
        #expect(!answers(bytes.map { [$0] }, filtered: true), "one byte at a time")
    }

    @Test func randomSequencesNeverRunThem() {
        var random = SystemRandomNumberGenerator()
        let command = Array(Self.command.utf8)
        let pieces: [[UInt8]] = [
            [0x1b], [0x1b], [0x5f], [0x9f], [0x9f], [0x47], [0x47], [0x47] + command, [0x47] + command, [0x1b, 0x5c], [0x07], [0x9c],
            [0x18], [0x1a], [0x00], [0x0a], [0x1c], [0x7f], [0xc3], [0xe3], [0x9b], [0x90], [0x98], [0x9d], [0x9e], [0x5b], [0x5d], [0x50],
            [0x5e], [0x58], [0x20], [0x3f], [0x3b], [0x31], [0x71], [0x40], [0x6d], Array("日ß".utf8),
        ]
        var ran = 0
        for _ in 0..<10_000 {
            var bytes: [UInt8] = []
            for _ in 0..<Int.random(in: 1...10) { bytes += pieces.randomElement(using: &random)! }
            bytes += [0x47] + command + [0x1b, 0x5c]
            var chunks: [[UInt8]] = [[]]
            for byte in bytes {
                if Int.random(in: 0..<4) == 0 { chunks.append([]) }
                chunks[chunks.count - 1].append(byte)
            }
            if answers(chunks, filtered: false) { ran += 1 }
            if answers(chunks, filtered: true) { Issue.record("ran: \(chunks)"); return }
        }
        #expect(ran > 20, "enough of them run without the filter: \(ran)")
    }

    @Test func textAndOtherSequencesPass() {
        var filter = GuestTerminalFilter()
        let text = "snake_case ß日本語 \u{1b}[31m_G\u{1b}[0m \u{1b}]0;title_ß\u{07}\r\n"
        #expect(filter(text.utf8) == Array(text.utf8))
        let host = Host()
        let terminal = Terminal(delegate: host)
        terminal.feed(byteArray: filter("ßG".utf8))
        #expect(terminal.getLine(row: 0)?.translateToString(trimRight: true) == "ßG")
        terminal.feed(byteArray: filter("\u{1b}]0;ミGit\u{07}x".utf8))
        #expect(host.title.filter { $0 != "\u{7f}" } == "ミGit")
        #expect(terminal.getLine(row: 0)?.translateToString(trimRight: true) == "ßGx")
    }
}
