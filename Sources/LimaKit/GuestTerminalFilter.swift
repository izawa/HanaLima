/// Keeps the console's terminal emulator (SwiftTerm) from seeing APC sequences in a guest's output.
/// Its one use of them, Kitty graphics, reads and deletes Mac files named by the guest, and it has
/// no switch for that. APC starts with `ESC _`, or with a bare 0x9F while another sequence is open;
/// the same byte is part of ordinary UTF-8 text (ß), so it can't just be dropped.
public struct GuestTerminalFilter: Sendable {
    private var afterEscape = false
    private var afterC1 = false

    public init() {}

    /// The output to show for the next chunk. State carries over: a sequence may span chunks.
    public mutating func callAsFunction(_ bytes: some Sequence<UInt8>) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.underestimatedCount)
        for byte in bytes {
            switch byte {
            case 0x1b:
                afterEscape = true
                afterC1 = false
                out.append(byte)
            case ..<0x20:  // controls leave the parser where it is: even CAN, right after ESC
                out.append(byte)
            default:
                if afterEscape, byte == UInt8(ascii: "_") {
                    out.append(UInt8(ascii: "^"))  // PM: ignored up to its end, as an APC should be
                } else {
                    // DEL as the first byte of an APC makes it one nobody knows, not graphics (G).
                    // In text it is ignored; a title keeps it (GuestTerminalView removes it).
                    if afterC1, byte == UInt8(ascii: "G") { out.append(0x7f) }
                    out.append(byte)
                }
                if byte != 0x7f { afterEscape = false }  // DEL after ESC is ignored
                afterC1 = byte == 0x9f
            }
        }
        return out
    }
}
