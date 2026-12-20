import Foundation
@testable import Rastro

struct GitFixtureError: Error, CustomStringConvertible {
    let description: String
}

/// Throwaway Git repositories for tests. The fixture's own Git calls (which do write, to build the
/// repositories) use a fake home folder, no system config, a fixed identity and no background
/// maintenance. Nothing outside its temporary folders is touched.
///
/// `runner` and `inspector` are what the app uses, pointed at the same fake home, so tests never
/// read the user's Git configuration either.
final class GitFixture {
    let git: URL
    let home: TemporaryDirectory

    private init(git: URL, home: TemporaryDirectory) {
        self.git = git
        self.home = home
    }

    static func make() async throws -> GitFixture {
        guard case .success(let executable) = await GitLocator.shared.executable() else {
            throw GitFixtureError(description: "Git isn't installed; Git tests need it.")
        }
        return GitFixture(git: executable.url, home: try TemporaryDirectory("GitHome"))
    }

    /// The environment Rastro's runner gets in tests: the app's own rules, plus isolation from the
    /// user's and the system's Git configuration.
    var appEnvironment: [String: String] {
        var environment = GitSafety.environment(home: home.url.path(percentEncoded: false), inherited: [:])
        environment["XDG_CONFIG_HOME"] = home.url.appending(path: ".config").path(percentEncoded: false)
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        return environment
    }

    var runner: GitRunner {
        get async throws {
            guard case .success(let executable) = await GitLocator.shared.executable() else {
                throw GitFixtureError(description: "Git isn't installed.")
            }
            return GitRunner(executable: executable, environment: appEnvironment)
        }
    }

    var inspector: GitInspector {
        let environment = appEnvironment
        return GitInspector {
            await GitLocator.shared.executable().map { GitRunner(executable: $0, environment: environment) }
        }
    }

    /// Runs the fixture's own (writing) Git commands.
    @discardableResult
    func run(_ arguments: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = git
        process.arguments = [
            "-c", "init.defaultBranch=main", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null",
            "-c", "maintenance.auto=false", "-c", "gc.auto=0", "-c", "protocol.file.allow=always",
        ] + arguments
        process.currentDirectoryURL = directory
        let homePath = home.url.path(percentEncoded: false)
        process.environment = [
            "HOME": homePath,
            "XDG_CONFIG_HOME": homePath + "/.config",
            "GIT_CONFIG_NOSYSTEM": "1",
            "PATH": "/usr/bin:/bin",
            "LC_ALL": "C",
            "GIT_AUTHOR_NAME": "Rastro Tests",
            "GIT_AUTHOR_EMAIL": "tests@example.invalid",
            "GIT_COMMITTER_NAME": "Rastro Tests",
            "GIT_COMMITTER_EMAIL": "tests@example.invalid",
            "GIT_AUTHOR_DATE": "2024-01-02T03:04:05Z",
            "GIT_COMMITTER_DATE": "2024-01-02T03:04:05Z",
        ]
        process.standardInput = FileHandle.nullDevice
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        let errors = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw GitFixtureError(description: "git \(arguments.joined(separator: " ")) failed: \(String(decoding: errors, as: UTF8.self))")
        }
        return String(decoding: output, as: UTF8.self)
    }

    /// Creates a repository with the given files and commits them all.
    @discardableResult
    func makeRepository(at url: URL, files: [String: String], message: String = "Initial commit") throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try run(["init", "-q"], in: url)
        try write(files, in: url)
        if !files.isEmpty { try commitAll(in: url, message: message) }
        return url
    }

    func write(_ files: [String: String], in repository: URL) throws {
        for (path, contents) in files {
            let fileURL = repository.appending(path: path, directoryHint: .notDirectory)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: fileURL)
        }
    }

    func commitAll(in repository: URL, message: String) throws {
        try run(["add", "-A"], in: repository)
        try run(["commit", "-q", "-m", message], in: repository)
    }
}
