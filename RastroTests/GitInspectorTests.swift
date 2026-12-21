import Foundation
import Testing
@testable import Rastro

/// What the inspector learns about Git, including how missing Git and odd repositories degrade.
struct GitInspectorTests {
    @Test func describesItemsInARepositoryAndNothingOutside() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: ["src/a.txt": "a\n"])
        try dir.file("outside.txt", "o\n")

        let state = await fixture.inspector.state(for: repo.appending(path: "src/a.txt"))
        guard case .repository(let summary) = state else {
            Issue.record("Expected repository state, got \(state)")
            return
        }
        #expect(summary.location.relativePath == "src/a.txt")
        #expect(await fixture.inspector.state(for: dir.url.appending(path: "outside.txt")) == .none)
        #expect(await fixture.inspector.state(for: repo.appending(path: ".git/config")) == .none)
        #expect(await fixture.inspector.state(for: dir.url.appending(path: "missing/file.txt")) == .none)
    }

    @Test func missingGitIsExplainedOnlyInsideRepositories() async throws {
        let dir = try TemporaryDirectory()
        try dir.file("repo/.git/HEAD", "ref: refs/heads/main\n")
        try dir.file("repo/file.txt", "f\n")
        try dir.file("plain/file.txt", "f\n")
        let inspector = GitInspector { .failure(.notInstalled) }

        #expect(await inspector.state(for: dir.url.appending(path: "repo/file.txt")) == .unavailable(GitUnavailable.notInstalled.message))
        #expect(await inspector.state(for: dir.url.appending(path: "plain/file.txt")) == .none)
    }

    @Test func incompleteConfigBlocksWorkingTreeReadsButKeepsCommittedHistory() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: ["note.txt": "before\n"])
        try fixture.write(["note.txt": "after\n", "new.txt": "untracked\n"], in: repo)
        let target = repo.appending(path: "note.txt")
        let inspector = fixture.inspector
        guard case .repository(let initial) = await inspector.state(for: target) else {
            Issue.record("Expected a repository")
            return
        }
        let local = GitRevisionRequest(target: target, location: initial.location, commit: nil, kind: .changes)
        guard case .diff = await inspector.revision(local) else {
            Issue.record("Expected a diff with a complete config read")
            return
        }

        // The remote is ordinary text. Its length alone makes the next config read incomplete.
        let remote = "https://example.invalid/" + String(repeating: "a", count: GitConfigSnapshot.command.outputLimit)
        let config = repo.appending(path: ".git/config")
        let handle = try FileHandle(forWritingTo: config)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n[remote \"origin\"]\n\turl = \(remote)\n".utf8))
        try handle.close()

        guard case .unavailable = await inspector.revision(local) else {
            Issue.record("A new local diff must check the current config")
            return
        }
        guard case .repository(let current) = await inspector.state(for: target),
              case .repository(let untracked) = await inspector.state(for: repo.appending(path: "new.txt")) else {
            Issue.record("Expected repository context even without status")
            return
        }
        #expect(current.status == nil)
        #expect(current.statusNote != nil)
        #expect(current.historyHead == initial.historyHead)
        #expect(!current.historyFollowsRenames)
        #expect(!untracked.hasHistory)
        let history = GitHistoryRequest(location: current.location, limit: 50, followRenames: current.historyFollowsRenames)
        let commit = try #require(try await inspector.history(history).get().commits.first)
        let committed = GitRevisionRequest(target: target, location: current.location, commit: commit, kind: .file)
        guard case .file(.text(let preview)) = await inspector.revision(committed) else {
            Issue.record("Expected the committed preview")
            return
        }
        #expect(preview.text == "before\n")
    }

    @Test func brokenRepositoryBecomesAQuietNote() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        try dir.file("broken/.git", "gitdir: /nonexistent/rastro-tests\n")
        try dir.file("broken/file.txt", "f\n")
        guard case .unavailable = await fixture.inspector.state(for: dir.url.appending(path: "broken/file.txt")) else {
            Issue.record("Expected an unavailable note")
            return
        }
    }

    @Test func directoryListingMarksRepositoryRoots() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: ["a.txt": "a\n"])
        try fixture.run(["worktree", "add", "-q", "-b", "other", "../worktree"], in: dir.url.appending(path: "repo"))
        try dir.directory("plain")
        try dir.directory("fake/.git") // no HEAD: not a repository
        try dir.symlink("link-to-repo", to: "repo")

        let items = try DirectoryReader.contents(of: dir.url)
        func isRoot(_ name: String) throws -> Bool { try #require(items.first { $0.name == name }).isGitRepository }
        #expect(try isRoot("repo"))
        #expect(try isRoot("worktree"))
        #expect(try isRoot("link-to-repo"))
        #expect(try !isRoot("plain"))
        #expect(try !isRoot("fake"))
        // The .git folder itself is ordinary metadata, not a repository root.
        let repoItems = try DirectoryReader.contents(of: dir.url.appending(path: "repo"))
        #expect(repoItems.allSatisfy { !$0.isGitRepository })
    }
}
