import Foundation

/// What the middle panel shows instead of the working copy.
struct GitRevisionRequest: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        /// The file as it was in the commit.
        case file
        /// What the commit changed in the file.
        case changes
    }

    /// The working-copy file the revision belongs to.
    let target: URL
    let location: GitLocation
    /// nil for local changes: the working copy compared with the last commit.
    let commit: GitCommit?
    var kind: Kind
    /// Settings that switch the repository's filter drivers off, needed to compare the working copy.
    var filterOverrides: [String]?
    /// Older versions may not be on this Mac, and are never downloaded.
    var isPartialClone = false

    var isLocalChanges: Bool { commit == nil }
}

enum DiffLineKind: Sendable, Equatable {
    case header, hunk, added, removed, context, note
}

/// A unified diff, ready to show: the text and each line's kind and UTF-16 range in it.
struct DiffPreview: Sendable, Identifiable {
    struct Line: Sendable, Equatable {
        let kind: DiffLineKind
        let range: NSRange
    }

    let id = UUID()
    let text: String
    let lines: [Line]
    let isTruncated: Bool

    var isEmpty: Bool { text.isEmpty }
    var addedCount: Int { lines.lazy.filter { $0.kind == .added }.count }
    var removedCount: Int { lines.lazy.filter { $0.kind == .removed }.count }

    init(text: String, isTruncated: Bool) {
        self.text = text
        self.isTruncated = isTruncated
        var lines: [Line] = []
        var inHeader = false
        var offset = 0
        text.enumerateLines { line, _ in
            let length = (line as NSString).length
            let kind: DiffLineKind
            if line.hasPrefix("diff --git ") {
                inHeader = true
                kind = .header
            } else if line.hasPrefix("@@") {
                inHeader = false
                kind = .hunk
            } else if inHeader {
                kind = line.hasPrefix("Binary files ") ? .note : .header
            } else if line.hasPrefix("+") {
                kind = .added
            } else if line.hasPrefix("-") {
                kind = .removed
            } else if line.hasPrefix("\\") {
                kind = .note
            } else {
                kind = .context
            }
            lines.append(Line(kind: kind, range: NSRange(location: offset, length: length)))
            offset += length + 1
        }
        self.lines = lines
    }
}

enum GitRevisionContent: Sendable {
    case file(PreviewContent)
    case diff(DiffPreview)
    case unavailable(String)
}

enum GitRevision {
    static let diffLimit = 2 * 1024 * 1024

    /// `cat-file` reads the committed bytes: no filters, no line-ending conversion.
    static func fileCommand(_ commit: GitCommit, limit: Int) -> GitCommand {
        GitCommand(arguments: ["cat-file", "blob", "\(commit.hash):\(commit.path)"], outputLimit: limit, timeout: .seconds(10))
    }

    static func sizeCommand(_ commit: GitCommit) -> GitCommand {
        GitCommand(arguments: ["cat-file", "-s", "\(commit.hash):\(commit.path)"], outputLimit: 64, timeout: .seconds(5))
    }

    /// What one commit changed in the file, against its first parent for merges, following a rename.
    static func commitDiffCommand(_ commit: GitCommit) -> GitCommand {
        var paths = [commit.path]
        if let previous = commit.previousPath, previous != commit.path { paths.append(previous) }
        return GitCommand(
            arguments: ["show", "--format=", "-M", "--diff-merges=first-parent", commit.hash, "--"] + paths,
            outputLimit: diffLimit, timeout: .seconds(10)
        )
    }

    /// The working copy against the last commit (staged and unstaged changes together).
    static func localDiffCommand(_ location: GitLocation) -> GitCommand {
        GitCommand(arguments: ["diff", "HEAD", "--", location.relativePath], outputLimit: diffLimit, timeout: .seconds(10))
    }
}
