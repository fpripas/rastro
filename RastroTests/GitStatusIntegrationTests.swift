import Foundation
import Testing
@testable import Rastro

/// Branch, status and remotes against real temporary repositories.
struct GitStatusIntegrationTests {
    private func summary(_ url: URL, _ fixture: GitFixture, sourceLocation: SourceLocation = #_sourceLocation) async -> GitSummary? {
        let state = await fixture.inspector.state(for: url)
        guard case .repository(let summary) = state else {
            Issue.record("Expected a repository, got \(state)", sourceLocation: sourceLocation)
            return nil
        }
        return summary
    }

    @Test func fileStates() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: [
            ".gitignore": "build/\n*.log\n",
            "clean.txt": "c\n",
            "modified.txt": "m\n",
            "staged.txt": "s\n",
            "both.txt": "b\n",
            "removed.txt": "r\n",
            "with space/ünï 日本.txt": "u\n",
        ])
        try fixture.write(["modified.txt": "m2\n", "staged.txt": "s2\n", "both.txt": "b2\n", "new.txt": "n\n",
                           "build/out.o": "o\n", "debug.log": "l\n", "with space/ünï 日本.txt": "u2\n"], in: repo)
        try fixture.run(["add", "staged.txt", "both.txt"], in: repo)
        try fixture.write(["both.txt": "b3\n"], in: repo)
        try fixture.run(["rm", "-q", "--cached", "removed.txt"], in: repo)
        try fixture.write(["added.txt": "a\n"], in: repo)
        try fixture.run(["add", "added.txt"], in: repo)

        func state(_ path: String) async -> GitItemStatus? { await summary(repo.appending(path: path), fixture)?.status }
        #expect(await state("clean.txt") == .file(.unmodified))
        #expect(await state("modified.txt") == .file(.changed(staged: nil, unstaged: .modified)))
        #expect(await state("staged.txt") == .file(.changed(staged: .modified, unstaged: nil)))
        #expect(await state("both.txt") == .file(.changed(staged: .modified, unstaged: .modified)))
        #expect(await state("added.txt") == .file(.changed(staged: .added, unstaged: nil)))
        #expect(await state("removed.txt") == .file(.changed(staged: .deleted, unstaged: nil)))
        #expect(await state("new.txt") == .file(.untracked))
        #expect(await state("debug.log") == .file(.ignored))
        #expect(await state("build/out.o") == .file(.ignored))
        #expect(await state("with space/ünï 日本.txt") == .file(.changed(staged: nil, unstaged: .modified)))
        #expect(await state("build") == .folder(GitFolderSummary(isIgnored: true)))
        #expect(await state("with space") == .folder(GitFolderSummary(changed: 1)))

        let root = try #require(await summary(repo, fixture))
        guard case .folder(let folder) = root.status else {
            Issue.record("Expected a folder summary, got \(String(describing: root.status))")
            return
        }
        #expect(folder.changed == 6) // modified, staged, both, added, removed, ünï
        #expect(folder.untracked == 2) // new.txt and removed.txt's working copy
        #expect(root.branch?.head == .branch("main"))
        #expect(root.branch?.commit?.count == 40)
        #expect(root.statusNote == nil)
    }

    @Test func conflictedFile() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: ["file.txt": "base\n"])
        try fixture.run(["switch", "-q", "-c", "other"], in: repo)
        try fixture.write(["file.txt": "other\n"], in: repo)
        try fixture.commitAll(in: repo, message: "Other")
        try fixture.run(["switch", "-q", "main"], in: repo)
        try fixture.write(["file.txt": "main\n"], in: repo)
        try fixture.commitAll(in: repo, message: "Main")
        _ = try? fixture.run(["merge", "-q", "other"], in: repo) // conflicts, by design

        #expect(await summary(repo.appending(path: "file.txt"), fixture)?.status == .file(.conflicted))
        #expect(await summary(repo, fixture)?.status == .folder(GitFolderSummary(conflicted: 1)))
    }

    @Test func detachedUnbornAndUpstream() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let origin = try fixture.makeRepository(at: dir.url.appending(path: "origin"), files: ["a.txt": "a\n"])
        try fixture.run(["clone", "-q", origin.path(percentEncoded: false), "clone"], in: dir.url)
        let clone = dir.url.appending(path: "clone")
        try fixture.write(["b.txt": "b\n"], in: clone)
        try fixture.commitAll(in: clone, message: "Local")
        try fixture.write(["c.txt": "c\n"], in: origin)
        try fixture.commitAll(in: origin, message: "Remote")
        try fixture.run(["fetch", "-q"], in: clone)

        let tracking = try #require(await summary(clone.appending(path: "a.txt"), fixture)?.branch)
        #expect(tracking.upstream == "origin/main")
        #expect(tracking.ahead == 1)
        #expect(tracking.behind == 1)
        #expect(await summary(clone, fixture)?.remotes == [GitRemote(name: "origin", displayURL: origin.path(percentEncoded: false))])

        try fixture.run(["switch", "-q", "--detach", "HEAD~1"], in: clone)
        let detached = try #require(await summary(clone.appending(path: "a.txt"), fixture)?.branch)
        #expect(detached.head == .detached)
        #expect(detached.commit?.count == 40)

        let empty = try fixture.makeRepository(at: dir.url.appending(path: "empty"), files: [:])
        try dir.file("empty/first.txt", "1\n")
        let unborn = try #require(await summary(empty.appending(path: "first.txt"), fixture))
        #expect(unborn.branch?.head == .branch("main"))
        #expect(unborn.branch?.commit == nil)
        #expect(unborn.status == .file(.untracked))
    }

    @Test func remotesAreRedacted() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: ["a.txt": "a\n"])
        try fixture.run(["remote", "add", "origin", "https://someone:s3cret@example.invalid/o/r.git"], in: repo)
        try fixture.run(["remote", "add", "backup", "ssh://git@example.invalid/o/r.git"], in: repo)
        let remotes = try #require(await summary(repo.appending(path: "a.txt"), fixture)).remotes
        #expect(remotes.map(\.name).sorted() == ["backup", "origin"])
        #expect(remotes.allSatisfy { !$0.displayURL.contains("s3cret") && !$0.displayURL.contains("someone") })
    }

    @Test func filtersNeverRunAndUnsafeNamesHideStatus() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let markers = try TemporaryDirectory("Markers")
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: [
            ".gitattributes": "*.dat filter=evil\n",
            "data.dat": "original\n",
            "same.dat": "same\n",
        ])
        let marker = markers.url.appending(path: "filter-ran").path(percentEncoded: false)
        try fixture.run(["config", "filter.evil.clean", "touch '\(marker)'; cat"], in: repo)
        try fixture.run(["config", "filter.evil.smudge", "touch '\(marker)'; cat"], in: repo)
        try fixture.run(["config", "filter.evil.required", "true"], in: repo)
        try fixture.write(["data.dat": "changed\n"], in: repo)
        // Same size and content but a new modification time: Git has to read the file to compare
        // it, which is when a clean filter would run.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)],
                                              ofItemAtPath: repo.appending(path: "same.dat").path(percentEncoded: false))

        let file = try #require(await summary(repo.appending(path: "data.dat"), fixture))
        #expect(file.status == .file(.changed(staged: nil, unstaged: .modified)))
        #expect(await summary(repo.appending(path: "same.dat"), fixture)?.status == .file(.unmodified))
        #expect(await summary(repo, fixture)?.status != nil)
        #expect(!FileManager.default.fileExists(atPath: marker), "a repository filter ran")

        try fixture.run(["config", "filter.a=b.clean", "touch '\(marker)'"], in: repo)
        let unsafe = try #require(await summary(repo.appending(path: "data.dat"), fixture))
        #expect(unsafe.status == nil)
        #expect(unsafe.statusNote != nil)
        #expect(!FileManager.default.fileExists(atPath: marker), "a repository filter ran")
    }
}
