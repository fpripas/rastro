import Darwin
import Foundation
import Testing
@testable import Rastro

/// Adversarial and failure cases: partial clones that must never fetch, damaged repositories,
/// unusual file names, and Git processes that must stop when the selection moves on.
struct GitHardeningTests {
    private func summary(_ url: URL, _ inspector: GitInspector, sourceLocation: SourceLocation = #_sourceLocation) async -> GitSummary? {
        let state = await inspector.state(for: url)
        guard case .repository(let summary) = state else {
            Issue.record("Expected a repository, got \(state)", sourceLocation: sourceLocation)
            return nil
        }
        return summary
    }

    private func tripwire(_ name: String, markers: TemporaryDirectory, scripts: TemporaryDirectory) throws -> String {
        let script = scripts.url.appending(path: name)
        try "#!/bin/sh\ntouch '\(markers.url.appending(path: name).path(percentEncoded: false))'\nexit 1\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path(percentEncoded: false))
        return script.path(percentEncoded: false)
    }

    @Test func partialClonesNeverFetch() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let markers = try TemporaryDirectory("Markers")
        let scripts = try TemporaryDirectory("Scripts")
        let origin = try fixture.makeRepository(at: dir.url.appending(path: "origin"), files: ["docs/a.txt": "one\n"])
        try fixture.write(["docs/a.txt": "one\ntwo\n"], in: origin)
        try fixture.commitAll(in: origin, message: "Two")
        try fixture.run(["config", "uploadpack.allowFilter", "true"], in: origin)
        try fixture.run(["clone", "-q", "--filter=blob:none", "file://\(origin.path(percentEncoded: false))", "clone"], in: dir.url)
        let clone = dir.url.appending(path: "clone")
        // If Git ever tried to fetch a missing object, this would run.
        try fixture.run(["config", "remote.origin.uploadpack", try tripwire("upload-pack", markers: markers, scripts: scripts)], in: clone)
        let before = try FilesystemSnapshot.capture(clone)

        let inspector = fixture.inspector
        let target = clone.appending(path: "docs/a.txt")
        let file = try #require(await summary(target, inspector))
        #expect(file.isPartialClone)
        #expect(file.status == .file(.unmodified))

        let page = try await inspector.history(GitHistoryRequest(location: file.location, limit: 50, followRenames: !file.isPartialClone)).get()
        #expect(page.commits.map(\.subject) == ["Two", "Initial commit"])
        #expect(!page.followsRenames)

        // The checked-out version is here; the older one isn't, and is never downloaded.
        func revision(_ commit: GitCommit, _ kind: GitRevisionRequest.Kind) async -> GitRevisionContent {
            await inspector.revision(GitRevisionRequest(target: target, location: file.location, commit: commit, kind: kind, filterOverrides: [],
                                                        isPartialClone: file.isPartialClone))
        }
        guard case .file(.text(let current)) = await revision(page.commits[0], .file) else {
            Issue.record("Expected the checked-out version")
            return
        }
        #expect(current.text == "one\ntwo\n")
        for (commit, kind) in [(page.commits[1], GitRevisionRequest.Kind.file), (page.commits[0], .changes)] {
            guard case .unavailable(let message) = await revision(commit, kind) else {
                Issue.record("A missing object must not be shown or fetched (\(kind))")
                continue
            }
            #expect(message.contains("partial clone"))
        }

