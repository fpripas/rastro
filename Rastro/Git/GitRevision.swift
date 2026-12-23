import Darwin
import Foundation

/// What the middle panel shows instead of the working copy.
struct GitRevisionRequest: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        /// The whole file as it was in the commit, with what the commit changed marked.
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
    /// Older versions may not be on this Mac, and are never downloaded.
    var isPartialClone = false

    var isLocalChanges: Bool { commit == nil }
}

/// A unified diff reduced to what changed: the file's lines with their old and new line numbers,
/// a separator where unchanged lines are skipped, and short notes in Rastro's own words. Git's
/// headers and hunk lines are read for positions but never shown.
struct DiffPreview: Sendable, Identifiable {
    enum Kind: Sendable, Equatable {
        case context, added, removed
        /// Unchanged lines that aren't shown; the row's text is empty.
        case gap
        /// A rename, mode change, binary change or missing final newline.
        case note
    }

    struct Row: Sendable, Equatable {
        let kind: Kind
        var oldLine: Int?
        var newLine: Int?
        /// For gaps: how many unchanged lines are skipped, when Git says.
        var skipped: Int?
        /// UTF-16 range of the row's text in `text`, without the newline.
        var range: NSRange
    }

    let id = UUID()
    /// Only the rows' own text, one row per line: what Copy puts on the pasteboard.
    let text: String
    let rows: [Row]
    let isTruncated: Bool
    /// The largest line number shown, for the width of the gutter.
    let largestLineNumber: Int
    /// Every line of the file is here, not only those near a change.
    private(set) var isWholeFile = false
    /// Syntax colors for the file's own lines, in `text`; only for a whole file.
    private(set) var syntax: [SyntaxToken] = []

    var isEmpty: Bool { rows.isEmpty }
    var addedCount: Int { rows.lazy.filter { $0.kind == .added }.count }
    var removedCount: Int { rows.lazy.filter { $0.kind == .removed }.count }

    init(text source: String, isTruncated: Bool) {
        var parser = DiffParser()
        // Git delimits records with LF. CR and Unicode line separators are file content.
        var source = source
        source.withUTF8 { bytes in
            guard var start = bytes.baseAddress else { return }
            let end = start + bytes.count
            while let separator = memchr(start, 0x0A, end - start) {
                let lf = UnsafePointer(separator.assumingMemoryBound(to: UInt8.self))
                let line = UnsafeBufferPointer(start: start, count: lf - start)
                parser.read(String(decoding: line, as: UTF8.self))
                start = lf + 1
            }
            if start < end {
                let line = UnsafeBufferPointer(start: start, count: end - start)
                parser.read(String(decoding: line, as: UTF8.self))
            }
        }
        parser.finishFile()
        if isTruncated {
            let limit = ByteCountFormatter.string(fromByteCount: Int64(GitRevision.diffLimit), countStyle: .file)
            parser.append(.note, String(localized: "Changes past the first \(limit) aren’t shown."))
        }
        text = parser.text
        rows = parser.rows
        largestLineNumber = parser.largestLineNumber
        self.isTruncated = isTruncated
    }

