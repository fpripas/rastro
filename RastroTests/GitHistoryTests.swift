import AppKit
import Foundation
import Testing
@testable import Rastro

/// File history, committed versions and diffs: parsing, real repositories, and safety.
struct GitHistoryTests {
    private static let hashA = String(repeating: "a", count: 40)
    private static let hashB = String(repeating: "b", count: 40)
    private static let hashC = String(repeating: "c", count: 40)

    private func location(_ path: String) -> GitLocation {
        let root = URL(filePath: "/repo", directoryHint: .isDirectory)
        let repository = GitRepository(rootURL: root, gitDirectory: root.appending(path: ".git"),
                                       commonDirectory: root.appending(path: ".git"), superprojectURL: nil)
        return GitLocation(repository: repository, relativePath: path, isFolder: false)
    }

    // MARK: Parsing

    @Test func parsesHistoryFollowingARenameAndAMerge() {
        let request = GitHistoryRequest(location: location("new näme.txt"), limit: 10, followRenames: true)
        let output = [
            "\u{1E}\(Self.hashA)\u{1F}aaaaaaa\u{1F}Ann\u{1F}1700000300\u{1F}Edit after rename\0\nM\0new näme.txt\0",
            "\u{1E}\(Self.hashB)\u{1F}bbbbbbb\u{1F}Bo\u{1F}1700000200\u{1F}Merge branch\0",
            "\u{1E}\(Self.hashB)\u{1F}bbbbbbc\u{1F}Bo\u{1F}1700000150\u{1F}Rename\0\nR100\0old name.txt\0new näme.txt\0",
            "\u{1E}\(Self.hashC)\u{1F}ccccccc\u{1F}Cy\u{1F}1700000100\u{1F}Subject with \u{1F} separator\0\nA\0old name.txt\0",
        ].joined()
        let page = GitHistory.parse(Data(output.utf8), request: request, isTruncated: false)
        #expect(!page.hasMore)
        #expect(page.commits.map(\.path) == ["new näme.txt", "new näme.txt", "new näme.txt", "old name.txt"])
        #expect(page.commits.map(\.previousPath) == [nil, nil, "old name.txt", nil])
        #expect(page.commits.map(\.change) == [.modified, nil, .renamed, .added])
        #expect(page.commits[0].date == Date(timeIntervalSince1970: 1_700_000_300))
        #expect(page.commits[3].subject == "Subject with \u{1F} separator")
        #expect(page.commits[3].author == "Cy")
    }

    @Test func historyPagesAndTruncation() {
        let request = GitHistoryRequest(location: location("a.txt"), limit: 2, followRenames: true)
        let three = (1...3).map { "\u{1E}\(Self.hashA)\u{1F}a\($0)\u{1F}A\u{1F}1700000000\u{1F}C\($0)\0\nM\0a.txt\0" }.joined()
        let page = GitHistory.parse(Data(three.utf8), request: request, isTruncated: false)
        #expect(page.commits.map(\.shortHash) == ["a1", "a2"])
        #expect(page.hasMore)

        let cut = GitHistory.parse(Data((three + "\u{1E}\(Self.hashA)\u{1F}a4\u{1F}A").utf8),
                                   request: GitHistoryRequest(location: location("a.txt"), limit: 10, followRenames: true), isTruncated: true)
        #expect(cut.commits.count == 3)
        #expect(cut.hasMore)

        let command = GitHistory.command(GitHistoryRequest(location: location("-n weird.txt"), limit: 50, followRenames: false))
        #expect(command.arguments.contains("--max-count=51"))
        #expect(command.arguments.contains("--no-renames"))
        #expect(!command.arguments.contains("--follow"))
        #expect(Array(command.arguments.suffix(3)) == ["HEAD", "--", "-n weird.txt"])
    }

