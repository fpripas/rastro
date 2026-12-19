import Foundation

/// Interprets what the user types into Go to Folder.
enum PathInput {
    /// Accepts absolute paths, "~" and "~/…", file:// URLs, and paths relative to `base`.
    /// Returns nil for empty input. Never touches the filesystem.
    static func resolve(_ input: String, relativeTo base: URL?, home: URL) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if text.hasPrefix("file://"), let url = URL(string: text), url.isFileURL {
            return url.normalizedFileURL
        }
        if text == "~" {
            return home.normalizedFileURL
        }
        if text.hasPrefix("~/") {
            text.removeFirst(2)
            return home.appending(path: text).normalizedFileURL
        }
        if text.hasPrefix("/") {
            return URL(filePath: text).normalizedFileURL
        }
        return (base ?? home).appending(path: text).normalizedFileURL
    }
}
