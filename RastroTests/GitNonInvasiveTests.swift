import Foundation
import Testing
@testable import Rastro

/// SPEC.md: Git context must never change a repository, Git configuration or anything else on disk,
/// and must never run helpers that a repository or the user's config names.
@MainActor
struct GitNonInvasiveTests {
    /// Writes a script that records that it ran, in a folder outside every repository.
    private static func tripwire(_ name: String, markers: TemporaryDirectory, scripts: TemporaryDirectory) throws -> String {
        let marker = markers.url.appending(path: name).path(percentEncoded: false)
        let script = try scripts.file(name, "#!/bin/sh\ntouch '\(marker)'\nexit 0\n")
        try scripts.setPermissions(name, 0o755)
        return script.path(percentEncoded: false)
    }

    @Test func gitLookupsChangeNothingAndRunNoHelpers() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let markers = try TemporaryDirectory("Markers")
        let scripts = try TemporaryDirectory("Scripts")

        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: [
            ".gitignore": "build/\n*.log\n",
            "src/main.swift": "print(1)\n",
            "with space/ünïcödé.txt": "u\n",
            "README.md": "# Repo\n",
        ])
        try fixture.write(["README.md": "# Repo\n\nOne\n"], in: repo)
        try fixture.commitAll(in: repo, message: "Second")
        try fixture.makeRepository(at: repo.appending(path: "nested"), files: ["inner.txt": "i\n"])
        try fixture.run(["worktree", "add", "-q", "-b", "feature", "../linked"], in: repo)
        try dir.file("repo/build/output.o", "o\n")
        try dir.file("repo/debug.log", "l\n")
        try dir.file("repo/untracked.txt", "u\n")
        try dir.file("repo/src/main.swift", "print(2)\n") // modified, unstaged
        try dir.file("repo/README.md", "# Repo\n\nTwo\n") // modified, same size

        // Repository and user config that would run programs if Git honored them.
        try fixture.run(["config", "core.fsmonitor", try Self.tripwire("repo-fsmonitor", markers: markers, scripts: scripts)], in: repo)
        try fixture.run(["config", "core.pager", try Self.tripwire("repo-pager", markers: markers, scripts: scripts)], in: repo)
        try fixture.run(["config", "credential.helper", try Self.tripwire("repo-credential", markers: markers, scripts: scripts)], in: repo)
        // Filters on files whose content Git has to read (same size, different content).
        try fixture.run(["config", "filter.evil.clean", try Self.tripwire("repo-filter-clean", markers: markers, scripts: scripts)], in: repo)
        try fixture.run(["config", "filter.evil.process", try Self.tripwire("repo-filter-process", markers: markers, scripts: scripts)], in: repo)
        try fixture.run(["config", "filter.evil.required", "true"], in: repo)
        try fixture.run(["config", "diff.external", try Self.tripwire("repo-diff-external", markers: markers, scripts: scripts)], in: repo)
        try fixture.run(["config", "diff.evil.textconv", try Self.tripwire("repo-textconv", markers: markers, scripts: scripts)], in: repo)
        try fixture.run(["config", "gpg.program", try Self.tripwire("repo-gpg", markers: markers, scripts: scripts)], in: repo)
        try fixture.run(["config", "log.showSignature", "true"], in: repo)
        try dir.file("repo/.gitattributes", "*.swift filter=evil diff=evil\n*.txt filter=userfilter diff=evil\n*.md filter=evil diff=evil\n")
        try dir.file("repo/with space/ünïcödé.txt", "x\n") // same size as committed
        // A partial clone whose promisor remote would run a program if Git ever tried to fetch.
        let promisor = try fixture.makeRepository(at: dir.url.appending(path: "promisor"), files: ["p.txt": "p\n"])
        try fixture.run(["config", "core.repositoryformatversion", "1"], in: repo)
        try fixture.run(["config", "extensions.partialClone", "origin"], in: repo)
        try fixture.run(["config", "remote.origin.url", promisor.path(percentEncoded: false)], in: repo)
        try fixture.run(["config", "remote.origin.promisor", "true"], in: repo)
        try fixture.run(["config", "remote.origin.uploadpack", try Self.tripwire("repo-uploadpack", markers: markers, scripts: scripts)], in: repo)
        try fixture.home.file(".gitconfig", """
        [core]
        \tfsmonitor = \(try Self.tripwire("user-fsmonitor", markers: markers, scripts: scripts))
        \thooksPath = \(scripts.url.path(percentEncoded: false))
        [filter "userfilter"]
        \tclean = \(try Self.tripwire("user-filter-clean", markers: markers, scripts: scripts))
        \tsmudge = \(try Self.tripwire("user-filter-smudge", markers: markers, scripts: scripts))
        """)
        for hook in ["post-index-change", "post-checkout", "reference-transaction"] {
            _ = try Self.tripwire(hook, markers: markers, scripts: scripts)
        }

        let before = try FilesystemSnapshot.capture(dir.url)
        let homeBefore = try FilesystemSnapshot.capture(fixture.home.url)

        // Every file and folder, Git metadata included, through the inspector the app uses.
        let inspector = fixture.inspector
        var lookups = 0
        let enumerator = FileManager.default.enumerator(at: dir.url, includingPropertiesForKeys: nil)!
        var urls = [dir.url]
        while let url = enumerator.nextObject() as? URL { urls.append(url) }
        for url in urls {
            _ = await inspector.state(for: url)
            lookups += 1
        }
        #expect(lookups > 40)

        // The real model and tree: browse the repository and select every row.
        let defaults = UserDefaults(suiteName: "RastroTests.\(UUID().uuidString)")!
        let model = BrowserModel(defaults: defaults, homeURL: dir.url, initialScope: .folder(repo), discoversLocations: false,
                                 loadGit: { await inspector.state(for: $0) },
                                 loadHistory: { await inspector.history($0) },
                                 loadCommitFiles: { await inspector.commitFiles($0) },
                                 loadRevision: { await inspector.revision($0) })
        model.showHiddenFiles = true
        let outline = model.tree.outlineView
        _ = await waitUntil { outline.numberOfRows > 5 }
        var revisions = 0
        var folderFiles = 0
        // Opening a commit's file expands folders, so rows are looked up again each time.
        for item in (0..<outline.numberOfRows).compactMap({ outline.item(atRow: $0) }) {
            outline.selectRowIndexes(IndexSet(integer: outline.row(forItem: item)), byExtendingSelection: false)
            let target = model.target
            _ = await waitUntil(timeout: .seconds(2)) { model.gitTarget?.pathKey == target?.pathKey }
            // History, each commit as a file and as changes, and local changes.
            guard model.currentGitSummary?.hasHistory == true else { continue }
            _ = await waitUntil(timeout: .seconds(2)) { model.commitHistory?.isLoading == false }
            // A folder's commits: open each one and every file it changed.
            if model.commitHistory?.isFolder == true {
                for commit in model.commitHistory?.page?.commits ?? [] {
                    model.toggleCommit(commit)
                    _ = await waitUntil(timeout: .seconds(2)) { if case .loaded? = model.commitHistory?.files[commit.hash] { true } else { false } }
                    guard case .loaded(let list)? = model.commitHistory?.files[commit.hash] else { continue }
                    for file in list.files {
                        model.showCommitFile(file, in: commit)
                        _ = await waitUntil(timeout: .seconds(2)) { model.revision?.content != nil }
                        folderFiles += 1
                    }
                }
                continue
            }
            for commit in model.commitHistory?.page?.commits ?? [] {
                for kind in [GitRevisionRequest.Kind.file, .changes] {
                    model.setRevisionKind(kind)
                    model.showRevision(commit)
                    _ = await waitUntil(timeout: .seconds(2)) { model.revision?.content != nil }
                    revisions += 1
                }
            }
            if model.canShowLocalChanges {
                model.showLocalChanges()
                _ = await waitUntil(timeout: .seconds(2)) { model.revision?.content != nil }
                revisions += 1
            }
            model.showWorkingCopy()
        }
        #expect(folderFiles > 0)
        #expect(revisions >= 7) // .gitignore: 1 commit × 2; README.md: 2 commits × 2 and local changes
        try await Task.sleep(for: .milliseconds(300))

        #expect(try FilesystemSnapshot.capture(dir.url).differences(from: before) == [])
        #expect(try FilesystemSnapshot.capture(fixture.home.url).differences(from: homeBefore) == [])
        #expect(try FileManager.default.contentsOfDirectory(atPath: markers.url.path(percentEncoded: false)) == [],
                "a repository- or user-configured program ran")
    }
}