        #expect(try FilesystemSnapshot.capture(clone).differences(from: before) == [])
        #expect(try FileManager.default.contentsOfDirectory(atPath: markers.url.path(percentEncoded: false)) == [], "Git tried to fetch")
    }

    @Test func damagedRepositoriesDegrade() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let inspector = fixture.inspector

        // A corrupt index: no status, but history still works.
        let indexRepo = try fixture.makeRepository(at: dir.url.appending(path: "index"), files: ["a.txt": "a\n"])
        try Data("not an index".utf8).write(to: indexRepo.appending(path: ".git/index"))
        let damaged = try #require(await summary(indexRepo.appending(path: "a.txt"), inspector))
        #expect(damaged.status == nil)
        #expect(damaged.statusNote != nil)
        #expect(damaged.branch == nil)

        // A malformed config: Git can't describe the item, and says so in one line.
        let configRepo = try fixture.makeRepository(at: dir.url.appending(path: "config"), files: ["a.txt": "a\n"])
        try Data("[core\nthis is not config".utf8).write(to: configRepo.appending(path: ".git/config"))
        guard case .unavailable(let message) = await inspector.state(for: configRepo.appending(path: "a.txt")) else {
            Issue.record("Expected a note for a malformed config")
            return
        }
        #expect(!message.isEmpty)

        // A missing object: the committed version can't be shown, nothing else breaks.
        let objectRepo = try fixture.makeRepository(at: dir.url.appending(path: "object"), files: ["a.txt": "a\n"])
        let file = try #require(await summary(objectRepo.appending(path: "a.txt"), inspector))
        let commit = try #require(try await inspector.history(GitHistoryRequest(location: file.location, limit: 5, followRenames: true)).get().commits.first)
        let blob = try fixture.run(["rev-parse", "\(commit.hash):a.txt"], in: objectRepo).trimmingCharacters(in: .whitespacesAndNewlines)
        try FileManager.default.removeItem(at: objectRepo.appending(path: ".git/objects/\(blob.prefix(2))/\(blob.dropFirst(2))"))
        guard case .unavailable = await inspector.revision(GitRevisionRequest(target: objectRepo.appending(path: "a.txt"), location: file.location,
                                                                              commit: commit, kind: .file, filterOverrides: [])) else {
            Issue.record("Expected a missing object to be reported")
            return
        }

        // HEAD that isn't a ref or a hash: Git no longer sees a repository, so Rastro shows none.
        let headRepo = try fixture.makeRepository(at: dir.url.appending(path: "head"), files: ["a.txt": "a\n"])
        try Data("garbage\n".utf8).write(to: headRepo.appending(path: ".git/HEAD"))
        let state = await inspector.state(for: headRepo.appending(path: "a.txt"))
        #expect(state == .none || { if case .unavailable = state { true } else { false } }())
    }

    @Test func unusualFileNames() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let names = ["line\nbreak.txt", "-rf --output=x.txt", "tab\there.txt", "emoji 🧭.md", " leading space.txt", "quote\"d 'name'.txt"]
        var files: [String: String] = [:]
        for name in names { files["odd/\(name)"] = "one\n" }
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: files)
        for name in names { try fixture.write(["odd/\(name)": "one\ntwo\n"], in: repo) }
        try fixture.commitAll(in: repo, message: "Two")
        try fixture.write(["odd/\(names[0])": "one\ntwo\nthree\n"], in: repo)

        let inspector = fixture.inspector
        for name in names {
            let target = repo.appending(path: "odd").appending(path: name)
            let file = try #require(await summary(target, inspector))
            #expect(file.location.relativePath == "odd/\(name)")
            #expect(file.status != nil, "\(name)")
            let page = try await inspector.history(GitHistoryRequest(location: file.location, limit: 10, followRenames: true)).get()
            #expect(page.commits.count == 2, "\(name)")
            #expect(page.commits.allSatisfy { $0.path == "odd/\(name)" }, "\(name)")
            let request = GitRevisionRequest(target: target, location: file.location, commit: page.commits[1], kind: .file, filterOverrides: [])
            switch await inspector.revision(request) {
            case .file(.text(let text)): #expect(text.text == "one\n", "\(name)")
            case .file(.markdown(let markdown)): #expect(markdown.source.text == "one\n", "\(name)")
            default: Issue.record("Expected the committed text for \(name)")
            }
            guard case .diff(let diff) = await inspector.revision(GitRevisionRequest(target: target, location: file.location, commit: page.commits[0],
                                                                                     kind: .changes, filterOverrides: [])) else {
                Issue.record("Expected a diff for \(name)")
                continue
            }
            #expect(diff.addedCount == 1, "\(name)")
        }
        let modified = try #require(await summary(repo.appending(path: "odd").appending(path: names[0]), inspector))
        #expect(modified.status == .file(.changed(staged: nil, unstaged: .modified)))
    }

    /// A Git that never answers: moving the selection must stop it, not leave it running.
    @MainActor
    @Test func gitStopsWhenTheSelectionMovesOn() async throws {
        let dir = try TemporaryDirectory()
        let pids = try TemporaryDirectory("Pids")
        try dir.file("a.txt", "a\n")
        try dir.file("b.txt", "b\n")
        let script = dir.url.appending(path: "slow-git")
        try "#!/bin/sh\necho $$ > '\(pids.url.path(percentEncoded: false))/'$$\nexec /bin/sleep 30\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path(percentEncoded: false))
        let executable = GitExecutable(url: script, version: GitVersion(major: 2, minor: 50, patch: 0))
        let inspector = GitInspector { .success(GitRunner(executable: executable, environment: GitSafety.environment(home: NSTemporaryDirectory(), inherited: [:]))) }

        let defaults = UserDefaults(suiteName: "RastroTests.\(UUID().uuidString)")!
        let model = BrowserModel(defaults: defaults, homeURL: dir.url, initialScope: .folder(dir.url), discoversLocations: false,
                                 loadGit: { await inspector.state(for: $0) },
                                 loadHistory: { await inspector.history($0) },
                                 loadRevision: { await inspector.revision($0) })
        func started() -> [Int32] {
            ((try? FileManager.default.contentsOfDirectory(atPath: pids.url.path(percentEncoded: false))) ?? []).compactMap { Int32($0) }
        }
        func isRunning(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

        model.select(dir.url.appending(path: "a.txt"))
        #expect(await waitUntil { started().count == 1 })
        let first = try #require(started().first)
        #expect(isRunning(first))

        model.select(dir.url.appending(path: "b.txt"))
        #expect(await waitUntil(timeout: .seconds(3)) { !isRunning(first) }, "Git kept running after the selection changed")
        #expect(await waitUntil { started().count == 2 })
        let second = try #require(started().first { $0 != first })

        model.select(nil)
        #expect(await waitUntil(timeout: .seconds(3)) { !isRunning(second) })
    }
}
