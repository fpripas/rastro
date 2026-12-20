import Darwin
import Foundation

/// A Git working tree.
struct GitRepository: Sendable, Equatable {
    /// The working tree root, under the path the user browsed when that leads to the same folder.
    let rootURL: URL
    let gitDirectory: URL
    let commonDirectory: URL
    /// The enclosing repository's working tree when this one is a submodule.
    let superprojectURL: URL?

    var name: String { rootURL.pathKey == "/" ? "/" : rootURL.lastPathComponent }
    /// A worktree made with `git worktree add` keeps its own Git directory inside the main one.
    var isLinkedWorktree: Bool { gitDirectory.pathKey != commonDirectory.pathKey }
    /// For a linked worktree, the main working tree (when its Git directory is a usual `.git` folder).
    var mainWorktreeURL: URL? {
        guard isLinkedWorktree, commonDirectory.lastPathComponent == ".git" else { return nil }
        return commonDirectory.deletingLastPathComponent()
    }
}

/// Where an item sits inside a working tree.
struct GitLocation: Sendable, Equatable {
    let repository: GitRepository
    /// Relative to the working tree root, slash-separated and not quoted; "." for the root itself.
    let relativePath: String
    /// A real folder (not a file or a symbolic link).
    let isFolder: Bool
}

enum RepositoryResolution: Sendable, Equatable {
    /// Not inside any working tree.
    case outside
    /// Inside a `.git` folder or a bare repository: Git metadata, not project files.
    case gitDirectory
    /// Git's safe.directory protection refused the repository (another user owns it).
    case untrusted
    case failed(String)
    case inside(GitLocation)
}

/// Finds the nearest working tree for an item with `git rev-parse`, which handles `.git` files,
/// linked worktrees, submodules and nested repositories exactly as Git itself does.
enum RepositoryResolver {
    static let command = GitCommand(
        arguments: [
            "rev-parse", "--is-inside-git-dir", "--is-inside-work-tree", "--is-bare-repository",
            "--path-format=absolute", "--git-dir", "--git-common-dir", "--show-toplevel", "--show-prefix",
            "--show-superproject-working-tree",
        ],
        outputLimit: 64 * 1024,
        timeout: .seconds(5)
    )

    /// The folder Git starts from: the item itself when it is a real folder, otherwise the folder
    /// that contains it. A symbolic link is described as an entry of its folder, wherever it points.
    /// Blocking (one lstat).
    static func startingFolder(for url: URL) -> (folder: URL, isItem: Bool) {
        var info = stat()
        if lstat(url.pathKey, &info) == 0, info.st_mode & S_IFMT == S_IFDIR {
            return (url.normalizedFileURL, true)
        }
        return (url.normalizedFileURL.deletingLastPathComponent(), false)
    }

    static func resolve(_ url: URL, runner: GitRunner) async throws(GitError) -> RepositoryResolution {
        let (folder, isItem) = startingFolder(for: url)
        let output = try await runner.run(command, in: folder)
        return parse(output, folder: folder, item: url, itemIsFolder: isItem)
    }

    static func parse(_ output: GitOutput, folder: URL, item: URL, itemIsFolder: Bool) -> RepositoryResolution {
        var lines = output.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }

        guard output.succeeded else {
            if lines.first == "true" { return .gitDirectory }
            if output.stderr.contains("dubious ownership") { return .untrusted }
            if output.stderr.contains("not a git repository (or any") { return .outside }
            return .failed(output.errorSummary)
        }
        guard lines.count >= 7 else { return .failed(String(localized: "Unexpected output from git rev-parse.")) }
        if lines[0] == "true" || lines[2] == "true" { return .gitDirectory }
        guard lines[1] == "true" else { return .outside }

        let topLevel = lines[5]
        let prefix = lines[6]
        let superproject = lines.count > 7 && !lines[7].isEmpty ? URL(filePath: lines[7], directoryHint: .isDirectory) : nil
        let repository = GitRepository(
            rootURL: logicalRoot(folder: folder, prefix: prefix, topLevel: topLevel),
            gitDirectory: URL(filePath: lines[3], directoryHint: .isDirectory),
            commonDirectory: URL(filePath: lines[4], directoryHint: .isDirectory),
            superprojectURL: superproject
        )
        let path = relativePath(prefix: prefix, item: item, itemIsFolder: itemIsFolder)
        return .inside(GitLocation(repository: repository, relativePath: path, isFolder: itemIsFolder))
    }

    /// Git reports the root by its physical path (/private/tmp rather than /tmp, link targets rather
    /// than links). Walk up from the folder as browsed instead, and keep that path when it leads to the
    /// same place; otherwise (a link inside the tree was followed) use Git's.
    static func logicalRoot(folder: URL, prefix: String, topLevel: String) -> URL {
        var candidate = folder.normalizedFileURL
        for _ in prefix.split(separator: "/") { candidate = candidate.deletingLastPathComponent() }
        if let physical = PathFormatting.physicalPath(candidate.pathKey), physical == PathFormatting.physicalPath(topLevel) {
            return URL(filePath: candidate.pathKey, directoryHint: .isDirectory)
        }
        return URL(filePath: topLevel, directoryHint: .isDirectory)
    }

    /// `prefix` is the starting folder relative to the root, with a trailing slash ("" at the root).
    /// Composed (NFC) like the paths Git records on macOS.
    static func relativePath(prefix: String, item: URL, itemIsFolder: Bool) -> String {
        let folderPath = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
        let path: String
        if itemIsFolder {
            path = folderPath.isEmpty ? "." : folderPath
        } else {
            let name = item.normalizedFileURL.lastPathComponent
            path = folderPath.isEmpty ? name : folderPath + "/" + name
        }
        return path.precomposedStringWithCanonicalMapping
    }
}

/// Recognizes repository roots from the filesystem alone, for the navigation pane. Runs no Git.
enum GitRootMarker {
    /// True when the folder holds a `.git` folder with a HEAD file, or a `.git` file (linked
    /// worktrees and submodules). At most two stats. Blocking.
    static func isRepositoryRoot(folderPath: String) -> Bool {
        let marker = (folderPath.hasSuffix("/") ? folderPath : folderPath + "/") + ".git"
        var info = stat()
        guard lstat(marker, &info) == 0 else { return false }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return true
        case S_IFDIR: return lstat(marker + "/HEAD", &info) == 0
        default: return false
        }
    }

    /// True when the folder or one of its ancestors is a repository root. Used only to explain
    /// missing Git details when Git itself can't run. Blocking.
    static func isInsideRepository(_ folder: URL) -> Bool {
        var current = folder.normalizedFileURL
        for _ in 0..<256 {
            if isRepositoryRoot(folderPath: current.pathKey) { return true }
            if current.pathKey == "/" { return false }
            current = current.deletingLastPathComponent()
        }
        return false
    }
}
