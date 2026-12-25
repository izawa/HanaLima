import Foundation

public enum ShellWord {
    /// `s` as one single-quoted word for sh. Escaped by scalar: a quote followed by a combining
    /// mark is one Character to Swift (and so missed by `replacingOccurrences`) but still ends the
    /// quoting for sh.
    public static func quoted(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            if scalar == "'" { out.append(contentsOf: "'\\''".unicodeScalars) } else { out.append(scalar) }
        }
        return "'" + String(out) + "'"
    }
}