    @Test func diffsKeepOnlyTheChangedLinesWithTheirNumbers() {
        let text = """
        diff --git a/ünï.txt b/ünï.txt
        index 1..2 100644
        --- a/ünï.txt
        +++ b/ünï.txt
        @@ -3,3 +3,3 @@ func header
         same
        -old 日本
        +new 日本
        -- not a header inside a hunk
        @@ -20,2 +20,3 @@
         a
        +b
         c
        \\ No newline at end of file
        """
        let diff = DiffPreview(text: text, isTruncated: false)
        typealias Row = DiffPreview.Row
        #expect(diff.rows.map(\.kind) == [.gap, .context, .removed, .added, .removed, .gap, .context, .added, .context, .note])
        #expect(diff.rows.map(\.oldLine) == [nil, 3, 4, nil, 5, nil, 20, nil, 21, nil])
        #expect(diff.rows.map(\.newLine) == [nil, 3, nil, 4, nil, nil, 20, 21, 22, nil])
        #expect(diff.rows.map(\.skipped) == [2, nil, nil, nil, nil, 14, nil, nil, nil, nil])
        #expect(diff.texts == ["", "same", "old 日本", "new 日本", "- not a header inside a hunk", "", "a", "b", "c", "No newline at end of file"])
        #expect(!diff.text.contains("@@") && !diff.text.contains("diff --git") && !diff.text.contains("index 1..2"))
        #expect(diff.addedCount == 2)
        #expect(diff.removedCount == 2)
        #expect(diff.largestLineNumber == 22)
        let ns = diff.text as NSString
        #expect(diff.rows.allSatisfy { NSMaxRange($0.range) <= ns.length })
    }

    @Test func insertionsAtTheStartAndAfterALineCountSkippedLines() {
        let diff = DiffPreview(text: """
        diff --git a/f b/f
        @@ -0,0 +1 @@
        +first
        @@ -5,0 +7,2 @@
        +x
        +y
        """, isTruncated: false)
        #expect(diff.rows.map(\.kind) == [.added, .gap, .added, .added])
        #expect(diff.rows.map(\.newLine) == [1, nil, 7, 8])
        #expect(diff.rows[1].skipped == 5)
    }

    @Test func onlyLFSeparatesGitDiffRecords() {
        let added = "hello\u{2028}world\u{2029}next\r"
        let diff = DiffPreview(text: "diff --git a/f b/f\n@@ -1,2 +1,2 @@\n-old\r\n+\(added)\n context\n", isTruncated: false)
        #expect(diff.rows.map(\.kind) == [.removed, .added, .context])
        #expect(diff.rows.map(\.oldLine) == [1, nil, 2])
        #expect(diff.rows.map(\.newLine) == [nil, 1, 2])
        #expect(diff.texts == ["old\r", added, "context"])
        #expect(diff.text == "old\r\n\(added)\ncontext")
    }

    @Test @MainActor func diffRotorNavigatesChangesAndPreservesSelectableFileText() throws {
        let diff = DiffPreview(text: "diff --git a/f b/f\n@@ -1,2 +1,2 @@\n-old\n+\n context\n", isTruncated: false)
        let view = DiffTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.show(diff, zoom: 1)
        let rotor = try #require(view.accessibilityCustomRotors().first)
        let search = NSAccessibilityCustomRotor.SearchParameters()
        search.searchDirection = .next
        search.filterString = ""

        let removed = try #require(view.rotor(rotor, resultFor: search))
        #expect(removed.customLabel == "Removed, old line 1: old")
        #expect(removed.targetRange == diff.rows[0].range)
        search.currentItem = removed
        let added = try #require(view.rotor(rotor, resultFor: search))
        #expect(added.customLabel == "Added, new line 1, blank")
        #expect(added.targetRange.location == diff.rows[1].range.location)
        search.currentItem = added
        #expect(view.rotor(rotor, resultFor: search) == nil)
        search.searchDirection = .previous
        #expect(view.rotor(rotor, resultFor: search)?.targetRange == removed.targetRange)

        let text = view.string as NSString
        view.setSelectedRange(NSRange(location: 0, length: text.length))
        #expect(text.substring(with: view.selectedRange()) == "old\n\ncontext")
    }

