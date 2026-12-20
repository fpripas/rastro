import Foundation

/// Why Git context can't be shown at all.
enum GitUnavailable: Error, Equatable, Sendable {
    case notInstalled
    case tooOld(version: String)

    var message: String {
        switch self {
        case .notInstalled:
            String(localized: "Git isn’t installed, so Git details aren’t shown. Browsing works as usual.")
        case .tooOld(let version):
            String(localized: "Git \(version) is too old for Rastro (\(GitVersion.minimum.description) or later is needed).")
        }
    }
}

struct GitVersion: Comparable, Sendable, CustomStringConvertible {
    var major: Int
    var minor: Int
    var patch: Int

    /// `--path-format` and `--diff-merges` arrived in Git 2.31.
    static let minimum = GitVersion(major: 2, minor: 31, patch: 0)

    /// Parses `git version 2.39.5 (Apple Git-154)` and similar.
    init?(versionOutput: String) {
        let words = versionOutput.split(whereSeparator: \.isWhitespace)
        guard words.count >= 3, words[0] == "git", words[1] == "version" else { return nil }
        let numbers = words[2].split(separator: ".").map { Int($0.prefix { $0.isNumber }) }
        guard numbers.count >= 2, let major = numbers[0], let minor = numbers[1] else { return nil }
        self.init(major: major, minor: minor, patch: numbers.count > 2 ? numbers[2] ?? 0 : 0)
    }

    init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    var description: String { "\(major).\(minor).\(patch)" }

    static func < (lhs: GitVersion, rhs: GitVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// A real Git binary at an absolute path.
///
/// `/usr/bin/git` and `xcrun` are never used: on a Mac without Apple's developer tools they are
/// stubs that open a dialog offering to install them. Rastro looks only at the places where an
/// installed Git actually lives and runs nothing if there is none.
struct GitExecutable: Sendable, Equatable {
    let url: URL
    let version: GitVersion

    /// Absolute paths to try, most preferred first. Reading the `xcode-select` link is a plain
    /// symlink read; it runs no tool.
    static func candidatePaths(
        developerDirectory: String? = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")
    ) -> [String] {
        var paths: [String] = []
        if let developerDirectory, developerDirectory.hasPrefix("/") {
            paths.append(PathFormatting.normalize(developerDirectory + "/usr/bin/git"))
        }
        paths += [
            "/Library/Developer/CommandLineTools/usr/bin/git",
            "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
            "/opt/homebrew/bin/git",
            "/usr/local/bin/git",
        ]
        var seen = Set<String>()
        return paths.filter { $0 != "/usr/bin/git" && seen.insert($0).inserted }
    }

    /// Finds the first candidate that runs and is recent enough. Runs only `git --version`.
    static func discover(candidates: [String] = candidatePaths()) async -> Result<GitExecutable, GitUnavailable> {
        var tooOld: GitVersion?
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            let url = URL(filePath: path)
            guard let output = try? await ProcessRunner.run(
                executable: url,
                arguments: ["--version"],
                environment: GitSafety.environment(home: NSTemporaryDirectory()),
                outputLimit: 4096,
                timeout: .seconds(5)
            ), output.exitStatus == 0, let version = GitVersion(versionOutput: String(decoding: output.stdout, as: UTF8.self)) else {
                continue
            }
            if version >= .minimum { return .success(GitExecutable(url: url, version: version)) }
            tooOld = tooOld.map { max($0, version) } ?? version
        }
        if let tooOld { return .failure(.tooOld(version: tooOld.description)) }
        return .failure(.notInstalled)
    }
}

/// Finds Git once per launch, on first use.
actor GitLocator {
    static let shared = GitLocator()

    private var result: Result<GitExecutable, GitUnavailable>?
    private var pending: Task<Result<GitExecutable, GitUnavailable>, Never>?

    func executable() async -> Result<GitExecutable, GitUnavailable> {
        if let result { return result }
        if let pending { return await pending.value }
        let task = Task.detached(priority: .utility) { await GitExecutable.discover() }
        pending = task
        let found = await task.value
        result = found
        pending = nil
        return found
    }
}
