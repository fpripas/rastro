import AppKit
import Foundation
import Testing
@testable import Rastro

/// Git context in the window model: loaded off the main actor, never stale, copied exactly.
@MainActor
struct BrowserModelGitTests {
    let defaults = UserDefaults(suiteName: "RastroTests.\(UUID().uuidString)")!
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("RastroTests.\(UUID().uuidString)"))

    nonisolated private static func summary(root: String, path: String) -> GitState {
        let rootURL = URL(filePath: root, directoryHint: .isDirectory)
        let repository = GitRepository(rootURL: rootURL, gitDirectory: rootURL.appending(path: ".git"),
                                       commonDirectory: rootURL.appending(path: ".git"), superprojectURL: nil)
        return .repository(GitSummary(location: GitLocation(repository: repository, relativePath: path, isFolder: false)))
    }

    private func makeModel(scope: Scope, loadGit: @escaping BrowserModel.GitLoading) -> BrowserModel {
        BrowserModel(defaults: defaults, homeURL: URL(filePath: "/Users/someone"), initialScope: scope, discoversLocations: false,
                     loadPreview: { .unavailable(UnavailablePreview(url: $0, name: $0.lastPathComponent, kind: nil, size: nil, reason: .unsupportedType)) },
                     loadMetadata: { FileMetadata(url: $0, name: $0.lastPathComponent, kind: "Document", size: nil, created: nil, modified: nil,
                                                  isDirectory: false, isSymbolicLink: false, linkDestination: nil, exists: true) },
                     loadGit: loadGit)
    }

    @Test func copiesTheGitRelativePathOfTheSelection() async {
        let model = makeModel(scope: .folder(URL(filePath: "/repo"))) { url in
            Self.summary(root: "/repo", path: String(url.pathKey.dropFirst("/repo/".count)))
        }
        model.select(URL(filePath: "/repo/src/with space/ünï.txt"))
        #expect(!model.canCopyGitRelativePath, "nothing to copy until Git has answered")
        #expect(await waitUntil { model.canCopyGitRelativePath })
        model.copyGitRelativePath(to: pasteboard)
        #expect(pasteboard.string(forType: .string) == "src/with space/ünï.txt")
    }

    @Test func outsideARepositoryThereIsNothingToCopy() async {
        let model = makeModel(scope: .folder(URL(filePath: "/plain"))) { _ in .none }
        model.select(URL(filePath: "/plain/a.txt"))
        #expect(await waitUntil { model.gitTarget?.pathKey == "/plain/a.txt" })
        #expect(!model.canCopyGitRelativePath)
        pasteboard.clearContents()
        model.copyGitRelativePath(to: pasteboard)
        #expect(pasteboard.string(forType: .string) == nil)
    }

    @Test func aSlowAnswerForAnOldSelectionIsDropped() async {
        let model = makeModel(scope: .folder(URL(filePath: "/repo"))) { url in
            if url.lastPathComponent == "slow.txt" { try? await Task.sleep(for: .milliseconds(400)) }
            return Self.summary(root: "/repo", path: url.lastPathComponent)
        }
        model.select(URL(filePath: "/repo/slow.txt"))
        try? await Task.sleep(for: .milliseconds(120)) // past the delay: the slow lookup is running
        model.select(URL(filePath: "/repo/fast.txt"))
        #expect(await waitUntil { model.canCopyGitRelativePath })
        try? await Task.sleep(for: .milliseconds(500))
        #expect(model.currentGitLocation?.relativePath == "fast.txt")
        #expect(model.gitTarget?.pathKey == "/repo/fast.txt")
    }

    @Test func rapidSelectionStartsGitOnlyForWhereItRests() async {
        let counter = Counter()
        let model = makeModel(scope: .folder(URL(filePath: "/repo"))) { url in
            await counter.increment()
            return Self.summary(root: "/repo", path: url.lastPathComponent)
        }
        for index in 0..<20 { model.select(URL(filePath: "/repo/file\(index).txt")) }
        #expect(await waitUntil { model.canCopyGitRelativePath })
        #expect(model.currentGitLocation?.relativePath == "file19.txt")
        #expect(await counter.value <= 2)
    }

    @Test func clearingTheTargetClearsGit() async {
        let model = makeModel(scope: .locations) { _ in Self.summary(root: "/", path: ".") }
        model.select(URL(filePath: "/"))
        #expect(await waitUntil { model.canCopyGitRelativePath })
        model.select(nil)
        #expect(model.git == .none)
        #expect(!model.canCopyGitRelativePath)
    }

    nonisolated private static func trackedSummary(root: String = "/repo", path: String, status: GitFileState) -> GitState {
        guard case .repository(var summary) = summary(root: root, path: path) else { return .none }
        summary.branch = GitBranch(head: .branch("main"), commit: String(repeating: "f", count: 40))
        summary.status = .file(status)
        return .repository(summary)
    }

    nonisolated private static func commits(_ count: Int, path: String) -> [GitCommit] {
        (0..<count).map {
            GitCommit(hash: String(repeating: "\($0 % 10)", count: 40), shortHash: "c\($0)", author: "A", date: .now,
                      subject: "Commit \($0)", path: path, previousPath: nil, change: .modified)
        }
    }

    @Test func historyAndRevisionsFollowTheSelection() async throws {
        let requests = Locked<[GitHistoryRequest]>([])
        let revisions = Locked<[GitRevisionRequest]>([])
        let model = BrowserModel(
            defaults: defaults, homeURL: URL(filePath: "/Users/someone"), initialScope: .folder(URL(filePath: "/repo")), discoversLocations: false,
            loadPreview: { .unavailable(UnavailablePreview(url: $0, name: $0.lastPathComponent, kind: nil, size: nil, reason: .unsupportedType)) },
            loadMetadata: { FileMetadata(url: $0, name: $0.lastPathComponent, kind: "Document", size: nil, created: nil, modified: nil,
                                         isDirectory: false, isSymbolicLink: false, linkDestination: nil, exists: true) },
            loadGit: { url in
                switch url.lastPathComponent {
                case "new.txt": Self.trackedSummary(path: "new.txt", status: .untracked)
                case "edited.txt": Self.trackedSummary(path: "edited.txt", status: .changed(staged: nil, unstaged: .modified))
                default: Self.trackedSummary(path: url.lastPathComponent, status: .unmodified)
                }
            },
            loadHistory: { request in
                requests.withLock { $0.append(request) }
                let all = Self.commits(120, path: request.location.relativePath)
                return .success(GitHistoryPage(commits: Array(all.prefix(request.limit)), hasMore: request.limit < all.count, followsRenames: true))
            },
            loadRevision: { request in
                revisions.withLock { $0.append(request) }
                return .diff(DiffPreview(text: "+\(request.commit?.subject ?? "local")", isTruncated: false))
            }
        )

        model.select(URL(filePath: "/repo/clean.txt"))
        #expect(await waitUntil { model.commitHistory?.page?.commits.count == GitHistory.pageSize })
        #expect(!model.canShowLocalChanges)
        model.loadMoreHistory()
        #expect(await waitUntil { model.commitHistory?.page?.commits.count == 2 * GitHistory.pageSize })
        #expect(requests.withLock { $0.map(\.limit) } == [50, 100])

        let commit = try #require(model.commitHistory?.page?.commits[3])
        model.showRevision(commit)
        #expect(model.isShowingRevision)
        #expect(await waitUntil { if case .diff? = model.revision?.content { true } else { false } })
        #expect(model.revision?.request.kind == .changes)
        model.setRevisionKind(.file)
        #expect(await waitUntil { revisions.withLock { $0.last?.kind } == .file })
        model.showWorkingCopy()
        #expect(!model.isShowingRevision)

        // A new selection closes the revision and drops the old history.
        model.showRevision(commit)
        model.select(URL(filePath: "/repo/new.txt"))
        #expect(!model.isShowingRevision)
        #expect(await waitUntil { model.gitTarget?.lastPathComponent == "new.txt" })
        #expect(model.commitHistory == nil, "untracked files have no history")

        model.select(URL(filePath: "/repo/edited.txt"))
        #expect(await waitUntil { model.canShowLocalChanges })
        model.showLocalChanges()
        #expect(model.revision?.request.isLocalChanges == true)
        #expect(await waitUntil { revisions.withLock { $0.last?.commit == nil } })
        #expect(await waitUntil { model.commitHistory?.page?.commits.first?.path == "edited.txt" })
        let next = try #require(model.commitHistory?.page?.commits.first)
        model.showRevision(next)
        #expect(await waitUntil { revisions.withLock { $0.last?.kind } == .file }, "the File/Changes choice is kept")
    }

    @Test func commitsMadeElsewhereRefreshTheStatus() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: ["a.txt": "a\n"])
        try fixture.write(["a.txt": "changed\n"], in: repo)
        let inspector = fixture.inspector
        let model = BrowserModel(defaults: defaults, homeURL: dir.url, initialScope: .folder(repo), discoversLocations: false,
                                 loadGit: { await inspector.state(for: $0) },
                                 loadHistory: { await inspector.history($0) },
                                 loadRevision: { await inspector.revision($0) })
        func status() -> GitItemStatus? {
            if case .repository(let summary) = model.git { return summary.status }
            return nil
        }
        model.select(repo.appending(path: "a.txt"))
        #expect(await waitUntil { status() == .file(.changed(staged: nil, unstaged: .modified)) })

        // Only the Git directory changes; the selected file doesn't.
        try fixture.commitAll(in: repo, message: "Change")
        #expect(await waitUntil { status() == .file(.unmodified) })
        if case .repository(let summary) = model.git {
            #expect(summary.branch?.head == .branch("main"))
        }
    }

    @Test func committedRevisionFinishesWhenTheWorkingCopyRefreshes() async throws {
        let dir = try TemporaryDirectory()
        let file = try dir.file("tracked.txt", "Original\n")
        let (response, complete) = AsyncStream<Void>.makeStream()
        defer { complete.finish() }
        let revisionStarted = Locked(false)
        let commit = try #require(Self.commits(1, path: file.lastPathComponent).first)
        let root = dir.url.pathKey
        let model = BrowserModel(
            defaults: defaults, homeURL: dir.url, initialScope: .folder(dir.url), discoversLocations: false,
            loadGit: { url in Self.trackedSummary(root: root, path: url.lastPathComponent, status: .unmodified) },
            loadHistory: { _ in .success(GitHistoryPage(commits: [commit], hasMore: false, followsRenames: true)) },
            loadRevision: { _ in
                revisionStarted.withLock { $0 = true }
                var pending = response.makeAsyncIterator()
                _ = await pending.next()
                return .diff(DiffPreview(text: "+From commit\n", isTruncated: false))
            }
        )
        model.select(file)
        try #require(await waitUntil {
            if case .loaded(.text(let text)) = model.preview { return text.url == file && model.currentGitSummary != nil }
            return false
        })
        model.showRevision(commit)
        try #require(await waitUntil { revisionStarted.withLock { $0 } })

        try Data("Working copy changed\n".utf8).write(to: file, options: .atomic)
        try #require(await waitUntil {
            if case .loaded(.text(let text)) = model.preview { return text.text == "Working copy changed\n" }
            return false
        })
        complete.yield(())

        #expect(await waitUntil {
            if case .diff? = model.revision?.content { return true }
            return false
        })
        #expect(model.revision?.request.commit == commit)
    }

    @Test func realRepositoryEndToEnd() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: ["docs/read me.md": "# Hi\n"])
        let inspector = fixture.inspector
        let model = BrowserModel(defaults: defaults, homeURL: dir.url, initialScope: .folder(repo), discoversLocations: false,
                                 loadGit: { await inspector.state(for: $0) },
                                 loadHistory: { await inspector.history($0) },
                                 loadRevision: { await inspector.revision($0) })
        model.select(repo.appending(path: "docs/read me.md"))
        #expect(await waitUntil { model.canCopyGitRelativePath })
        model.copyGitRelativePath(to: pasteboard)
        #expect(pasteboard.string(forType: .string) == "docs/read me.md")
        if case .repository(let summary) = model.git {
            #expect(summary.location.repository.rootURL.pathKey == repo.pathKey)
        }
    }
}

private actor Counter {
    private(set) var value = 0
    func increment() { value += 1 }
}
