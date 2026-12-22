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
    private static let pathOptions = ["--git-dir", "--git-common-dir", "--show-toplevel", "--show-prefix", "--show-superproject-working-tree"]

    static let command = GitCommand(
        arguments: [
            "rev-parse", "--is-inside-git-dir", "--is-inside-work-tree", "--is-bare-repository",
            "--path-format=absolute",
        ] + pathOptions,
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
        if let resolution = parse(output, folder: folder, item: url, itemIsFolder: isItem) { return resolution }

        // Combined output can't distinguish an embedded LF from the optional superproject line.
        // On that uncommon path, query each field on its own and remove only Git's terminator.
        var paths: [String] = []
        for option in pathOptions {
            let query = GitCommand(arguments: ["rev-parse", "--path-format=absolute", option],
                                   outputLimit: command.outputLimit, timeout: command.timeout)
            let result = try await runner.run(query, in: folder)
            guard result.exitStatus == 0, !result.isTruncated else { return .failed(result.errorSummary) }
            if result.stdout.isEmpty, option == "--show-superproject-working-tree" {
                paths.append("")
            } else {
                guard result.stdout.last == 0x0A, let path = String(data: result.stdout.dropLast(), encoding: .utf8) else {
                    return unexpectedOutput
                }
                paths.append(path)
            }
        }
        // A repository can change between checks. Reject mixed results if they no longer
        // reproduce the original output.
        let reportedPaths = paths.last == "" ? paths.dropLast() : paths[...]
        let reconstructed = "false\ntrue\nfalse\n" + reportedPaths.joined(separator: "\n") + "\n"
        guard output.stdout == Data(reconstructed.utf8) else { return unexpectedOutput }
        return location(paths, folder: folder, item: url, itemIsFolder: isItem)
    }

    /// Returns nil when the path fields need to be queried separately.
    static func parse(_ output: GitOutput, folder: URL, item: URL, itemIsFolder: Bool) -> RepositoryResolution? {
        let lines = output.stdout.split(separator: 0x0A, omittingEmptySubsequences: false)
        let trueValue = Data("true".utf8)
        let falseValue = Data("false".utf8)
        guard !output.isTruncated else { return unexpectedOutput }
        guard output.exitStatus == 0 else {
            if lines.first == trueValue { return .gitDirectory }
            if output.stderr.contains("dubious ownership") { return .untrusted }
            if output.stderr.contains("not a git repository (or any") { return .outside }
            return .failed(output.errorSummary)
        }
        guard lines.count >= 8, lines.last?.isEmpty == true,
              lines.prefix(3).allSatisfy({ $0 == trueValue || $0 == falseValue }) else { return unexpectedOutput }
        if lines[0] == trueValue || lines[2] == trueValue { return .gitDirectory }
        guard lines[1] == trueValue else { return .outside }
        guard lines.count == 8 else { return nil }
        let paths = lines.dropFirst(3).dropLast().compactMap { String(data: $0, encoding: .utf8) }
        guard paths.count == 4 else { return unexpectedOutput }
        return location(paths, folder: folder, item: item, itemIsFolder: itemIsFolder)
    }

    private static var unexpectedOutput: RepositoryResolution {
        .failed(String(localized: "Unexpected output from git rev-parse."))
    }

    private static func location(_ paths: [String], folder: URL, item: URL, itemIsFolder: Bool) -> RepositoryResolution {
        let topLevel = paths[2]
        let prefix = paths[3]
        let superprojectPath = paths.count == 5 ? paths[4] : ""
        guard paths.prefix(3).allSatisfy({ $0.hasPrefix("/") }),
              prefix.isEmpty || prefix.hasSuffix("/"),
              superprojectPath.isEmpty || superprojectPath.hasPrefix("/") else { return unexpectedOutput }
        let superproject = superprojectPath.isEmpty ? nil : URL(filePath: superprojectPath, directoryHint: .isDirectory)
        let repository = GitRepository(
            rootURL: logicalRoot(folder: folder, prefix: prefix, topLevel: topLevel),
            gitDirectory: URL(filePath: paths[0], directoryHint: .isDirectory),
            commonDirectory: URL(filePath: paths[1], directoryHint: .isDirectory),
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
