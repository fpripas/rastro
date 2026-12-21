import Foundation
import Testing
@testable import Rastro

/// The rules that keep Git read-only, offline and free of helpers and prompts.
struct GitSafetyTests {
    @Test(arguments: [
        ["commit", "-m", "x"], ["push"], ["fetch"], ["pull"], ["checkout", "main"], ["reset", "--hard"],
        ["gc"], ["maintenance", "run"], ["worktree", "add", "x"], ["submodule", "update"], ["stash"],
        ["update-index", "--refresh"], ["config", "user.name", "x"], ["init"], ["clone", "x"], [],
    ])
    func refusesCommandsThatAreNotReadOnly(arguments: [String]) {
        #expect(throws: GitError.self) { try GitSafety.validate(arguments) }
    }

    @Test(arguments: [
        ["rev-parse", "--output=/tmp/x"], ["rev-parse", "--global"], ["rev-parse", "--unset-all"],
        ["rev-parse", "--ext-diff"], ["rev-parse", "--textconv"], ["rev-parse", "-o", "x"], ["rev-parse", "--edit"],
    ])
    func refusesOptionsThatWriteOrRunHelpers(arguments: [String]) {
        #expect(throws: GitError.self) { try GitSafety.validate(arguments) }
    }

    @Test(arguments: [
        ["config", "user.name", "x"], ["config", "--add", "a.b", "c"], ["config", "--unset", "a.b"],
        ["config", "--global", "--get-regexp", "x"], ["config", "--file", "/tmp/x", "--get-regexp", "x"],
        ["config", "--get-regexp", "a", "b"], ["config", "--null"], ["config", "--edit"], ["config", "--remove-section", "x"],
    ])
    func configMayOnlyRead(arguments: [String]) {
        #expect(throws: GitError.self) { try GitSafety.validate(arguments) }
    }

