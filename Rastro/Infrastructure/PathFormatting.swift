import Foundation

enum PathFormatting {
    /// The plain absolute path for a file URL: no percent-encoding, no trailing slash
    /// (except for "/"), symbolic links left as browsed, not shell-quoted.
    static func absolutePath(of url: URL) -> String {
        normalize(url.path(percentEncoded: false))
    }

    /// Lexically removes "." and ".." components and duplicate or trailing slashes.
    ///
    /// Deliberately not `URL.standardizedFileURL`: that also strips a leading "/private" when the
    /// shortened path exists, so the same folder would be reported differently depending on
    /// whether an item inside it exists. Nothing here touches the filesystem.
    static func normalize(_ path: String) -> String {
        var components: [Substring] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".": continue
            case "..": if !components.isEmpty { components.removeLast() }
            default: components.append(component)
            }
        }
        return "/" + components.joined(separator: "/")
    }

    /// A shorter form for display only, with the home folder written as "~".
    static func abbreviatedPath(of url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let path = absolutePath(of: url)
        let homePath = absolutePath(of: home)
        if path == homePath { return "~" }
        if homePath != "/", path.hasPrefix(homePath + "/") {
            return "~" + path.dropFirst(homePath.count)
        }
        return path
    }
}

extension URL {
    /// Canonical string identity for comparing file URLs regardless of a trailing slash.
    var pathKey: String { PathFormatting.absolutePath(of: self) }

    /// The same location as a URL built from its normalized path.
    var normalizedFileURL: URL { URL(filePath: pathKey) }

    /// True when `self` is `ancestor` or lies inside it, compared by path components.
    func isDescendant(of ancestor: URL) -> Bool {
        let mine = pathKey.split(separator: "/")
        let theirs = ancestor.pathKey.split(separator: "/")
        return mine.count >= theirs.count && Array(mine.prefix(theirs.count)) == theirs
    }
}
