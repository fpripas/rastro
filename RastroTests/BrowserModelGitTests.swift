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

    @Test func commitsMadeElsewhereRefreshTheStatus() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: ["a.txt": "a\n"])
        try fixture.write(["a.txt": "changed\n"], in: repo)
        let inspector = fixture.inspector
        let model = BrowserModel(defaults: defaults, homeURL: dir.url, initialScope: .folder(repo), discoversLocations: false,
                                 loadGit: { await inspector.state(for: $0) })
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

    @Test func realRepositoryEndToEnd() async throws {
        let fixture = try await GitFixture.make()
        let dir = try TemporaryDirectory()
        let repo = try fixture.makeRepository(at: dir.url.appending(path: "repo"), files: ["docs/read me.md": "# Hi\n"])
        let inspector = fixture.inspector
        let model = BrowserModel(defaults: defaults, homeURL: dir.url, initialScope: .folder(repo), discoversLocations: false,
                                 loadGit: { await inspector.state(for: $0) })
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
