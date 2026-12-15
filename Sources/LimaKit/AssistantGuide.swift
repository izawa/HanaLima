import Foundation

/// Where the entry file for users' AI assistants (`ASSISTANTS.md`, docs/25) is for a given build.
///
/// A released build names the file at its own tag, so the assistant reads the material that
/// matches the app. Anything else (an unsigned or development build, a version whose tag
/// predates the file, a version that doesn't parse) names the file on `main`.
public enum AssistantGuide {
    /// The first version whose tag has `ASSISTANTS.md` (v0.23.0 has `llms.txt` instead).
    public static let firstTaggedVersion = AppUpdate.Version("0.24.0")!

    /// `main`, or the tag `v<version>`.
    public static func ref(version: String, released: Bool) -> String {
        guard released, let parsed = AppUpdate.Version(version), parsed >= firstTaggedVersion else { return "main" }
        return "v\(parsed)"
    }

    public static func entryURL(version: String, released: Bool) -> URL {
        URL(string: "https://raw.githubusercontent.com/\(AppUpdate.repository)/")!
            .appending(path: ref(version: version, released: released))
            .appending(path: "ASSISTANTS.md")
    }
}
