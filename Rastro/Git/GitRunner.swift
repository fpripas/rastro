import Foundation

enum GitError: Error, Equatable, Sendable {
    /// The command isn't on the read-only allowlist. A programming error, never user input.
    case disallowed(String)
    case launchFailed(String)
    case timedOut
    case cancelled
}

/// One Git invocation, built only by the factories in this module.
struct GitCommand: Sendable, Equatable {
    /// The subcommand and its arguments. Paths always follow a `--` separator.
    let arguments: [String]
    var outputLimit = 1024 * 1024
    var timeout: Duration = .seconds(10)
}

struct GitOutput: Sendable {
    var stdout: Data
    var stderr: String
    var exitStatus: Int32
    var isTruncated: Bool

    var text: String { String(decoding: stdout, as: UTF8.self) }
    /// Git finished normally, or was stopped only because its output reached the command's limit
    /// (stopping it makes the exit status non-zero, but the output read so far is valid).
    var succeeded: Bool { exitStatus == 0 || isTruncated }
    /// The first line of stderr without Git's "fatal: " or "error: " prefix.
    var errorSummary: String {
        let line = stderr.split(separator: "\n").first.map(String.init) ?? ""
        for prefix in ["fatal: ", "error: "] where line.hasPrefix(prefix) {
            return String(line.dropFirst(prefix.count))
        }
        return line
    }
}

/// The rules every Git invocation follows. Rastro only reads: it never writes to a repository,
/// to Git configuration (the user's, the system's or a repository's) or anywhere else.
enum GitSafety {
    /// Read-only subcommands. Anything else is refused before a process starts.
    static let allowedSubcommands: Set<String> = ["rev-parse", "status", "config", "log", "show", "diff", "cat-file"]
    /// Added to every command that can produce a diff, whatever the caller passes: no external
    /// diff programs, no textconv programs, no color codes.
    static let diffSafetyArguments = ["--no-ext-diff", "--no-textconv", "--no-color"]
    static let diffSubcommands: Set<String> = ["log", "show", "diff"]
    /// These commands can consult filters while comparing the working tree.
    static let workingTreeSubcommands: Set<String> = ["status", "diff"]
    /// `git config` may only read: these options, plus one pattern.
    static let configReadOptions: Set<String> = ["--null", "--get-regexp"]

    /// Options that could write files, open editors or pagers, run helpers, or change config.
    /// Checked on every argument before the `--` separator, as a second line of defense behind the
    /// fixed command factories.
    static let forbiddenOptionPrefixes = [
        "--output", "--exec", "--upload-pack", "--receive-pack", "--write", "--edit", "--global",
        "--system", "--local", "--worktree", "--file", "--blob", "--add", "--unset", "--replace",
        "--rename-section", "--remove-section", "--ext-diff", "--textconv", "--filters", "--no-index", "--batch",
        "--follow-symlinks",
        "--open-files-in-pager", "--paginate",
    ]
    /// Short options refused anywhere in a cluster (`-zO`) or with an attached value (`-O/tmp/x`).
    static let forbiddenShortOptions: Set<Character> = ["o", "O", "e", "f"]

    /// Prepended to every command. Command-line configuration outranks every config file, so a
    /// repository's own config can't turn these back on.
    static let globalArguments = [
        "--no-pager",
        "--no-optional-locks",   // never take index.lock or rewrite the index while reading
        "--literal-pathspecs",   // file names are paths, never wildcard or magic patterns
        "-c", "core.fsmonitor=false",
        "-c", "core.untrackedCache=false",
        "-c", "core.hooksPath=/dev/null",
        "-c", "core.pager=cat",
        "-c", "core.quotePath=false",   // show non-ASCII names as they are in diff headers
        "-c", "credential.helper=",
        "-c", "log.showSignature=false",
        "-c", "status.submoduleSummary=false",
        "-c", "color.ui=false",
        "-c", "protocol.allow=never",
    ]