    @Test(arguments: [
        ("diff --git a/guide.md b/docs/guide.md\nsimilarity index 100%\nrename from guide.md\nrename to docs/guide.md", ["Renamed from guide.md"]),
        ("diff --git a/b.png b/b.png\nindex 1..2 100644\nBinary files a/b.png and b/b.png differ", ["Binary file changed"]),
        ("diff --git a/b.png b/b.png\nnew file mode 100644\nindex 0..2\nBinary files /dev/null and b/b.png differ", ["Binary file added"]),
        ("diff --git a/run b/run\nold mode 100644\nnew mode 100755", ["Mode changed from 100644 to 100755"]),
        ("diff --git a/e b/e\nnew file mode 100644\nindex 0000000..e69de29", ["Empty file added"]),
        ("diff --git a/e b/e\ndeleted file mode 100644\nindex e69de29..0000000", ["Empty file deleted"]),
        ("", []),
    ])
    func headerOnlyChangesBecomeNotes(text: String, notes: [String]) {
        let diff = DiffPreview(text: text, isTruncated: false)
        #expect(diff.rows.allSatisfy { $0.kind == .note })
        #expect(diff.texts == notes)
        #expect(diff.isEmpty == notes.isEmpty)
    }

    @Test func renamesWithChangesSayWhereTheFileCameFrom() {
        let diff = DiffPreview(text: """
        diff --git a/old.txt b/new.txt
        similarity index 80%
        rename from old.txt
        rename to new.txt
        --- a/old.txt
        +++ b/new.txt
        @@ -1,2 +1,2 @@
        -one
        +One
         two
        """, isTruncated: false)
        #expect(diff.rows.map(\.kind) == [.note, .removed, .added, .context])
        #expect(diff.texts.first == "Renamed from old.txt")
    }

    @Test func aCutDiffSaysSo() {
        let diff = DiffPreview(text: "diff --git a/f b/f\n@@ -1,3 +1,3 @@\n a\n-b\n+c\n d", isTruncated: true)
        #expect(diff.rows.last?.kind == .note)
        #expect(diff.texts.last?.hasPrefix("Changes past the first") == true)
    }

    @Test func committedBytesBecomePreviews() throws {
        let url = URL(filePath: "/repo/notes.md")
        guard case .markdown(let markdown) = PreviewLoader.content(of: Data("# Title\n\nBody\n".utf8), totalSize: 14, url: url) else {
            Issue.record("Expected Markdown")
            return
        }
        #expect(markdown.document != nil)

        guard case .text(let text) = PreviewLoader.content(of: Data("abc".utf8), totalSize: 10, url: URL(filePath: "/repo/a.swift")) else {
            Issue.record("Expected text")
            return
        }
        #expect(text.isTruncated)

        guard case .unavailable(let binary) = PreviewLoader.content(of: Data([0, 1, 2, 0]), totalSize: 4, url: URL(filePath: "/repo/blob.dat")) else {
            Issue.record("Expected binary")
            return
        }
        #expect(binary.reason == .binary)
        #expect(PreviewLoader.byteLimit(for: URL(filePath: "/repo/a.zip")) == nil)
        #expect(PreviewLoader.byteLimit(for: URL(filePath: "/repo/a.txt")) == PreviewLoader.Limits.standard.textBytes)
    }

    // MARK: Command rules

    @Test(arguments: [
        ["cat-file", "-p", "HEAD:a.txt"], ["cat-file", "blob", "HEAD:a.txt"], ["cat-file", "--textconv", "\(String(repeating: "a", count: 40)):a"],
        ["cat-file", "--filters", "\(String(repeating: "a", count: 40)):a"], ["cat-file", "--batch"], ["cat-file", "blob", "abc:a"],
        ["diff", "--no-index", "/etc/hosts", "/tmp/x"], ["diff", "--ext-diff"], ["show", "--textconv"], ["log", "--output=/tmp/x"],
        ["log", "-O/tmp/order"], ["log", "-zO/tmp/order"], ["show", "-Mo", "/tmp/x"], ["show", "--output-indicator-new=x"],
    ])
    func refusesUnsafeHistoryCommands(arguments: [String]) {
        #expect(throws: GitError.self) { try GitSafety.validate(arguments) }
    }

