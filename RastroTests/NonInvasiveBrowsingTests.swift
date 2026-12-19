import AppKit
import Foundation
import Testing
@testable import Rastro

/// SPEC.md: browsing must not modify visited files or create metadata in visited folders.
/// Exercises every service and the real tree/model against a fixture, then compares snapshots.
@MainActor
struct NonInvasiveBrowsingTests {
    @Test func browsingEverythingChangesNothingOnDisk() async throws {
        let dir = try TemporaryDirectory()
        try FixtureFactory.populate(dir)
        let before = try FilesystemSnapshot.capture(dir.url)

        // 1. Services: list every folder; preview and describe every entry (links not followed into loops).
        var folders = [dir.url]
        var visitedFiles = 0
        while let folder = folders.popLast() {
            guard let items = try? DirectoryReader.contents(of: folder) else { continue }
            for item in items {
                _ = PreviewLoader.load(item.url)
                _ = FileMetadata.load(item.url)
                visitedFiles += 1
                if item.isExpandable && !item.isSymbolicLink { folders.append(item.url) }
            }
        }
        #expect(visitedFiles > 25)

        // 2. The real model and tree: show hidden files, expand every folder, select every row.
        let defaults = UserDefaults(suiteName: "RastroTests.\(UUID().uuidString)")!
        let model = BrowserModel(defaults: defaults, homeURL: dir.url, initialScope: .folder(dir.url), discoversLocations: false)
        let outline = model.tree.outlineView
        _ = await waitUntil { outline.numberOfRows > 5 }
        model.showHiddenFiles = true
        var row = 0
        while row < outline.numberOfRows {
            if let node = outline.item(atRow: row) as? FileNode, node.isExpandable, !outline.isItemExpanded(node), node.item.name != "loop" {
                outline.expandItem(node)
                _ = await waitUntil(timeout: .seconds(2)) { node.children != nil }
            }
            row += 1
        }
        for row in 0..<outline.numberOfRows {
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            _ = await waitUntil(timeout: .seconds(2)) {
                if case .loading = model.preview { return false }
                return true
            }
        }
        // Markdown with a local image, rendered through the same bounded reader.
        model.select(dir.url.appending(path: "README.md"))
        model.goToParent()
        model.goBack()
        try await Task.sleep(for: .milliseconds(400)) // let watchers and refreshes settle

        let after = try FilesystemSnapshot.capture(dir.url)
        #expect(after.differences(from: before) == [])
        #expect(!after.paths.contains { $0.hasSuffix(".DS_Store") || $0.contains(".rastro") })
    }
}
