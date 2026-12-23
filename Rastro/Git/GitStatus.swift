import Foundation

/// The checked-out branch, from the `# branch.*` headers of `git status --porcelain=v2 --branch`.
struct GitBranch: Sendable, Equatable {
    enum Head: Sendable, Equatable {
        case branch(String)
        case detached
    }

    var head: Head
    /// The checked-out commit; nil before the first commit (an unborn branch).
    var commit: String?
    /// Configured upstream, such as `origin/main`. Ahead and behind compare local refs only: Rastro
    /// never fetches, so they are as of the last fetch.
    var upstream: String?
    var ahead: Int?
    var behind: Int?

    var shortCommit: String? { commit.map { String($0.prefix(7)) } }
}

enum GitChange: Sendable, Equatable {
    case modified, added, deleted, renamed, copied, typeChanged

    init?(code: Character) {
        switch code {
        case "M": self = .modified
        case "A": self = .added
        case "D": self = .deleted
        case "R": self = .renamed
        case "C": self = .copied
        case "T": self = .typeChanged
        default: return nil
        }
    }

    /// Git's own letter for the change.
    var letter: String {
        switch self {
        case .modified: "M"
        case .added: "A"
        case .deleted: "D"
        case .renamed: "R"
        case .copied: "C"
        case .typeChanged: "T"
        }
    }

    var title: String {
        switch self {
        case .modified: String(localized: "Modified")
        case .added: String(localized: "Added")
        case .deleted: String(localized: "Deleted")
        case .renamed: String(localized: "Renamed")
        case .copied: String(localized: "Copied")
        case .typeChanged: String(localized: "Type changed")
        }
    }
}

/// One path reported by `git status --porcelain=v2 -z`.
struct GitStatusEntry: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case changed(staged: GitChange?, unstaged: GitChange?)
        case conflicted
        case untracked
        case ignored
    }

    /// Relative to the working tree root. Folders end with "/".
    let path: String
    let kind: Kind
}

/// The state of one file in its repository.
enum GitFileState: Sendable, Equatable {
    case unmodified
    case untracked
    case ignored
    case conflicted
    case changed(staged: GitChange?, unstaged: GitChange?)

    var title: String {
        switch self {
        case .unmodified: return String(localized: "Unmodified")
        case .untracked: return String(localized: "Untracked")
        case .ignored: return String(localized: "Ignored")
        case .conflicted: return String(localized: "Conflicted")
        case .changed(let staged?, nil) where staged == .deleted:
            return String(localized: "Staged for removal")
        case .changed(let staged?, nil):
            return String(localized: "\(staged.title), staged")
        case .changed(let staged?, _?):
            return String(localized: "\(staged.title), staged, with more changes")
        case .changed(nil, let unstaged?):
            return unstaged.title
        case .changed(nil, nil):
            return String(localized: "Unmodified")
        }
    }

    /// History and diffs exist only for files Git already tracks.
    var isTracked: Bool {
        switch self {
        case .untracked, .ignored: false
        case .changed(let staged, _): staged != .added
        default: true
        }
    }
}

/// Changes below one folder.
struct GitFolderSummary: Sendable, Equatable {
    var changed = 0
    var untracked = 0
    var conflicted = 0
    var isIgnored = false
    var isUntracked = false
    /// Git's output reached its limit, so the counts are lower bounds.
    var isTruncated = false

    var title: String {
        if isIgnored { return String(localized: "Ignored") }
        if isUntracked { return String(localized: "Untracked") }
        if changed == 0 && untracked == 0 && conflicted == 0 { return String(localized: "No changes") }
        let more = isTruncated ? "+" : ""
        var parts: [String] = []
        if conflicted > 0 { parts.append(String(localized: "\(conflicted.formatted())\(more) conflicted")) }
        if changed > 0 { parts.append(String(localized: "\(changed.formatted())\(more) changed")) }
        if untracked > 0 { parts.append(String(localized: "\(untracked.formatted())\(more) untracked")) }
        return parts.joined(separator: ", ")
    }
}

enum GitItemStatus: Sendable, Equatable {
    case file(GitFileState)
    case folder(GitFolderSummary)

    var title: String {
        switch self {
        case .file(let state): state.title
        case .folder(let summary): summary.title
        }
    }
}

/// Parsed `git status --porcelain=v2 -z --branch` output.
struct GitStatusReport: Sendable, Equatable {
    var branch: GitBranch?
    var entries: [GitStatusEntry] = []
    var isTruncated = false

