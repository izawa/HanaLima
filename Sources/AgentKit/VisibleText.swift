/// Text from an MCP client as a person must see it to judge it: characters that show as nothing,
/// or that change how the rest shows, are written out.
public enum VisibleText {
    /// `text` with control, format and invisible characters as "‹U+202E›"; line breaks and tabs stay.
    public static func escaped(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\t" || !isHidden(scalar) { out.append(scalar) } else {
                let hex = String(scalar.value, radix: 16, uppercase: true)
                out.append(contentsOf: "‹U+\(String(repeating: "0", count: max(0, 4 - hex.count)))\(hex)›".unicodeScalars)
            }
        }
        return String(out)
    }

    /// `escaped`, with runs of more than two blank lines replaced by `blanks(count)`, so that they
    /// can't push the rest out of sight.
    public static func script(_ text: String, blanks: (Int) -> String) -> String {
        var out: [String] = [], run: [Substring] = []
        func flush() {
            out += run.count > 2 ? [blanks(run.count)] : run.map(String.init)
            run = []
        }
        for line in escaped(text).split(separator: "\n", omittingEmptySubsequences: false) {
            if line.allSatisfy(\.isWhitespace) { run.append(line) } else { flush(); out.append(String(line)) }
        }
        flush()
        return out.joined(separator: "\n")
    }

    /// One line with nothing hidden in it.
    public static func isPlainLine(_ text: String) -> Bool { !text.unicodeScalars.contains(where: isHidden) }

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned: true
        default: scalar.properties.isDefaultIgnorableCodePoint
        }
    }
}
