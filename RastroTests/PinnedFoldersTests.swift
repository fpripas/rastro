import AppKit
import Foundation
import Testing
@testable import Rastro

@MainActor
struct PinnedFoldersTests {
    let defaults = UserDefaults(suiteName: "RastroTests.\(UUID().uuidString)")!
    let dir: TemporaryDirectory

    init() throws {
        dir = try TemporaryDirectory()
        for name in ["beta", "alpha", "work/alpha"] {
            try dir.file("\(name)/.git/HEAD", "ref: refs/heads/main\n")
            try dir.file("\(name)/README.md", "# \(name)\n")
        }
        try dir.file("plain/a.txt", "a\n")
    }

    private func makeModel(pins: PinnedFolders? = nil, scope: Scope? = nil) -> BrowserModel {
        BrowserModel(defaults: defaults, pins: pins, homeURL: dir.url, initialScope: scope ?? .folder(dir.url), discoversLocations: false,
                     loadGit: { _ in .none })
    }

    private func names(_ model: BrowserModel) -> [String] {
        let outline = model.tree.outlineView
        return (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? FileNode)?.item.name }
    }

    private func cell(_ name: String, in model: BrowserModel) -> FileCellView? {
        let outline = model.tree.outlineView
        guard let row = (0..<outline.numberOfRows).first(where: { (outline.item(atRow: $0) as? FileNode)?.item.name == name }) else { return nil }
        return outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? FileCellView
    }

    private func pin(of cell: FileCellView) -> NSButton? {
        var views: [NSView] = [cell]
        while let view = views.popLast() {
            if let button = view as? NSButton { return button.isHidden ? nil : button }
            views.append(contentsOf: view.subviews)
        }
        return nil
    }

    @Test func pinsAreSavedSortedAndIgnoreTrailingSlashes() {
        let pins = PinnedFolders(defaults: defaults)
        pins.toggle(URL(filePath: "/x/repo10", directoryHint: .isDirectory))
        pins.toggle(URL(filePath: "/x/repo2", directoryHint: .notDirectory))
        #expect(pins.folders.map(\.pathKey) == ["/x/repo2", "/x/repo10"])
        #expect(pins.contains(URL(filePath: "/x/repo10")))
        #expect(PinnedFolders(defaults: defaults).folders.map(\.pathKey) == ["/x/repo2", "/x/repo10"])
        pins.toggle(URL(filePath: "/x/repo2/"))
        #expect(PinnedFolders(defaults: defaults).folders.map(\.pathKey) == ["/x/repo10"])
    }

    @Test func unsavedPinsLeaveThePreferencesAlone() {
        let before = UserDefaults.standard.stringArray(forKey: PinnedFolders.key)
        let pins = PinnedFolders(defaults: nil)
        #expect(pins.folders.isEmpty)
        pins.toggle(URL(filePath: "/x/repo"))
        #expect(pins.contains(URL(filePath: "/x/repo")))
        #expect(UserDefaults.standard.stringArray(forKey: PinnedFolders.key) == before)
    }

    @Test func onlyGitFoldersHaveAPinAndItPinsThem() async throws {
        let model = makeModel()
        #expect(await waitUntil { names(model).contains("plain") })
        let plain = try #require(cell("plain", in: model))
        #expect(pin(of: plain) == nil)
        let alpha = try #require(cell("alpha", in: model))
        let button = try #require(pin(of: alpha))
        button.performClick(nil)
        #expect(model.pins.folders.map(\.lastPathComponent) == ["alpha"])
        #expect(model.selection == nil, "pinning doesn't select")
        #expect(cell("alpha", in: model)?.accessibilityLabel()?.contains("pinned") == true)
    }

    @Test func pinnedListsTheFoldersAndFollowsChangesFromOtherWindows() async throws {
        let pins = PinnedFolders(defaults: defaults)
        let model = makeModel(pins: pins)
        let other = makeModel(pins: pins)
        model.goToPinned()
        #expect(model.currentShortcut == .pinned)
        #expect(!model.canGoToParent)
        #expect((model.tree.outlineView.item(atRow: 0) as? FileNode)?.isMessage == true, "says that nothing is pinned")

        other.pins.toggle(dir.url.appending(path: "beta"))
        other.pins.toggle(dir.url.appending(path: "alpha"))
        #expect(names(model) == ["alpha", "beta"])
        other.pins.toggle(dir.url.appending(path: "work/alpha"))
        #expect(Set(names(model)) == ["\(dir.url.lastPathComponent)/alpha", "work/alpha", "beta"], "same names show their folder")

        // A pinned folder opens and finds files like any other.
        let file = dir.url.appending(path: "beta/README.md")
        #expect(model.tree.canReveal(file))
        model.tree.reveal(file)
        #expect(await waitUntil { model.tree.selectedURL?.pathKey == file.pathKey })

        // Unpinning the folder that holds the selection clears it.
        model.select(dir.url.appending(path: "beta"))
        other.pins.toggle(dir.url.appending(path: "beta"))
        #expect(model.selection == nil)
        #expect(!names(model).contains("beta"))
    }

    @Test func goingBackLeavesPinnedAndItIsNotRemembered() {
        let model = makeModel()
        model.goToPinned()
        #expect(defaults.string(forKey: StartupOptions.lastFolderPathKey) == nil)
        model.goBack()
        #expect(model.scope == .folder(dir.url))
        model.goForward()
        #expect(model.scope == .pinned)
    }

    @Test func theContextMenuOffersPinningOnlyWhereItApplies() {
        let tree = FileTreeController(loadApplications: { _ in .none })
        let spy = TreeDelegateSpy()
        tree.delegate = spy
        let url = dir.url.appending(path: "alpha")
        let menu = NSMenu()
        tree.updateContextMenu(menu, for: url)
        #expect(!menu.items.contains { $0.title.contains("Pin") })
        tree.updateContextMenu(menu, for: url, isPinned: true)
        #expect(menu.items.last?.title == "Unpin Folder")
        tree.updateContextMenu(menu, for: url, isPinned: false)
        #expect(menu.items.last?.title == "Pin Folder")
        menu.performActionForItem(at: menu.numberOfItems - 1)
        #expect(spy.pinToggles == [url])
    }
}