    /// The status command for one item, run from the working tree root. Files list ignored paths
    /// individually; folders don't, so a large ignored folder (node_modules) isn't walked.
    static func command(relativePath: String, isFolder: Bool) -> GitCommand {
        GitCommand(
            arguments: [
                "status", "--porcelain=v2", "-z", "--branch", "--no-renames", "--ignore-submodules=all",
                isFolder ? "--untracked-files=normal" : "--untracked-files=all",
                isFolder ? "--ignored=matching" : "--ignored=traditional",
                "--", relativePath,
            ],
            outputLimit: 4 * 1024 * 1024,
            timeout: .seconds(10)
        )
    }

    static func parse(_ data: Data, isTruncated: Bool) -> GitStatusReport {
        var report = GitStatusReport(isTruncated: isTruncated)
        var branch = GitBranch(head: .detached)
        var sawBranch = false
        var records = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        if isTruncated, !records.isEmpty { records.removeLast() } // possibly cut short
        var index = 0
        while index < records.count {
            let record = records[index]
            index += 1
            guard let kind = record.first else { continue }
            switch kind {
            case "#":
                sawBranch = true
                parseHeader(record, into: &branch)
            case "1":
                let fields = record.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
                guard fields.count == 9 else { continue }
                report.entries.append(GitStatusEntry(path: String(fields[8]), kind: changeKind(fields[1])))
            case "2":
                let fields = record.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
                index += 1 // the original path follows as its own record
                guard fields.count == 10 else { continue }
                report.entries.append(GitStatusEntry(path: String(fields[9]), kind: changeKind(fields[1])))
            case "u":
                let fields = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                guard fields.count == 11 else { continue }
                report.entries.append(GitStatusEntry(path: String(fields[10]), kind: .conflicted))
            case "?":
                report.entries.append(GitStatusEntry(path: String(record.dropFirst(2)), kind: .untracked))
            case "!":
                report.entries.append(GitStatusEntry(path: String(record.dropFirst(2)), kind: .ignored))
            default:
                continue
            }
        }
        report.branch = sawBranch ? branch : nil
        return report
    }

    private static func parseHeader(_ record: String, into branch: inout GitBranch) {
        let parts = record.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return }
        let value = String(parts[2])
        switch parts[1] {
        case "branch.oid": branch.commit = value == "(initial)" ? nil : value
        case "branch.head": branch.head = value == "(detached)" ? .detached : .branch(value)
        case "branch.upstream": branch.upstream = value
        case "branch.ab":
            let counts = value.split(separator: " ")
            if counts.count == 2 {
                branch.ahead = Int(counts[0].dropFirst())
                branch.behind = Int(counts[1].dropFirst())
            }
        default: break
        }
    }

    private static func changeKind(_ xy: Substring) -> GitStatusEntry.Kind {
        let codes = Array(xy)
        guard codes.count == 2 else { return .changed(staged: nil, unstaged: nil) }
        return .changed(staged: GitChange(code: codes[0]), unstaged: GitChange(code: codes[1]))
    }

    /// The state of the item the report was made for.
    func status(for relativePath: String, isFolder: Bool) -> GitItemStatus {
        let path = relativePath.precomposedStringWithCanonicalMapping
        if isFolder {
            var summary = GitFolderSummary(isTruncated: isTruncated)
            let prefix = path == "." ? "" : path + "/"
            for entry in entries {
                let entryPath = entry.path.precomposedStringWithCanonicalMapping
                if !prefix.isEmpty, entryPath == prefix || (entryPath.hasSuffix("/") && prefix.hasPrefix(entryPath)) {
                    // The folder itself (or an enclosing folder) is ignored or untracked as a whole.
                    if entry.kind == .ignored { summary.isIgnored = true }
                    if entry.kind == .untracked { summary.isUntracked = true }
                    continue
                }
                guard entryPath.hasPrefix(prefix) else { continue }
                switch entry.kind {
                case .changed: summary.changed += 1
                case .conflicted: summary.conflicted += 1
                case .untracked: summary.untracked += 1
                case .ignored: break
                }
            }
            return .folder(summary)
        }

        let matches = entries.filter {
            let entryPath = $0.path.precomposedStringWithCanonicalMapping
            // An enclosing folder reported as a whole ("build/") covers the file too.
            return entryPath == path || (entryPath.hasSuffix("/") && path.hasPrefix(entryPath))
        }
        if matches.contains(where: { $0.kind == .conflicted }) { return .file(.conflicted) }
        if let changed = matches.first(where: { if case .changed = $0.kind { true } else { false } }),
           case .changed(let staged, let unstaged) = changed.kind {
            return .file(.changed(staged: staged, unstaged: unstaged))
        }
        if matches.contains(where: { $0.kind == .untracked }) { return .file(.untracked) }
        if matches.contains(where: { $0.kind == .ignored }) { return .file(.ignored) }
        return .file(.unmodified)
    }
}
