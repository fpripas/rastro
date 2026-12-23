import AppKit
import Foundation
import Testing
@testable import Rastro

@MainActor
final class TreeDelegateSpy: FileTreeControllerDelegate {
    var selections: [URL?] = []
    var opened: [URL] = []
    var pinToggles: [URL] = []
    func fileTree(_ tree: FileTreeController, didSelect url: URL?) { selections.append(url) }
    func fileTree(_ tree: FileTreeController, didClick url: URL) {}
    func fileTree(_ tree: FileTreeController, didTogglePinOf url: URL) { pinToggles.append(url) }
    func fileTree(_ tree: FileTreeController, didOpenFolder url: URL) { opened.append(url) }
    func fileTreeDidRequestPreviewFocus(_ tree: FileTreeController) {}
    func fileTreeDidRequestParent(_ tree: FileTreeController) {}
    func fileTreeDidRequestBack(_ tree: FileTreeController) {}
    func fileTreeDidRequestForward(_ tree: FileTreeController) {}
}

@MainActor
struct FileTreeControllerTests {
    let dir: TemporaryDirectory
    let tree = FileTreeController()
    let spy = TreeDelegateSpy()

    init() throws {
        dir = try TemporaryDirectory()
        try FixtureFactory.populate(dir)
        tree.delegate = spy
    }

    private var names: [String] {
        (0..<tree.outlineView.numberOfRows).compactMap { (tree.outlineView.item(atRow: $0) as? FileNode)?.item.name }
    }

    private func node(named name: String) -> FileNode? {
        (0..<tree.outlineView.numberOfRows).lazy.compactMap { self.tree.outlineView.item(atRow: $0) as? FileNode }.first { $0.item.name == name }
    }

    private func requireNode(_ name: String) throws -> FileNode {
        try #require(node(named: name))
    }

    private func open() async {
        tree.setScope(.folder(dir.url), selecting: nil, expanded: [])
        _ = await waitUntil { names.contains("README.md") }
    }

    @Test func listsTopLevelLazilyWithoutHiddenFiles() async throws {
        await open()
        #expect(names.prefix(5).contains("docs"))
        #expect(!names.contains(".env"))
        #expect(!names.contains("guide.md"), "children load only when expanded")
        #expect(try requireNode("docs").children == nil)
    }

    @Test func hiddenFilesToggle() async throws {
        await open()
        tree.setShowsHiddenFiles(true)
        #expect(names.contains(".env"))
        #expect(names.contains(".config"))
        tree.setShowsHiddenFiles(false)
        #expect(!names.contains(".env"))
    }

    @Test func expandingLoadsChildren() async throws {
        await open()
        tree.outlineView.expandItem(try requireNode("docs"))
        #expect(await waitUntil { names.contains("guide.md") })
        #expect(try requireNode("nested").children == nil)
    }

    @Test func collapseAllKeepsScopeAndMovesSelectionToTheVisibleAncestor() async throws {
        await open()
        let docs = try requireNode("docs")
        let source = try requireNode("src")
        tree.outlineView.expandItem(docs)
        tree.outlineView.expandItem(source)
        #expect(await waitUntil { names.contains("nested") && names.contains("main.swift") })
        let nested = try requireNode("nested")
        tree.outlineView.expandItem(nested)
        #expect(await waitUntil { names.contains("deep") })
        tree.select(try requireNode("deep").item.url)

        tree.collapseAllFolders()

        #expect(tree.scope == .folder(dir.url))
        #expect(tree.expandedURLs().isEmpty)
        #expect(tree.selectedURL?.pathKey == docs.item.url.pathKey)
        #expect(spy.selections.last??.pathKey == docs.item.url.pathKey)
        #expect(!names.contains("main.swift") && !names.contains("deep"))
        tree.outlineView.expandItem(docs)
        #expect(names.contains("nested"))
        #expect(!names.contains("deep"), "Reopening a parent keeps its descendants collapsed")
    }

