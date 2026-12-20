import Foundation

/// One commit that changed a file.
struct GitCommit: Sendable, Equatable, Identifiable {
    let hash: String
    let shortHash: String
    let author: String
    let date: Date
    let subject: String
    /// The file's path in this commit, relative to the working tree root.
    let path: String
    /// The path before this commit, when the commit renamed or copied the file.
    let previousPath: String?
    let change: GitChange?

    var id: String { hash }
    var displaySubject: String { subject.isEmpty ? String(localized: "(no message)") : subject }
}

struct GitHistoryRequest: Sendable, Equatable {
    let location: GitLocation
    /// Commits wanted. Later pages ask for more rather than skipping, because `--skip` and
    /// `--follow` together skip the wrong commits.
    let limit: Int
    /// Off in partial clones: finding renames needs file contents that may not be on this Mac.
    let followRenames: Bool
}

struct GitHistoryPage: Sendable, Equatable {
    var commits: [GitCommit]
    var hasMore: Bool
    var followsRenames: Bool
}

/// `git log` for one file, newest first.
enum GitHistory {
    static let pageSize = 50
    /// Record separator before each commit, unit separators between fields; the subject is last so
    /// that a stray separator inside it can't shift the other fields.
    static let format = "--format=%x1e%H%x1f%h%x1f%an%x1f%at%x1f%s"

    static func command(_ request: GitHistoryRequest) -> GitCommand {
        var arguments = ["log", "-z", format, "--name-status", "--max-count=\(request.limit + 1)"]
        arguments += request.followRenames ? ["--follow", "-M"] : ["--no-renames"]
        arguments += ["HEAD", "--", request.location.relativePath]
        return GitCommand(arguments: arguments, outputLimit: 2 * 1024 * 1024, timeout: .seconds(15))
    }

    /// `-z --name-status` output: each commit is `\x1e<fields>\0`, then for the followed file
    /// `\n<status>\0<path>\0`, or `<R|C>nnn\0<old>\0<new>\0` for a rename or copy. Merges that
    /// didn't change the file carry no status; they keep the path of the commit after them.
    static func parse(_ data: Data, request: GitHistoryRequest, isTruncated: Bool) -> GitHistoryPage {
        var records = data.split(separator: 0x1E)
        if isTruncated, !records.isEmpty { records.removeLast() }
        var commits: [GitCommit] = []
        var carry = request.location.relativePath
        for record in records {
            guard let end = record.firstIndex(of: 0) else { continue }
            let header = String(decoding: record[..<end], as: UTF8.self)
            let fields = header.split(separator: "\u{1F}", maxSplits: 4, omittingEmptySubsequences: false)
            guard fields.count == 5, let seconds = TimeInterval(fields[3]) else { continue }
            // One newline separates the header from the status; paths may themselves contain newlines.
            var rest = record[record.index(after: end)...]
            if rest.first == 0x0A { rest = rest.dropFirst() }
            let tokens = rest.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }

            var path = carry
            var previous: String?
            var change: GitChange?
            if let status = tokens.first?.first {
                change = GitChange(code: status)
                if status == "R" || status == "C", tokens.count >= 3 {
                    previous = tokens[1]
                    path = tokens[2]
                } else if tokens.count >= 2 {
                    path = tokens[1]
                }
            }
            carry = previous ?? path
            commits.append(GitCommit(
                hash: String(fields[0]), shortHash: String(fields[1]), author: String(fields[2]),
                date: Date(timeIntervalSince1970: seconds), subject: String(fields[4]),
                path: path, previousPath: previous, change: change
            ))
        }
        let hasMore = commits.count > request.limit || isTruncated
        return GitHistoryPage(commits: Array(commits.prefix(request.limit)), hasMore: hasMore, followsRenames: request.followRenames)
    }
}
