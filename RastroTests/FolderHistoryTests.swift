import Foundation
import Testing
@testable import Rastro

/// A folder's commits, the files each one changed, and opening those files from the inspector.
@MainActor
struct FolderHistoryTests {
    let defaults = UserDefaults(suiteName: "RastroTests.\(UUID().uuidString)")!

    private func location(_ path: String) -> GitLocation {
        let root = URL(filePath: "/repo", directoryHint: .isDirectory)
        let repository = GitRepository(rootURL: root, gitDirectory: root.appending(path: ".git"),
                                       commonDirectory: root.appending(path: ".git"), superprojectURL: nil)
        return GitLocation(repository: repository, relativePath: path, isFolder: true)
    }

    // MARK: Commands and parsing

    @Test func commandsAreReadOnlyAndLimitedToTheFolder() throws {
        let root = GitHistory.command(GitHistoryRequest(location: location("."), limit: 50, followRenames: true))
        #expect(root.arguments.suffix(2) == ["HEAD", "--"], "a path would hide merges and empty commits")
        let folder = GitHistory.command(GitHistoryRequest(location: location("-odd dir"), limit: 50, followRenames: true))
        #expect(folder.arguments.suffix(3) == ["HEAD", "--", "-odd dir"])
        #expect(!folder.arguments.contains("--follow"))
        let hash = String(repeating: "a", count: 40)
        let files = GitCommitFileList.command(GitCommitFilesRequest(location: location("src"), hash: hash, isPartialClone: false))
        #expect(files.arguments.suffix(3) == [hash, "--", "src"])
        let partial = GitCommitFileList.command(GitCommitFilesRequest(location: location("."), hash: hash, isPartialClone: true))
        #expect(partial.arguments.contains("--no-renames") && !partial.arguments.contains("-M"))
        for command in [root, folder, files, partial] { try GitSafety.validate(command.arguments) }
    }

    @Test func parsesTheFilesOfACommit() {
        let output = "M\0a\nb.txt\0R087\0old name.txt\0new näme.txt\0D\0gone.txt\0"
        let list = GitCommitFileList.parse(Data(output.utf8), isTruncated: false)
        #expect(list.files.map(\.path) == ["a\nb.txt", "new näme.txt", "gone.txt"])
        #expect(list.files.map(\.previousPath) == [nil, "old name.txt", nil])
        #expect(list.files.map(\.change) == [.modified, .renamed, .deleted])
        #expect(!list.hasMore)

        #expect(GitCommitFileList.parse(Data(), isTruncated: false).files.isEmpty)
        let cut = GitCommitFileList.parse(Data("M\0a.txt\0M\0b.t".utf8), isTruncated: true)
        #expect(cut.files.map(\.path) == ["a.txt"])
        #expect(cut.hasMore)
        let many = (0...GitCommitFileList.limit).map { "A\0f\($0)\0" }.joined()
        let capped = GitCommitFileList.parse(Data(many.utf8), isTruncated: false)
        #expect(capped.files.count == GitCommitFileList.limit)
        #expect(capped.hasMore)
    }

    // MARK: Real repositories

