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