    @Test func outputCutAtItsLimitStillCounts() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let files = Dictionary(uniqueKeysWithValues: (0..<400).map { ("untracked-\($0)-\(String(repeating: "x", count: 40)).txt", "x\n") })
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: ["a.txt": "a\n"])
        try fixture.write(files, in: repo)
        var command = GitStatusReport.command(relativePath: ".", isFolder: true)
        command.outputLimit = 4096
        let output = try await fixture.runner.run(command, in: repo)
        #expect(output.isTruncated)
        #expect(output.succeeded)
        let status = GitStatusReport.parse(output.stdout, isTruncated: true).status(for: ".", isFolder: true)
        guard case .folder(let summary) = status else {
            Issue.record("Expected a folder summary")
            return
        }
        #expect(summary.isTruncated)
        #expect(summary.untracked > 0 && summary.untracked < 400)
        #expect(summary.title.hasSuffix("+ untracked"))
    }

    @Test func overridesMayOnlySwitchFiltersOff() throws {
        try GitSafety.validate(overrides: ["filter.lfs.clean=", "filter.lfs.smudge=", "filter.x.y.process=", "filter.lfs.required=false"])
        for override in ["filter.lfs.clean=/bin/evil", "core.fsmonitor=/bin/evil", "filter.lfs.required=true",
                         "alias.x=!evil", "filter.lfs.clean", "core.hooksPath=/tmp"] {
            #expect(throws: GitError.self, "\(override)") { try GitSafety.validate(overrides: [override]) }
        }
        try GitSafety.validate(GitConfigSnapshot.command.arguments)
        try GitSafety.validate(GitStatusReport.command(relativePath: "-o weird --output name", isFolder: false).arguments)
        try GitSafety.validate(GitStatusReport.command(relativePath: ".", isFolder: true).arguments)
    }

    @Test func pathsAfterTheSeparatorAreNotOptions() throws {
        try GitSafety.validate(["rev-parse", "--show-toplevel", "--", "--output", "-o"])
        try GitSafety.validate(RepositoryResolver.command.arguments)
    }

    @Test func environmentIsBuiltFromScratch() {
        let inherited = [
            "GIT_DIR": "/elsewhere", "GIT_WORK_TREE": "/elsewhere", "GIT_INDEX_FILE": "/elsewhere/index",
            "GIT_CONFIG_GLOBAL": "/elsewhere/config", "GIT_CONFIG_PARAMETERS": "'core.fsmonitor'='x'",
            "GIT_EXTERNAL_DIFF": "/bin/x", "GIT_SSH_COMMAND": "x", "HOME": "/wrong", "USER": "someone", "DYLD_INSERT_LIBRARIES": "/x",
        ]
        let environment = GitSafety.environment(home: "/Users/someone", inherited: inherited)
        #expect(environment["HOME"] == "/Users/someone")
        #expect(environment["USER"] == "someone")
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_CONFIG_GLOBAL", "GIT_CONFIG_PARAMETERS",
                    "GIT_EXTERNAL_DIFF", "GIT_SSH_COMMAND", "DYLD_INSERT_LIBRARIES"] {
            #expect(environment[key] == nil, "\(key) must not be inherited")
        }
        #expect(environment["GIT_OPTIONAL_LOCKS"] == "0")
        #expect(environment["GIT_TERMINAL_PROMPT"] == "0")
        #expect(environment["GIT_NO_LAZY_FETCH"] == "1")
        #expect(environment["GIT_ALLOW_PROTOCOL"] == "none")
        #expect(environment["GIT_LITERAL_PATHSPECS"] == "1")
    }

    @Test func everyCommandDisablesLocksHooksAndMonitors() {
        let arguments = GitSafety.globalArguments
        #expect(arguments.contains("--no-optional-locks"))
        #expect(arguments.contains("--literal-pathspecs"))
        for setting in ["core.fsmonitor=false", "core.untrackedCache=false", "core.hooksPath=/dev/null",
                        "credential.helper=", "log.showSignature=false", "protocol.allow=never"] {
            #expect(arguments.contains(setting), "missing \(setting)")
        }
    }

    @Test func workingTreeSandboxPermitsTheToolAndBlocksOtherProgramsAndWrites() async throws {
        let dir = try TemporaryDirectory()
        // Exercise the policy independently of Git with fixed commands and a disposable directory.
        // Rastro's Git runner never invokes a shell.
        func run(_ script: String) async throws -> ProcessOutput {
            let shell = URL(filePath: "/bin/bash")
            return try await ProcessRunner.run(
                executable: GitWorkingTreeSandbox.launcher,
                arguments: GitWorkingTreeSandbox.arguments(executable: shell, arguments: ["-c", script]),
                directory: dir.url,
                environment: ["LC_ALL": "C"], outputLimit: 4096, timeout: .seconds(5)
            )
        }
        let builtin = try await run("printf ready; printf unused >/dev/null")
        #expect(builtin.exitStatus == 0)
        #expect(String(decoding: builtin.stdout, as: UTF8.self) == "ready")
        #expect(try await run("exec /usr/bin/true").exitStatus != 0)
        #expect(try await run("/usr/bin/true; exit $?").exitStatus != 0)
        #expect(try await run("printf marker > marker.txt").exitStatus != 0)
        #expect(!FileManager.default.fileExists(atPath: dir.url.appending(path: "marker.txt").pathKey))
    }

    @Test func neverUsesTheDeveloperToolsStub() {
        for developerDirectory in [nil, "/", "/usr/..", "/Applications/Xcode.app/Contents/Developer", "relative/path"] {
            let paths = GitExecutable.candidatePaths(developerDirectory: developerDirectory)
            #expect(!paths.contains("/usr/bin/git"))
            #expect(!paths.contains { $0.contains("xcrun") })
            #expect(paths.allSatisfy { $0.hasPrefix("/") })
        }
        #expect(GitExecutable.candidatePaths(developerDirectory: "/Applications/Xcode-beta.app/Contents/Developer").first
                == "/Applications/Xcode-beta.app/Contents/Developer/usr/bin/git")
    }

    @Test func parsesVersions() throws {
        #expect(try #require(GitVersion(versionOutput: "git version 2.39.5 (Apple Git-154)\n")) == GitVersion(major: 2, minor: 39, patch: 5))
        #expect(try #require(GitVersion(versionOutput: "git version 2.45.0.windows.1")) == GitVersion(major: 2, minor: 45, patch: 0))
        #expect(try #require(GitVersion(versionOutput: "git version 2.31")) >= GitVersion.minimum)
        #expect(try #require(GitVersion(versionOutput: "git version 2.30.9")) < GitVersion.minimum)
        #expect(GitVersion(versionOutput: "not git") == nil)
    }

    @Test func reportsMissingAndOldGit() async throws {
        #expect(await GitExecutable.discover(candidates: ["/nonexistent/git"]) == .failure(.notInstalled))

        let dir = try TemporaryDirectory()
        let fake = try dir.file("git", "#!/bin/sh\necho 'git version 2.20.1'\n")
        try dir.setPermissions("git", 0o755)
        #expect(await GitExecutable.discover(candidates: [fake.path(percentEncoded: false)]) == .failure(.tooOld(version: "2.20.1")))
    }

    @Test func findsAnInstalledGit() async throws {
        let found = try await GitLocator.shared.executable().get()
        #expect(found.url.path(percentEncoded: false) != "/usr/bin/git")
        #expect(found.version >= GitVersion.minimum)
    }
}