    /// A diff made with every unchanged line in it, as the whole of `file`. nil when it changes no
    /// lines, or when its lines aren't exactly the file's (an encoding other than UTF-8, say), so
    /// that what is shown is always the file as committed.
    init?(wholeFile source: String, of file: TextPreview) {
        self.init(text: source, isTruncated: false)
        guard rows.contains(where: { $0.kind == .added || $0.kind == .removed }) else { return nil }
        let shown = Array(text.utf16)
        let expected = Array(file.text.utf16)
        var position = 0
        var token = 0
        var tokens: [SyntaxToken] = []
        for row in rows where row.kind == .context || row.kind == .added {
            var range = row.range
            // A byte order mark is part of the first line for Git, and not of the decoded text.
            if row.newLine == 1, range.length > 0, shown[range.location] == 0xFEFF, expected.first != 0xFEFF {
                range = NSRange(location: range.location + 1, length: range.length - 1)
            }
            let end = position + range.length
            guard end <= expected.count, shown[range.location..<NSMaxRange(range)] == expected[position..<end] else { return nil }
            // The file's colors, moved to where its lines are among the removed ones.
            while token < file.syntax.count, NSMaxRange(file.syntax[token].range) <= position { token += 1 }
            var next = token
            while next < file.syntax.count, file.syntax[next].range.location < end {
                let part = NSIntersectionRange(file.syntax[next].range, NSRange(location: position, length: range.length))
                if part.length > 0 {
                    tokens.append(SyntaxToken(range: NSRange(location: part.location - position + range.location, length: part.length),
                                              kind: file.syntax[next].kind))
                }
                next += 1
            }
            position = end
            if position < expected.count {
                guard expected[position] == 0x0A else { return nil }
                position += 1
            }
        }
        guard position == expected.count else { return nil }
        isWholeFile = true
        syntax = tokens
    }
}

/// Reads `git diff` / `git show` output line by line into `DiffPreview` rows.
private struct DiffParser {
    var text = ""
    var rows: [DiffPreview.Row] = []
    var largestLineNumber = 0

    private var offset = 0
    private var inHeader = false
    private var header = Header()
    /// Line numbers of the next old and new lines in the current hunk; nil before the first hunk.
    private var oldLine: Int?
    private var newLine: Int?
    /// The first old line not yet accounted for, to count the lines skipped between hunks.
    private var nextOldLine = 1

    private struct Header {
        var renamedFrom: String?
        var oldMode: String?
        var newMode: String?
        var isNewFile = false
        var isDeletedFile = false
        var isBinary = false
        var sawHunk = false
        var notesWritten = false
    }

    mutating func read(_ line: String) {
        if line.hasPrefix("diff --git ") {
            finishFile()
            inHeader = true
            header = Header()
            oldLine = nil
            newLine = nil
            nextOldLine = 1
            return
        }
        if line.hasPrefix("@@") {
            inHeader = false
            writeHeaderNotes()
            header.sawHunk = true
            startHunk(line)
            return
        }
        if inHeader {
            readHeader(line)
            return
        }
        switch line.first {
        case "+":
            append(.added, line.dropFirst(), new: newLine)
            newLine = newLine.map { $0 + 1 }
        case "-":
            append(.removed, line.dropFirst(), old: oldLine)
            oldLine = oldLine.map { $0 + 1 }
            if let oldLine { nextOldLine = oldLine }
        case "\\":
            append(.note, String(localized: "No newline at end of file"))
        default:
            append(.context, line.isEmpty ? line[...] : line.dropFirst(), old: oldLine, new: newLine)
            oldLine = oldLine.map { $0 + 1 }
            newLine = newLine.map { $0 + 1 }
            if let oldLine { nextOldLine = oldLine }
        }
    }

    /// Notes for a file whose header said something the rows won't show.
    mutating func finishFile() {
        guard !header.notesWritten else { return }
        writeHeaderNotes()
        guard !header.sawHunk, !header.isBinary else { return }
        if header.isNewFile {
            append(.note, String(localized: "Empty file added"))
        } else if header.isDeletedFile {
            append(.note, String(localized: "Empty file deleted"))
        }
    }

    mutating func append(_ kind: DiffPreview.Kind, _ note: String) {
        append(kind, note[...])
    }

    mutating func append(_ kind: DiffPreview.Kind, _ content: Substring = "", old: Int? = nil, new: Int? = nil, skipped: Int? = nil) {
        if !rows.isEmpty {
            text.append("\n")
            offset += 1
        }
        let length = content.utf16.count
        text.append(contentsOf: content)
        rows.append(DiffPreview.Row(kind: kind, oldLine: old, newLine: new, skipped: skipped, range: NSRange(location: offset, length: length)))
        offset += length
        largestLineNumber = max(largestLineNumber, old ?? 0, new ?? 0)
    }

