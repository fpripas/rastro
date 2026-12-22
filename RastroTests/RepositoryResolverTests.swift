import Foundation
import Testing
@testable import Rastro

/// Finding the working tree and the Git-relative path, against real temporary repositories.
struct RepositoryResolverTests {
    private func resolve(_ url: URL, _ fixture: GitFixture) async throws -> RepositoryResolution {
        try await RepositoryResolver.resolve(url, runner: fixture.runner)
    }

    private func location(_ url: URL, _ fixture: GitFixture, sourceLocation: SourceLocation = #_sourceLocation) async throws -> GitLocation {
        let resolution = try await resolve(url, fixture)
        guard case .inside(let location) = resolution else {
            Issue.record("Expected a repository, got \(resolution)", sourceLocation: sourceLocation)
            throw GitFixtureError(description: "not inside")
        }
        return location
    }

    @Test func filesAndFoldersInARepository() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: [
            "README.md": "# Repo\n",
            "src/main.swift": "print(1)\n",
            "a/b/c/d/e/f/g/h/leaf.txt": "deep\n",
            "with space/ünïcödé 日本.txt": "unicode\n",
        ])

        let root = try await location(repo, fixture)
        #expect(root.relativePath == ".")
        #expect(root.repository.rootURL.pathKey == repo.pathKey)
        #expect(root.repository.name == "repo")
        #expect(!root.repository.isLinkedWorktree)
        #expect(root.repository.superprojectURL == nil)

        #expect(try await location(repo.appending(path: "README.md"), fixture).relativePath == "README.md")
        #expect(try await location(repo.appending(path: "src"), fixture).relativePath == "src")
        #expect(try await location(repo.appending(path: "src/main.swift"), fixture).relativePath == "src/main.swift")
        #expect(try await location(repo.appending(path: "a/b/c/d/e/f/g/h/leaf.txt"), fixture).relativePath == "a/b/c/d/e/f/g/h/leaf.txt")
        let unicode = try await location(repo.appending(path: "with space/ünïcödé 日本.txt"), fixture).relativePath
        #expect(unicode == "with space/ünïcödé 日本.txt")
        #expect(unicode.unicodeScalars.elementsEqual("with space/ünïcödé 日本.txt".precomposedStringWithCanonicalMapping.unicodeScalars))
        // Untracked files are still inside the working tree.
        try dir.file("repo/new file.txt", "new\n")
        #expect(try await location(repo.appending(path: "new file.txt"), fixture).relativePath == "new file.txt")
    }

    @Test func outsideAndInsideGitMetadata() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        try dir.file("plain/notes.txt", "notes\n")
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: ["a.txt": "a\n"])
        try fixture.run(["init", "-q", "--bare", "bare.git"], in: dir.url)

        #expect(try await resolve(dir.url.appending(path: "plain/notes.txt"), fixture) == .outside)
        #expect(try await resolve(dir.url.appending(path: "plain"), fixture) == .outside)
        #expect(try await resolve(repo.appending(path: ".git"), fixture) == .gitDirectory)
        #expect(try await resolve(repo.appending(path: ".git/HEAD"), fixture) == .gitDirectory)
        #expect(try await resolve(dir.url.appending(path: "bare.git"), fixture) == .gitDirectory)
    }

    @Test func preservesNewlinesInRepositoryFoldersAndRelativePaths() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let folderName = "first\r\nsecond"
        let fileName = "\nnotes.txt\n"
        let relativePath = folderName + "/" + fileName
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo\nroot\n"), files: [relativePath: "notes\n"])

        let root = try await location(repo, fixture)
        #expect(root.relativePath == ".")
        #expect(root.repository.rootURL.pathKey == repo.pathKey)
        #expect(root.repository.gitDirectory.pathKey == PathFormatting.physicalPath(repo.appending(path: ".git").pathKey))
        #expect(root.repository.commonDirectory == root.repository.gitDirectory)
        #expect(root.repository.superprojectURL == nil)

        let folder = try await location(repo.appending(path: folderName), fixture)
        #expect(folder.relativePath == folderName)
        let file = try await location(repo.appending(path: relativePath), fixture)
        #expect(file.relativePath == relativePath)
        #expect(file.repository == root.repository)
    }

    @Test func disambiguatesOneNewlineInAnOtherwiseOrdinaryRepositoryPath() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let relativePath = "section\nname/notes.txt"
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: [relativePath: "notes\n"])

        let file = try await location(repo.appending(path: relativePath), fixture)
        #expect(file.relativePath == relativePath)
        #expect(file.repository.superprojectURL == nil)
    }

    @Test func nestedRepositoryWins() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let outer = try fixture.makeRepository(at: dir.url.appending(path: "outer"), files: ["outer.txt": "o\n"])
        let inner = try fixture.makeRepository(at: outer.appending(path: "vendor/inner"), files: ["inner.txt": "i\n"])

        let innerFile = try await location(inner.appending(path: "inner.txt"), fixture)
        #expect(innerFile.repository.rootURL.pathKey == inner.pathKey)
        #expect(innerFile.relativePath == "inner.txt")
        #expect(try await location(inner, fixture).relativePath == ".")

        let outerFolder = try await location(outer.appending(path: "vendor"), fixture)
        #expect(outerFolder.repository.rootURL.pathKey == outer.pathKey)
        #expect(outerFolder.relativePath == "vendor")
    }

    @Test(arguments: ["linked", "linked\ncheckout"])
    func linkedWorktree(name: String) async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let main = try fixture.makeRepository(at: dir.url.appending(path: "main"), files: ["file.txt": "f\n"])
        try fixture.run(["worktree", "add", "-q", "-b", "feature", "../" + name], in: main)

        let linkedURL = dir.url.appending(path: name)
        let linked = try await location(linkedURL.appending(path: "file.txt"), fixture)
        #expect(linked.relativePath == "file.txt")
        #expect(linked.repository.rootURL.pathKey == linkedURL.pathKey)
        #expect(linked.repository.isLinkedWorktree)
        // Git reports the main worktree by its physical path.
        #expect(linked.repository.mainWorktreeURL?.pathKey == PathFormatting.physicalPath(main.pathKey))

        let primary = try await location(main.appending(path: "file.txt"), fixture)
        #expect(!primary.repository.isLinkedWorktree)
        #expect(GitRootMarker.isRepositoryRoot(folderPath: linkedURL.pathKey), ".git file counts")
    }

    @Test(arguments: ["app", "app\nroot"])
    func submoduleKnowsItsSuperproject(name: String) async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let library = try fixture.makeRepository(at: dir.url.appending(path: "library"), files: ["lib.txt": "l\n"])
        let app = try fixture.makeRepository(at: dir.url.appending(path: name), files: ["app.txt": "a\n"])
        try fixture.run(["submodule", "add", "-q", library.path(percentEncoded: false), "deps/library"], in: app)

        let inside = try await location(app.appending(path: "deps/library/lib.txt"), fixture)
        #expect(inside.relativePath == "lib.txt")
        #expect(inside.repository.rootURL.pathKey == app.appending(path: "deps/library").pathKey)
        #expect(inside.repository.superprojectURL?.pathKey == PathFormatting.physicalPath(app.pathKey))
        #expect(GitRootMarker.isRepositoryRoot(folderPath: app.appending(path: "deps/library").pathKey))
        #expect(try await location(app.appending(path: "app.txt"), fixture).repository.superprojectURL == nil)
    }

    @Test func keepsTheBrowsedPathThroughSymbolicLinks() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: ["src/deep/file.txt": "f\n"])
        try dir.symlink("alias", to: "repo")
        try dir.symlink("repo/shortcut", to: "src/deep")
        try dir.symlink("repo/link.txt", to: "src/deep/file.txt")

        // Through a link to the whole repository: the root stays under the link.
        let viaAlias = try await location(dir.url.appending(path: "alias/src/deep/file.txt"), fixture)
        #expect(viaAlias.repository.rootURL.pathKey == dir.url.appending(path: "alias").pathKey)
        #expect(viaAlias.relativePath == "src/deep/file.txt")

        // Through a link inside the tree: Git's path for the real file.
        let viaShortcut = try await location(repo.appending(path: "shortcut/file.txt"), fixture)
        #expect(viaShortcut.relativePath == "src/deep/file.txt")
        #expect(viaShortcut.repository.rootURL.pathKey == PathFormatting.physicalPath(repo.pathKey))

        // A link itself is an entry of its folder.
        #expect(try await location(repo.appending(path: "link.txt"), fixture).relativePath == "link.txt")
        #expect(try await location(repo.appending(path: "shortcut"), fixture).relativePath == "shortcut")
    }

    @Test func brokenRepositoryIsReportedNotThrown() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        try dir.file("broken/.git", "gitdir: /nonexistent/rastro-tests\n")
        try dir.file("broken/file.txt", "f\n")
        let resolution = try await resolve(dir.url.appending(path: "broken/file.txt"), fixture)
        guard case .failed(let message) = resolution else {
            Issue.record("Expected a failure, got \(resolution)")
            return
        }
        #expect(!message.isEmpty)
    }

    @Test func parsesRevParseOutput() {
        let folder = URL(filePath: "/nonexistent/repo/src")
        func parse(_ stdout: String, status: Int32 = 0, stderr: String = "", isTruncated: Bool = false) -> RepositoryResolution? {
            RepositoryResolver.parse(GitOutput(stdout: Data(stdout.utf8), stderr: stderr, exitStatus: status, isTruncated: isTruncated),
                                     folder: folder, item: folder.appending(path: "main.swift"), itemIsFolder: false)
        }
        let inside = parse("false\ntrue\nfalse\n/nonexistent/repo/.git\n/nonexistent/repo/.git\n/nonexistent/repo\nsrc/\n")
        guard case .inside(let location)? = inside else {
            Issue.record("Expected a repository, got \(inside)")
            return
        }
        #expect(location.relativePath == "src/main.swift")
        #expect(location.repository.rootURL.pathKey == "/nonexistent/repo")

        #expect(parse("true\nfalse\nfalse\n/r/.git\n/r/.git\n", status: 128, stderr: "fatal: this operation must be run in a work tree\n") == .gitDirectory)
        #expect(parse("", status: 128, stderr: "fatal: not a git repository (or any of the parent directories): .git\n") == .outside)
        #expect(parse("", status: 128, stderr: "fatal: not a git repository (or any parent up to mount point /Volumes)\n") == .outside)
        #expect(parse("", status: 128, stderr: "fatal: detected dubious ownership in repository at '/r'\n") == .untrusted)
        #expect(parse("", status: 128, stderr: "fatal: unknown repository extension found:\n") == .failed("unknown repository extension found:"))
        #expect(parse("false\ntrue\n") == .failed("Unexpected output from git rev-parse."))
        let complete = "false\ntrue\nfalse\n/nonexistent/repo/.git\n/nonexistent/repo/.git\n/nonexistent/repo\nsrc/\n"
        #expect(parse(complete, isTruncated: true) == .failed("Unexpected output from git rev-parse."))
        #expect(parse(complete + "/nonexistent/superproject\n") == nil, "Ambiguous path fields need separate lookups")
    }
}