    @Test func diffCommandsAlwaysDisableHelpers() throws {
        let commit = GitCommit(hash: Self.hashA, shortHash: "a", author: "A", date: .now, subject: "S", path: "-x y.txt",
                               previousPath: "old.txt", change: .renamed)
        for command in [GitRevision.commitDiffCommand(commit), GitRevision.localDiffCommand(location("a.txt")),
                        GitHistory.command(GitHistoryRequest(location: location("a.txt"), limit: 1, followRenames: true))] {
            try GitSafety.validate(command.arguments)
            let prepared = GitSafety.prepared(command.arguments)
            #expect(Array(prepared[1...3]) == GitSafety.diffSafetyArguments)
        }
        try GitSafety.validate(GitRevision.fileCommand(commit, limit: 10).arguments)
        try GitSafety.validate(GitRevision.sizeCommand(commit).arguments)
        #expect(GitSafety.prepared(["status"]) == ["status"])
        #expect(GitRevision.commitDiffCommand(commit).arguments.suffix(3) == ["--", "-x y.txt", "old.txt"])
    }

    // MARK: Real repositories

    @Test func historyFileVersionsAndDiffs() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: ["docs/old name.md": "# One\n"], message: "Add")
        try fixture.write(["docs/old name.md": "# One\n\nTwo\n"], in: repo)
        try fixture.commitAll(in: repo, message: "Edit")
        try fixture.run(["mv", "docs/old name.md", "docs/new näme.md"], in: repo)
        try fixture.commitAll(in: repo, message: "Rename")
        try fixture.write(["docs/new näme.md": "# One\n\nTwo\n\nThree\n"], in: repo)
        try fixture.commitAll(in: repo, message: "Extend")
        try fixture.write(["docs/new näme.md": "# One\n\nTwo\n\nThree\n\nFour\n"], in: repo) // local change

        let inspector = fixture.inspector
        let target = repo.appending(path: "docs/new näme.md")
        guard case .repository(let summary) = await inspector.state(for: target) else {
            Issue.record("Expected a repository")
            return
        }
        #expect(summary.hasHistory)
        #expect(summary.hasLocalChanges)

        let request = GitHistoryRequest(location: summary.location, limit: 50, followRenames: true)
        let page = try await inspector.history(request).get()
        #expect(page.commits.map(\.subject) == ["Extend", "Rename", "Edit", "Add"])
        #expect(page.commits.map(\.path) == ["docs/new näme.md", "docs/new näme.md", "docs/old name.md", "docs/old name.md"])
        #expect(page.commits[1].previousPath == "docs/old name.md")
        #expect(!page.hasMore)

        let firstTwo = try await inspector.history(GitHistoryRequest(location: summary.location, limit: 2, followRenames: true)).get()
        #expect(firstTwo.commits.map(\.subject) == ["Extend", "Rename"])
        #expect(firstTwo.hasMore)
        let unfollowed = try await inspector.history(GitHistoryRequest(location: summary.location, limit: 50, followRenames: false)).get()
        #expect(unfollowed.commits.map(\.subject) == ["Extend", "Rename"])

        // The file as committed before the rename, under its old name.
        let edit = page.commits[2]
        let fileRequest = GitRevisionRequest(target: target, location: summary.location, commit: edit, kind: .file)
        guard case .file(.markdown(let markdown)) = await inspector.revision(fileRequest) else {
            Issue.record("Expected the committed Markdown")
            return
        }
        #expect(markdown.source.text == "# One\n\nTwo\n")
        #expect(markdown.source.url.lastPathComponent == "old name.md")

        // What the rename commit changed, shown as a rename.
        let renameRequest = GitRevisionRequest(target: target, location: summary.location, commit: page.commits[1], kind: .changes)
        guard case .diff(let rename) = await inspector.revision(renameRequest) else {
            Issue.record("Expected a diff")
            return
        }
        #expect(rename.texts.first == "Renamed from docs/old name.md")
        #expect(!rename.text.contains("rename to"))

        let editChanges = GitRevisionRequest(target: target, location: summary.location, commit: edit, kind: .changes)
        guard case .diff(let editDiff) = await inspector.revision(editChanges) else {
            Issue.record("Expected a diff")
            return
        }
        #expect(editDiff.addedCount == 2)
        #expect(editDiff.removedCount == 0)

        let local = GitRevisionRequest(target: target, location: summary.location, commit: nil, kind: .changes)
        guard case .diff(let localDiff) = await inspector.revision(local) else {
            Issue.record("Expected the local diff")
            return
        }
        #expect(localDiff.rows.contains { $0.kind == .added && (localDiff.text as NSString).substring(with: $0.range) == "Four" })
        #expect(localDiff.addedCount == 2)
    }

    @Test func aCommittedFileMarksItsChanges() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let lines = (1...60).map { "let line\($0) = \"\($0)\"" }
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: [
            "a.swift": lines.joined(separator: "\n") + "\n", "b.md": "# B\n\nold\n", "c.json": "{\"a\": 1}\n", "gone.txt": "g\n",
            "crlf.txt": "one\r\ntwo\r\n", "bom.txt": "\u{FEFF}one\ntwo", "moved.txt": "same\ntext\n",
        ], message: "Add")
        var edited = lines
        edited[49] = "/* new"
        edited.insert("   comment */", at: 50)
        try fixture.write(["a.swift": edited.joined(separator: "\n") + "\n", "b.md": "# B\n\nnew\n", "c.json": "{\"a\": 2}\n",
                           "crlf.txt": "one\r\nTWO\r\n", "bom.txt": "\u{FEFF}one\nTWO"], in: repo)
        try Data([0x63, 0x61, 0x66, 0xE9, 0x0A]).write(to: repo.appending(path: "latin.txt")) // "café" in Latin-1
        try fixture.run(["rm", "-q", "gone.txt"], in: repo)
        try fixture.run(["mv", "moved.txt", "moved to.txt"], in: repo)
        try fixture.commitAll(in: repo, message: "Edit")

        let inspector = fixture.inspector
        guard case .repository(let summary) = await inspector.state(for: repo) else {
            Issue.record("Expected a repository")
            return
        }
        let commit = try #require(try await inspector.history(GitHistoryRequest(location: summary.location, limit: 1, followRenames: true)).get().commits.first)
        let files = try await inspector.commitFiles(GitCommitFilesRequest(location: summary.location, hash: commit.hash, isPartialClone: false)).get().files
        func file(_ path: String) async throws -> GitRevisionContent {
            let file = try #require(files.first { $0.path == path })
            return await inspector.revision(GitRevisionRequest(target: repo.appending(path: path), location: summary.location,
                                                               commit: commit.applied(to: file), kind: .file))
        }

        guard case .file(.text(let swift)) = try await file("a.swift") else { Issue.record("Expected text"); return }
        let changes = try #require(swift.changes)
        #expect(changes.isWholeFile)
        #expect(changes.rows.count == 62, "60 lines, one replaced by two")
        #expect(!changes.rows.contains { $0.kind == .gap || $0.kind == .note })
        #expect(changes.removedCount == 1 && changes.addedCount == 2)
        #expect(zip(changes.rows, changes.texts).filter { $0.0.kind != .removed }.map(\.1) == edited)
        // Colors follow their lines past the removed one, and a comment over two lines stays one.
        let text = changes.text as NSString
        #expect(changes.syntax.count > 60)
        #expect(changes.syntax.filter { $0.kind == .comment }.map { text.substring(with: $0.range) } == ["/* new", "   comment */"])
        #expect(changes.syntax.last.map { text.substring(with: $0.range) } == "\"60\"")

        guard case .file(.markdown(let markdown)) = try await file("b.md") else { Issue.record("Expected Markdown"); return }
        #expect(markdown.document != nil, "still renders")
        #expect(markdown.source.changes?.texts == ["# B", "", "old", "new"])
        guard case .file(.text(let json)) = try await file("c.json") else { Issue.record("Expected text"); return }
        #expect(json.structure != nil && json.changes != nil)
        for path in ["crlf.txt", "bom.txt"] {
            guard case .file(.text(let text)) = try await file(path) else { Issue.record("Expected text"); return }
            #expect(text.changes?.addedCount == 1, "\(path)")
        }

        // Deleted: only the lines it lost. Nothing to mark, or not UTF-8: the plain file.
        guard case .diff(let deleted) = try await file("gone.txt") else { Issue.record("Expected a diff"); return }
        #expect(deleted.removedCount == 1)
        for path in ["moved to.txt", "latin.txt"] {
            guard case .file(.text(let text)) = try await file(path) else { Issue.record("Expected text"); return }
            #expect(text.changes == nil, "\(path)")
        }
    }

    @Test func largeCommittedFilesAreCut() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let big = String(repeating: "0123456789abcdef\n", count: 200_000) // 3.4 MB
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: ["big.txt": big])
        let target = repo.appending(path: "big.txt")
        let inspector = fixture.inspector
        guard case .repository(let summary) = await inspector.state(for: target) else {
            Issue.record("Expected a repository")
            return
        }
        let commit = try #require(try await inspector.history(GitHistoryRequest(location: summary.location, limit: 5, followRenames: true)).get().commits.first)
        guard case .file(.text(let text)) = await inspector.revision(GitRevisionRequest(target: target, location: summary.location, commit: commit,
                                                                                         kind: .file)) else {
            Issue.record("Expected text")
            return
        }
        #expect(text.isTruncated)
        #expect(text.totalBytes == Int64(big.utf8.count))
        #expect(text.displayedBytes == PreviewLoader.Limits.standard.textBytes)
    }

    @Test func diffHelpersAndFiltersNeverRun() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let markers = try TemporaryDirectory("Markers")
        let scripts = try TemporaryDirectory("Scripts")
        func tripwire(_ name: String) throws -> String {
            let script = scripts.url.appending(path: name)
            try "#!/bin/sh\ntouch '\(markers.url.appending(path: name).path(percentEncoded: false))'\ncat\n"
                .write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path(percentEncoded: false))
            return script.path(percentEncoded: false)
        }
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: [
            ".gitattributes": "*.txt diff=evil filter=evil\n",
            "a.txt": "one\n",
        ])
        try fixture.write(["a.txt": "one\ntwo\n"], in: repo)
        try fixture.commitAll(in: repo, message: "Two")
        try fixture.write(["a.txt": "one\ntwo\nthree\n"], in: repo)
        for (key, name) in [("diff.external", "diff-external"), ("diff.evil.textconv", "textconv"), ("diff.evil.command", "diff-command"),
                            ("filter.evil.clean", "clean"), ("filter.evil.smudge", "smudge"), ("core.pager", "pager"),
                            ("gpg.program", "gpg"), ("core.fsmonitor", "fsmonitor")] {
            try fixture.run(["config", key, try tripwire(name)], in: repo)
        }
        try fixture.run(["config", "log.showSignature", "true"], in: repo)

        let before = try FilesystemSnapshot.capture(dir.url)
        let inspector = fixture.inspector
        let target = repo.appending(path: "a.txt")
        guard case .repository(let summary) = await inspector.state(for: target) else {
            Issue.record("Expected a repository")
            return
        }
        let page = try await inspector.history(GitHistoryRequest(location: summary.location, limit: 50, followRenames: true)).get()
        #expect(page.commits.count == 2)
        for commit in page.commits {
            for kind in [GitRevisionRequest.Kind.file, .changes] {
                let content = await inspector.revision(GitRevisionRequest(target: target, location: summary.location, commit: commit,
                                                                          kind: kind))
                if case .unavailable(let message) = content { Issue.record("\(kind): \(message)") }
            }
        }
        guard case .diff(let local) = await inspector.revision(GitRevisionRequest(target: target, location: summary.location, commit: nil,
                                                                                   kind: .changes)) else {
            Issue.record("Expected the local diff")
            return
        }
        #expect(zip(local.rows, local.texts).contains { $0.kind == .added && $1 == "three" })
        #expect(!local.text.contains("Binary"), "textconv or an external diff produced the output")

        #expect(try FilesystemSnapshot.capture(dir.url).differences(from: before) == [])
        #expect(try FileManager.default.contentsOfDirectory(atPath: markers.url.path(percentEncoded: false)) == [],
                "a repository-configured program ran")
    }
}

extension DiffPreview {
    /// Each row's text, as shown.
    var texts: [String] { rows.map { (text as NSString).substring(with: $0.range) } }
}