    @Test(arguments: [true, false])
    func leavingAFolderCancelsItsReader(changeScope: Bool) async throws {
        let docs = dir.url.appending(path: "docs")
        let reads = Locked(0)
        let wasCancelled = Locked(false)
        let resume = DispatchSemaphore(value: 0)
        let tree = FileTreeController { url throws(DirectoryReadError) in
            if url.pathKey == docs.pathKey {
                let firstRead = reads.withLock { count in
                    count += 1
                    return count == 1
                }
                if firstRead {
                    _ = resume.wait(timeout: .now() + 5)
                    wasCancelled.withLock { $0 = Task.isCancelled }
                }
            }
            return try DirectoryReader.contents(of: url)
        }
        defer { resume.signal() }
        tree.setScope(.folder(dir.url), selecting: nil, expanded: [])
        #expect(await waitUntil { tree.root.children != nil })
        let node = try #require(tree.root.children?.first { $0.item.url.pathKey == docs.pathKey })
        tree.outlineView.expandItem(node)
        #expect(await waitUntil { reads.withLock { $0 } == 1 })
        if changeScope {
            tree.setScope(.locations, selecting: nil, expanded: [])
        } else {
            tree.outlineView.collapseItem(node)
        }
        resume.signal()
        #expect(await waitUntil { wasCancelled.withLock { $0 } })
        #expect(node.children == nil)
        #expect(!node.isLoading)
        if !changeScope {
            tree.outlineView.expandItem(node)
            #expect(await waitUntil { node.children?.contains { $0.item.name == "guide.md" } == true })
        }
    }

    @Test func unreadableFolderShowsAMessageRow() async throws {
        await open()
        tree.outlineView.expandItem(try requireNode("locked"))
        #expect(await waitUntil { names.contains { $0.contains("permission") } })
    }

    @Test func symlinkLoopIsNotExpanded() async throws {
        await open()
        tree.outlineView.expandItem(try requireNode("docs"))
        _ = await waitUntil { node(named: "loop") != nil }
        tree.outlineView.expandItem(try requireNode("loop"))
        #expect(await waitUntil { names.contains { $0.contains("enclosing folder") } })
    }

    @Test func externalChangesAppearAndSelectionSurvives() async throws {
        await open()
        tree.select(dir.url.appending(path: "README.md"))
        #expect(tree.selectedURL?.lastPathComponent == "README.md")

        try dir.file("new-file.txt", "new")
        #expect(await waitUntil { names.contains("new-file.txt") })
        try FileManager.default.removeItem(at: dir.url.appending(path: "notes.txt"))
        #expect(await waitUntil { !names.contains("notes.txt") })
        #expect(tree.selectedURL?.lastPathComponent == "README.md")
    }

    @Test func restoresExpansionAndSelection() async throws {
        let guide = dir.url.appending(path: "docs/guide.md")
        tree.setScope(.folder(dir.url), selecting: guide, expanded: [dir.url.appending(path: "docs")])
        #expect(await waitUntil { tree.selectedURL?.pathKey == guide.pathKey })
        #expect(tree.expandedURLs().map(\.lastPathComponent) == ["docs"])
        #expect(spy.selections.last??.pathKey == guide.pathKey)
    }

    @Test func userSelectionIsReported() async throws {
        await open()
        let row = tree.outlineView.row(forItem: try requireNode("notes.txt"))
        tree.outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        #expect(spy.selections.last??.lastPathComponent == "notes.txt")
    }

    @Test func locationsScope() async throws {
        let home = Location(url: dir.url, name: "Fixture", kind: .home)
        tree.setLocations([home])
        tree.setScope(.locations, selecting: dir.url, expanded: [])
        #expect(names == ["Fixture"])
        #expect(tree.selectedURL?.pathKey == dir.url.pathKey)
        tree.outlineView.expandItem(try requireNode("Fixture"))
        #expect(await waitUntil { names.contains("README.md") })
    }
}