    /// A minimal environment built from scratch. Variables such as GIT_DIR or GIT_CONFIG_* from the
    /// launching process are never passed on.
    static func environment(home: String, inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": home,
            "LANG": "C",
            "LC_ALL": "C",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_ASKPASS": "/usr/bin/false",
            "SSH_ASKPASS": "/usr/bin/false",
            "GIT_OPTIONAL_LOCKS": "0",
            // No network: lazy fetches in partial clones are off, and no transport protocol is allowed.
            "GIT_NO_LAZY_FETCH": "1",
            "GIT_ALLOW_PROTOCOL": "none",
            "GIT_LITERAL_PATHSPECS": "1",
            "GIT_PAGER": "cat",
            "PAGER": "cat",
        ]
        for key in ["USER", "LOGNAME", "TMPDIR", "XDG_CONFIG_HOME"] {
            if let value = inherited[key] { environment[key] = value }
        }
        return environment
    }

    static func validate(_ arguments: [String]) throws(GitError) {
        guard let subcommand = arguments.first, allowedSubcommands.contains(subcommand) else {
            throw .disallowed(arguments.first ?? "")
        }
        for argument in arguments.dropFirst().prefix(while: { $0 != "--" }) where argument.hasPrefix("-") {
            let name = argument.split(separator: "=", maxSplits: 1).first.map(String.init) ?? argument
            let isShortCluster = !name.hasPrefix("--")
            if isShortCluster ? name.dropFirst().contains(where: forbiddenShortOptions.contains)
                : forbiddenOptionPrefixes.contains(where: { name == $0 || name.hasPrefix($0 + "-") }) {
                throw .disallowed(argument)
            }
        }
        if subcommand == "cat-file" {
            // Only raw committed bytes, or their type and size. No filters or conversion.
            guard arguments.count == 3, ["blob", "-s", "-t"].contains(arguments[1]), isObjectPath(arguments[2]) else {
                throw .disallowed(arguments.joined(separator: " "))
            }
        }
        if subcommand == "config" {
            let options = arguments.dropFirst().filter { $0.hasPrefix("-") }
            let values = arguments.dropFirst().filter { !$0.hasPrefix("-") }
            guard options.contains("--get-regexp"), options.allSatisfy(configReadOptions.contains), values.count == 1 else {
                throw .disallowed(arguments.joined(separator: " "))
            }
        }
    }

    /// A full commit hash, a colon, then a path.
    static func isObjectPath(_ argument: String) -> Bool {
        guard let colon = argument.firstIndex(of: ":") else { return false }
        let hash = argument[..<colon]
        return isCommitHash(String(hash))
    }

    static func isCommitHash(_ value: String) -> Bool {
        (value.count == 40 || value.count == 64) && value.allSatisfy(\.isHexDigit)
    }

    /// The arguments as run: diff-capable commands get `diffSafetyArguments` right after the subcommand.
    static func prepared(_ arguments: [String]) -> [String] {
        guard let subcommand = arguments.first, diffSubcommands.contains(subcommand) else { return arguments }
        return [subcommand] + diffSafetyArguments + arguments.dropFirst()
    }

    /// Per-command `-c` settings may only switch filter drivers off.
    static func validate(overrides: [String]) throws(GitError) {
        for override in overrides {
            let parts = override.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].hasPrefix("filter."), !parts[0].contains("\n") else { throw .disallowed(override) }
            let key = parts[0]
            let value = parts[1]
            let allowed = (key.hasSuffix(".clean") || key.hasSuffix(".smudge") || key.hasSuffix(".process")) && value.isEmpty
                || key.hasSuffix(".required") && value == "false"
            guard allowed else { throw .disallowed(override) }
        }
    }
}

/// Process-level enforcement for working-tree comparisons. A repository's config can change
/// between reading the filter names and starting Git, so command-line overrides aren't enough.
enum GitWorkingTreeSandbox {
    static let launcher = URL(filePath: "/usr/bin/sandbox-exec")

    private static let profile = """
    (version 1)
    (allow default)
    (deny file-write*)
    (allow file-write-data (literal "/dev/null"))
    (deny network*)
    (deny process-fork)
    (deny process-exec)
    (allow process-exec (literal (param "RASTRO_GIT_EXECUTABLE")))
    """

    static func arguments(executable: URL, arguments: [String]) -> [String] {
        let path = executable.resolvingSymlinksInPath().path(percentEncoded: false)
        // Pass the path as a profile parameter, outside both the profile source and any shell.
        return ["-p", profile, "-D", "RASTRO_GIT_EXECUTABLE=\(path)", path] + arguments
    }
}

/// Runs allowlisted, read-only Git commands with the safety rules above.
struct GitRunner: Sendable {
    let executable: GitExecutable
    let environment: [String: String]

    init(executable: GitExecutable, environment: [String: String]? = nil) {
        self.executable = executable
        self.environment = environment
            ?? GitSafety.environment(home: FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false))
    }

    func run(_ command: GitCommand, in directory: URL, overrides: [String] = []) async throws(GitError) -> GitOutput {
        try GitSafety.validate(command.arguments)
        try GitSafety.validate(overrides: overrides)
        let needsSandbox = command.arguments.first.map(GitSafety.workingTreeSubcommands.contains) == true
        let arguments = GitSafety.globalArguments + overrides.flatMap { ["-c", $0] } + GitSafety.prepared(command.arguments)
        let state = Performance.signposter.beginInterval("Git Command")
        defer { Performance.signposter.endInterval("Git Command", state) }
        do {
            let output = try await ProcessRunner.run(
                executable: needsSandbox ? GitWorkingTreeSandbox.launcher : executable.url,
                arguments: needsSandbox ? GitWorkingTreeSandbox.arguments(executable: executable.url, arguments: arguments) : arguments,
                directory: directory,
                environment: environment,
                outputLimit: command.outputLimit,
                timeout: command.timeout
            )
            return GitOutput(stdout: output.stdout, stderr: output.stderr, exitStatus: output.exitStatus, isTruncated: output.isTruncated)
        } catch {
            switch error {
            case .cancelled: throw .cancelled
            case .timedOut: throw .timedOut
            case .launchFailed(let message): throw .launchFailed(message)
            }
        }
    }
}