    /// Commits, oldest first: "First", "Docs", "Rename", "Remove".
    private func makeRepository(_ fixture: GitFixture, in dir: TemporaryDirectory) throws -> URL {
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: [
            "src/deep/main.swift": "print(1)\nprint(2)\nprint(3)\n", "src/gone.txt": "g\n", "docs/guide.md": "# Guide\n",
        ], message: "First")
        try fixture.write(["docs/guide.md": "# Guide\n\nMore\n"], in: repo)
        try fixture.commitAll(in: repo, message: "Docs")
        try fixture.run(["mv", "src/deep/main.swift", "src/deep/app.swift"], in: repo)
        try fixture.commitAll(in: repo, message: "Rename")
        try fixture.run(["rm", "-q", "src/gone.txt"], in: repo)
        try fixture.write(["docs/new.md": "n\n"], in: repo)
        try fixture.commitAll(in: repo, message: "Remove")
        return repo
    }

    private func summary(_ inspector: GitInspector, _ url: URL) async throws -> GitSummary {
        guard case .repository(let summary) = await inspector.state(for: url) else { throw GitFixtureError(description: "not a repository") }
        return summary
    }

    @Test func foldersListTheirOwnCommitsAndFiles() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try makeRepository(fixture, in: dir)
        // log.follow would make Git treat a folder as a file to follow.
        try fixture.run(["config", "log.follow", "true"], in: repo)
        try fixture.run(["commit", "-q", "--allow-empty", "-m", "Empty"], in: repo)
        try fixture.write([".gitignore": "ignored/\n", "ignored/x": "x\n", "fresh/y": "y\n"], in: repo)
        let inspector = fixture.inspector

        func commits(_ url: URL) async throws -> [GitCommit] {
            let request = GitHistoryRequest(location: try await summary(inspector, url).location, limit: 50, followRenames: true)
            return try await inspector.history(request).get().commits
        }
        #expect(try await commits(repo).map(\.subject) == ["Empty", "Remove", "Rename", "Docs", "First"])
        let source = repo.appending(path: "src")
        let history = try await commits(source)
        #expect(history.map(\.subject) == ["Remove", "Rename", "First"])

        let place = try await summary(inspector, source).location
        func files(_ index: Int) async throws -> [GitCommitFile] {
            try await inspector.commitFiles(GitCommitFilesRequest(location: place, hash: history[index].hash, isPartialClone: false)).get().files
        }
        #expect(try await files(0) == [GitCommitFile(path: "src/gone.txt", previousPath: nil, change: .deleted)], "docs/new.md is outside the folder")
        #expect(try await files(1) == [GitCommitFile(path: "src/deep/app.swift", previousPath: "src/deep/main.swift", change: .renamed)])

        #expect(try await summary(inspector, repo).hasHistory)
        #expect(try await !summary(inspector, repo.appending(path: "ignored")).hasHistory)
        #expect(try await !summary(inspector, repo.appending(path: "fresh")).hasHistory)
    }

    @Test func mergesListWhatTheyBroughtIn() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: ["a.txt": "a\n"])
        try fixture.run(["checkout", "-q", "-b", "side"], in: repo)
        try fixture.write(["side.txt": "s\n"], in: repo)
        try fixture.commitAll(in: repo, message: "Side")
        try fixture.run(["checkout", "-q", "main"], in: repo)
        try fixture.run(["merge", "-q", "--no-ff", "-m", "Merge side", "side"], in: repo)
        let inspector = fixture.inspector
        let place = try await summary(inspector, repo).location
        let page = try await inspector.history(GitHistoryRequest(location: place, limit: 50, followRenames: true)).get()
        let merge = try #require(page.commits.first { $0.subject == "Merge side" })
        let list = try await inspector.commitFiles(GitCommitFilesRequest(location: place, hash: merge.hash, isPartialClone: false)).get()
        #expect(list.files.map(\.path) == ["side.txt"])
    }

    @Test func aDamagedIndexKeepsFolderHistory() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try makeRepository(fixture, in: dir)
        try Data("broken".utf8).write(to: repo.appending(path: ".git/index"))
        for folder in [repo, repo.appending(path: "src")] {
            let summary = try await summary(fixture.inspector, folder)
            #expect(summary.status == nil)
            #expect(summary.hasHistory)
        }
    }

    // MARK: In the window

    private func makeModel(_ fixture: GitFixture, scope: URL) -> BrowserModel {
        let inspector = fixture.inspector
        return BrowserModel(defaults: defaults, homeURL: scope, initialScope: .folder(scope), discoversLocations: false,
                            loadGit: { await inspector.state(for: $0) },
                            loadHistory: { await inspector.history($0) },
                            loadCommitFiles: { await inspector.commitFiles($0) },
                            loadRevision: { await inspector.revision($0) })
    }

    private func files(_ model: BrowserModel, _ commit: GitCommit) -> [GitCommitFile]? {
        guard case .loaded(let list)? = model.commitHistory?.files[commit.hash] else { return nil }
        return list.files
    }

    /// Selects the repository in its parent, opens a commit and returns it with its files.
    private func open(_ subject: String, in model: BrowserModel, repo: URL) async throws -> (GitCommit, [GitCommitFile]) {
        try #require(await waitUntil { model.tree.canReveal(repo) && model.tree.outlineView.numberOfRows > 0 })
        model.select(repo)
        try #require(await waitUntil { model.commitHistory?.page != nil })
        let commit = try #require(model.commitHistory?.page?.commits.first { $0.subject == subject })
        model.toggleCommit(commit)
        try #require(await waitUntil { files(model, commit) != nil })
        return (commit, try #require(files(model, commit)))
    }

    @Test func aCommitsFileOpensItsDiffAndIsFoundInTheFileList() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try makeRepository(fixture, in: dir)
        let model = makeModel(fixture, scope: dir.url)
        let (commit, files) = try await open("Rename", in: model, repo: repo)
        let file = try #require(files.first)
        let app = repo.appending(path: "src/deep/app.swift")

        model.showCommitFile(file, in: commit)
        #expect(await waitUntil { if case .diff? = model.revision?.content { true } else { false } })
        #expect(await waitUntil { model.tree.selectedURL?.pathKey == app.pathKey })
        #expect(model.target?.pathKey == app.pathKey)
        #expect(model.isShowing(file, in: commit))
        #expect(model.focusRequest?.pane == .inspector)

        // Git describes the file now, and the inspector still belongs to the folder.
        #expect(await waitUntil { model.gitTarget?.pathKey == app.pathKey && model.metadata?.url.pathKey == app.pathKey })
        #expect(model.commitHistory?.target.pathKey == repo.pathKey)
        #expect(model.commitHistory?.openCommits == [commit.hash])
        #expect(model.isShowingRevision, "finding the file doesn't close its diff")

        // The working copy is one step away, with the commits still there.
        model.showWorkingCopy()
        #expect(model.target?.pathKey == app.pathKey)
        #expect(model.commitHistory?.isFolder == true)

        // Clicking the file in the list, though it's already selected, shows its own history.
        model.fileTree(model.tree, didClick: app)
        #expect(model.commitFile == nil)
        #expect(await waitUntil { model.commitHistory?.isFolder == false && model.commitHistory?.page?.commits.count == 2 })
    }

    @Test func choosingAnythingInTheFileListGoesBackToNormal() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try makeRepository(fixture, in: dir)
        let model = makeModel(fixture, scope: dir.url)
        let (commit, files) = try await open("Docs", in: model, repo: repo)
        model.showCommitFile(try #require(files.first), in: commit)
        try #require(await waitUntil { model.tree.selectedURL?.lastPathComponent == "guide.md" })

        let outline = model.tree.outlineView
        let row = try #require((0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? FileNode)?.item.name == "docs" })
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        #expect(model.commitFile == nil)
        #expect(!model.isShowingRevision)
        #expect(await waitUntil { model.commitHistory?.target.lastPathComponent == "docs" && model.commitHistory?.page?.commits.count == 3 })
    }

    @Test func aFileThatNoLongerExistsStillShowsItsDiff() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try makeRepository(fixture, in: dir)
        let model = makeModel(fixture, scope: dir.url)
        let (commit, files) = try await open("Remove", in: model, repo: repo)
        model.showCommitFile(try #require(files.first { $0.change == .deleted }), in: commit)
        #expect(await waitUntil {
            guard case .diff(let diff)? = model.revision?.content else { return false }
            return diff.removedCount == 1
        })
        #expect(await waitUntil { model.metadata?.exists == false && model.selection == nil })
        #expect(model.tree.selectedURL == nil)
        #expect(model.commitHistory?.target.pathKey == repo.pathKey)
        #expect(model.isShowingRevision)
    }

    @Test func newCommitsAppearWhileAFileIsOpenAndOpenOnesStayOpen() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try makeRepository(fixture, in: dir)
        let model = makeModel(fixture, scope: dir.url)
        let (commit, files) = try await open("Docs", in: model, repo: repo)
        model.showCommitFile(try #require(files.first), in: commit)
        try #require(await waitUntil { model.gitTarget?.lastPathComponent == "guide.md" })
        try fixture.write(["later.txt": "l\n"], in: repo)
        try fixture.commitAll(in: repo, message: "Later")
        #expect(await waitUntil { model.commitHistory?.page?.commits.first?.subject == "Later" })
        #expect(model.commitHistory?.openCommits == [commit.hash])
        #expect(self.files(model, commit) == files)
        #expect(model.isShowingRevision)
    }

    @Test func aCommitClosesAndReopensWithoutReadingItsFilesAgain() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try makeRepository(fixture, in: dir)
        let model = makeModel(fixture, scope: dir.url)
        let (commit, files) = try await open("First", in: model, repo: repo)
        #expect(files.count == 3)
        model.toggleCommit(commit)
        #expect(model.commitHistory?.openCommits.isEmpty == true)
        model.toggleCommit(commit)
        #expect(self.files(model, commit)?.count == 3, "kept in memory")
    }
}
