import Foundation
import Testing
@testable import Rastro

/// Porcelain v2 status, config and remote parsing, without running Git.
struct GitStatusParsingTests {
    private func report(_ records: [String], truncated: Bool = false) -> GitStatusReport {
        GitStatusReport.parse(Data((records.joined(separator: "\0") + "\0").utf8), isTruncated: truncated)
    }

    private let hash = String(repeating: "a", count: 40)

    @Test func parsesBranchHeaders() throws {
        let branch = try #require(report([
            "# branch.oid \(hash)", "# branch.head feature/x", "# branch.upstream origin/feature/x", "# branch.ab +3 -1",
        ]).branch)
        #expect(branch.head == .branch("feature/x"))
        #expect(branch.commit == hash)
        #expect(branch.shortCommit == "aaaaaaa")
        #expect(branch.upstream == "origin/feature/x")
        #expect(branch.ahead == 3)
        #expect(branch.behind == 1)

        let detached = try #require(report(["# branch.oid \(hash)", "# branch.head (detached)"]).branch)
        #expect(detached.head == .detached)
        let unborn = try #require(report(["# branch.oid (initial)", "# branch.head main"]).branch)
        #expect(unborn.commit == nil)
        #expect(report(["? x"]).branch == nil)
    }

    @Test func parsesEntriesWithSpacesAndUnicode() {
        let parsed = report([
            "1 .M N... 100644 100644 100644 \(hash) \(hash) dir/a file.txt",
            "1 M. N... 100644 100644 100644 \(hash) \(hash) ünï 日本.md",
            "1 MM N... 100644 100644 100644 \(hash) \(hash) both.txt",
            "1 A. N... 000000 100644 100644 \(hash) \(hash) new.txt",
            "2 R. N... 100644 100644 100644 \(hash) \(hash) R100 renamed name.txt", "old name.txt",
            "u UU N... 100644 100644 100644 100644 \(hash) \(hash) \(hash) conflict.txt",
            "? untracked file.txt",
            "! build/",
        ])
        #expect(parsed.entries == [
            GitStatusEntry(path: "dir/a file.txt", kind: .changed(staged: nil, unstaged: .modified)),
            GitStatusEntry(path: "ünï 日本.md", kind: .changed(staged: .modified, unstaged: nil)),
            GitStatusEntry(path: "both.txt", kind: .changed(staged: .modified, unstaged: .modified)),
            GitStatusEntry(path: "new.txt", kind: .changed(staged: .added, unstaged: nil)),
            GitStatusEntry(path: "renamed name.txt", kind: .changed(staged: .renamed, unstaged: nil)),
            GitStatusEntry(path: "conflict.txt", kind: .conflicted),
            GitStatusEntry(path: "untracked file.txt", kind: .untracked),
            GitStatusEntry(path: "build/", kind: .ignored),
        ])
    }

    @Test func fileStates() {
        let parsed = report([
            "1 .M N... 100644 100644 100644 \(hash) \(hash) mod.txt",
            "1 D. N... 100644 000000 000000 \(hash) \(hash) removed.txt", "? removed.txt",
            "? new.txt",
            "! build/",
            "u UU N... 100644 100644 100644 100644 \(hash) \(hash) \(hash) both.txt",
        ])
        #expect(parsed.status(for: "mod.txt", isFolder: false) == .file(.changed(staged: nil, unstaged: .modified)))
        #expect(parsed.status(for: "removed.txt", isFolder: false) == .file(.changed(staged: .deleted, unstaged: nil)))
        #expect(parsed.status(for: "new.txt", isFolder: false) == .file(.untracked))
        #expect(parsed.status(for: "build/out.o", isFolder: false) == .file(.ignored))
        #expect(parsed.status(for: "both.txt", isFolder: false) == .file(.conflicted))
        #expect(parsed.status(for: "clean.txt", isFolder: false) == .file(.unmodified))

        #expect(GitFileState.changed(staged: .deleted, unstaged: nil).title == "Staged for removal")
        #expect(GitFileState.changed(staged: .modified, unstaged: nil).title == "Modified, staged")
        #expect(GitFileState.changed(staged: .modified, unstaged: .modified).title == "Modified, staged, with more changes")
        #expect(GitFileState.changed(staged: nil, unstaged: .modified).title == "Modified")
        #expect(!GitFileState.untracked.isTracked)
        #expect(!GitFileState.changed(staged: .added, unstaged: nil).isTracked)
        #expect(GitFileState.changed(staged: nil, unstaged: .modified).isTracked)
    }

    @Test func folderSummaries() {
        let parsed = report([
            "1 .M N... 100644 100644 100644 \(hash) \(hash) src/a.swift",
            "1 M. N... 100644 100644 100644 \(hash) \(hash) src/deep/b.swift",
            "? src/new.swift",
            "? docs/",
            "! build/",
            "u UU N... 100644 100644 100644 100644 \(hash) \(hash) \(hash) src/c.swift",
            "1 .M N... 100644 100644 100644 \(hash) \(hash) srcfile.txt",
        ])
        #expect(parsed.status(for: "src", isFolder: true) == .folder(GitFolderSummary(changed: 2, untracked: 1, conflicted: 1)))
        #expect(parsed.status(for: ".", isFolder: true) == .folder(GitFolderSummary(changed: 3, untracked: 2, conflicted: 1)))
        #expect(parsed.status(for: "build", isFolder: true) == .folder(GitFolderSummary(isIgnored: true)))
        #expect(parsed.status(for: "build/sub", isFolder: true) == .folder(GitFolderSummary(isIgnored: true)))
        #expect(parsed.status(for: "docs", isFolder: true) == .folder(GitFolderSummary(isUntracked: true)))
        #expect(parsed.status(for: "other", isFolder: true) == .folder(GitFolderSummary()))

        #expect(GitFolderSummary().title == "No changes")
        #expect(GitFolderSummary(changed: 2, untracked: 1, conflicted: 1).title == "1 conflicted, 2 changed, 1 untracked")
        #expect(GitFolderSummary(changed: 1000, isTruncated: true).title == "1,000+ changed")
    }

    @Test func truncatedOutputDropsThePartialRecord() {
        let data = Data("? a.txt\0? b.tx".utf8)
        let parsed = GitStatusReport.parse(data, isTruncated: true)
        #expect(parsed.entries == [GitStatusEntry(path: "a.txt", kind: .untracked)])
        #expect(parsed.isTruncated)
    }

    @Test func acceptsOnlyCompleteSuccessfulConfigReadsOrCleanNoMatch() {
        var output = GitOutput(stdout: Data(), stderr: "", exitStatus: 1, isTruncated: false)
        #expect(GitConfigSnapshot.parseComplete(output) == GitConfigSnapshot())
        output.stdout = Data("remote.origin.url\nhttps://example.invalid/repo\0".utf8)
        #expect(GitConfigSnapshot.parseComplete(output) == nil)
        output.exitStatus = 0
        #expect(GitConfigSnapshot.parseComplete(output)?.remotes.count == 1)
        output.isTruncated = true
        #expect(GitConfigSnapshot.parseComplete(output) == nil)
        output.isTruncated = false
        output.stdout.removeLast()
        #expect(GitConfigSnapshot.parseComplete(output) == nil)
        output = GitOutput(stdout: Data(), stderr: "git reported a read error", exitStatus: 1, isTruncated: false)
        #expect(GitConfigSnapshot.parseComplete(output) == nil)
    }

    @Test func parsesConfig() {
        let records: [String] = [
            "remote.origin.url\nhttps://user:secret@github.com/o/r.git",
            "remote.origin.url\nhttps://second.example/r.git",
            "remote.My.Fork.url\ngit@github.com:me/r.git",
            "filter.lfs.clean\ngit-lfs clean -- %f",
            "filter.lfs.smudge\ngit-lfs smudge -- %f",
            "filter.my.dotted.process\nrun",
            "filter.only.required",
            "extensions.partialclone\norigin",
        ]
        let data = Data(records.map { $0 + "\0" }.joined().utf8)
        let config = GitConfigSnapshot.parse(data)
        #expect(config.remotes == [
            GitRemote(name: "origin", displayURL: "https://•••@github.com/o/r.git"),
            GitRemote(name: "My.Fork", displayURL: "git@github.com:me/r.git"),
        ])
        #expect(config.filterDrivers == ["lfs", "my.dotted", "only"])
        #expect(config.isPartialClone)
        #expect(config.filterOverrides?.contains("filter.lfs.clean=") == true)
        #expect(config.filterOverrides?.contains("filter.my.dotted.process=") == true)
        #expect(config.filterOverrides?.contains("filter.only.required=false") == true)
        #expect(config.filterOverrides?.allSatisfy { (try? GitSafety.validate(overrides: [$0])) != nil } == true)

        let promisor = GitConfigSnapshot.parse(Data("remote.origin.url\n/tmp/o\0remote.origin.promisor\ntrue\0".utf8))
        #expect(promisor.isPartialClone)
        #expect(promisor.remotes.map(\.name) == ["origin"])
        #expect(GitConfigSnapshot.parse(Data("remote.origin.partialclonefilter\nblob:none\0".utf8)).isPartialClone)
        #expect(!GitConfigSnapshot.parse(Data("remote.origin.promisor\nfalse\0".utf8)).isPartialClone)

        #expect(GitConfigSnapshot(filterDrivers: ["bad=name"]).filterOverrides == nil)
        #expect(GitConfigSnapshot(filterDrivers: ["bad\nname"]).filterOverrides == nil)
        #expect(GitConfigSnapshot.parse(Data()) == GitConfigSnapshot())
    }

    @Test(arguments: [
        ("https://user:token@github.com/o/r.git", "https://•••@github.com/o/r.git"),
        ("https://ghp_abc123@github.com/o/r.git", "https://•••@github.com/o/r.git"),
        ("http://host/r.git?access_token=abc#frag", "http://host/r.git?•••"),
        ("https://github.com/o/r.git", "https://github.com/o/r.git"),
        ("ssh://git@github.com/o/r.git", "ssh://git@github.com/o/r.git"),
        ("ssh://me:pw@host:22/r.git", "ssh://me:•••@host:22/r.git"),
        ("git@github.com:o/r.git", "git@github.com:o/r.git"),
        ("me:pw@host:r.git", "me:•••@host:r.git"),
        ("/Users/someone/repos/r.git", "/Users/someone/repos/r.git"),
        ("file:///Users/someone/r.git", "file:///Users/someone/r.git"),
    ])
    func redactsRemoteCredentials(url: String, expected: String) {
        #expect(GitRemote.redact(url) == expected)
    }
}