    private mutating func readHeader(_ line: String) {
        if line.hasPrefix("rename from ") || line.hasPrefix("copy from ") {
            header.renamedFrom = String(line.drop { $0 != " " }.dropFirst().drop { $0 != " " }.dropFirst())
        } else if line.hasPrefix("old mode ") {
            header.oldMode = String(line.dropFirst("old mode ".count))
        } else if line.hasPrefix("new mode ") {
            header.newMode = String(line.dropFirst("new mode ".count))
        } else if line.hasPrefix("new file mode ") {
            header.isNewFile = true
        } else if line.hasPrefix("deleted file mode ") {
            header.isDeletedFile = true
        } else if line.hasPrefix("Binary files ") || line.hasPrefix("GIT binary patch") {
            header.isBinary = true
        }
    }

    private mutating func writeHeaderNotes() {
        guard !header.notesWritten else { return }
        header.notesWritten = true
        if let from = header.renamedFrom {
            append(.note, String(localized: "Renamed from \(from)"))
        }
        if let old = header.oldMode, let new = header.newMode {
            append(.note, String(localized: "Mode changed from \(old) to \(new)"))
        }
        if header.isBinary {
            append(.note, header.isNewFile ? String(localized: "Binary file added")
                : header.isDeletedFile ? String(localized: "Binary file deleted") : String(localized: "Binary file changed"))
        }
    }

    /// `@@ -oldStart[,oldCount] +newStart[,newCount] @@ context`. A count of zero means the hunk
    /// sits after line `start`, so its first line number is `start + 1`.
    private mutating func startHunk(_ line: String) {
        guard let ranges = Self.hunkRanges(line) else {
            append(.gap)
            oldLine = nil
            newLine = nil
            return
        }
        let firstOld = ranges.oldCount == 0 ? ranges.oldStart + 1 : ranges.oldStart
        let firstNew = ranges.newCount == 0 ? ranges.newStart + 1 : ranges.newStart
        let skipped = firstOld - nextOldLine
        if skipped > 0 {
            append(.gap, skipped: skipped)
        }
        oldLine = firstOld
        newLine = firstNew
        nextOldLine = firstOld
    }

    static func hunkRanges(_ line: String) -> (oldStart: Int, oldCount: Int, newStart: Int, newCount: Int)? {
        let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard parts.count >= 3, parts[0] == "@@", parts[1].first == "-", parts[2].first == "+",
              let old = range(parts[1].dropFirst()), let new = range(parts[2].dropFirst())
        else { return nil }
        return (old.start, old.count, new.start, new.count)
    }

    private static func range(_ text: Substring) -> (start: Int, count: Int)? {
        let numbers = text.split(separator: ",", omittingEmptySubsequences: false)
        guard let start = Int(numbers[0]), start >= 0 else { return nil }
        guard numbers.count > 1 else { return (start, 1) }
        guard numbers.count == 2, let count = Int(numbers[1]), count >= 0 else { return nil }
        return (start, count)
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
    /// With `wholeFile`, every unchanged line comes along.
    static func commitDiffCommand(_ commit: GitCommit, wholeFile: Bool = false) -> GitCommand {
        var paths = [commit.path]
        if let previous = commit.previousPath, previous != commit.path { paths.append(previous) }
        return GitCommand(
            arguments: ["show", "--format=", "-M", "--diff-merges=first-parent"] + (wholeFile ? ["--unified=100000000"] : [])
                + [commit.hash, "--"] + paths,
            // Room for a file at the text limit, its line markers and as much removed text.
            outputLimit: wholeFile ? 4 * diffLimit : diffLimit, timeout: .seconds(10)
        )
    }

    /// The working copy against the last commit (staged and unstaged changes together).
    static func localDiffCommand(_ location: GitLocation) -> GitCommand {
        GitCommand(arguments: ["diff", "HEAD", "--", location.relativePath], outputLimit: diffLimit, timeout: .seconds(10))
    }
}
