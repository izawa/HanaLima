import Foundation

/// The output of several guests in one answer. Every line a guest wrote starts with "| ", so it can't
/// pass for the heading of another VM, nor for anything HanaLima says.
public enum GuestOutput {
    public static func text(_ parts: [(vm: String, output: String)]) -> String {
        parts.map { part in
            // Scalars: a line break followed by a combining character is still one to a reader. An
            // output ends with a line break, which starts no line.
            var lines = part.output.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars
                .split(omittingEmptySubsequences: false) { CharacterSet.newlines.contains($0) }.map { "| " + String($0) }
            if lines.last == "| " { lines.removeLast() }
            return (["--- \(part.vm)" + (lines.isEmpty ? " (no output)" : "")] + lines).joined(separator: "\n")
        }.joined(separator: "\n")
    }
}
