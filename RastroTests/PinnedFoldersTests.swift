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

    @Test func anyFolderCanBePinnedAndPinningShowsItInPinned() async throws {
        try dir.file("file.txt", "f\n")
        let model = makeModel()
        #expect(await waitUntil { names(model).contains("plain") })
        let file = try #require(cell("file.txt", in: model))
        #expect(pin(of: file) == nil, "files have no pin")

        let plain = try #require(cell("plain", in: model))
        try #require(pin(of: plain)).performClick(nil)
        #expect(model.pins.folders.map(\.lastPathComponent) == ["plain"])
        #expect(model.scope == .pinned)
        #expect(model.selection?.lastPathComponent == "plain")
        #expect(model.tree.selectedURL?.lastPathComponent == "plain")

        // Back returns to where the folder was, now marked as pinned; unpinning there goes nowhere.
        model.goBack()
        #expect(await waitUntil { names(model).contains("alpha") })
        let pinned = try #require(cell("plain", in: model))
        #expect(pinned.accessibilityLabel()?.contains("pinned") == true)
        try #require(pin(of: pinned)).performClick(nil)
        #expect(model.pins.folders.isEmpty)
        #expect(model.scope == .folder(dir.url))
    }

    @Test func pinningInAnotherWindowDoesNotMoveThisOne() {
        let pins = PinnedFolders(defaults: defaults)
        let model = makeModel(pins: pins)
        let other = makeModel(pins: pins)
        other.fileTree(other.tree, didTogglePinOf: dir.url.appending(path: "alpha"))
        #expect(other.scope == .pinned)
        #expect(model.scope == .folder(dir.url))
    }

    @Test func theFileMenuPinsFoldersButNotFiles() async throws {
        try dir.file("file.txt", "f\n")
        let model = makeModel()
        model.select(dir.url.appending(path: "file.txt"))
        #expect(await waitUntil { if case .loaded(.text) = model.preview { true } else { false } })
        #expect(!model.canTogglePin)
        model.select(dir.url.appending(path: "plain"))
        #expect(await waitUntil { model.canTogglePin })
        model.togglePin()
        #expect(model.scope == .pinned)
        #expect(model.isTargetPinned && model.canTogglePin)
    }

    @Test func thePinShowsOnPinnedFoldersAndUnderThePointer() async throws {
        let model = makeModel()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = model.tree.scrollView
        #expect(await waitUntil { names(model).contains("plain") })
        window.layoutIfNeeded()
        let outline = model.tree.outlineView
        func shown() -> [String] {
            (0..<outline.numberOfRows).compactMap { row in
                guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? FileCellView,
                      let pin = pin(of: cell), pin.alphaValue > 0 else { return nil }
                return (outline.item(atRow: row) as? FileNode)?.item.name
            }
        }
        func point(_ row: Int) -> NSPoint {
            let rect = outline.rect(ofRow: row)
            return outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        }
        #expect(shown().isEmpty)
        outline.hover(at: point(1))
        #expect(shown() == [names(model)[1]])
        outline.hover(at: point(0))
        #expect(shown() == [names(model)[0]])
        outline.hover(at: nil)
        #expect(shown().isEmpty)

        // A pinned folder keeps its pin without the pointer, and loses it when unpinned.
        let all = names(model)
        let folder = dir.url.appending(path: all[1])
        model.pins.toggle(folder)
        #expect(await waitUntil { shown() == [all[1]] })
        outline.hover(at: point(0))
        #expect(shown() == [all[0], all[1]])
        outline.hover(at: nil)
        #expect(shown() == [all[1]])
        model.pins.toggle(folder)
        #expect(await waitUntil { shown().isEmpty })
    }

    @Test func pinnedFoldersKeepTheirOwnIcons() async throws {
        PinnedFolders(defaults: defaults).toggle(dir.url.appending(path: "plain"))
        PinnedFolders(defaults: defaults).toggle(dir.url.appending(path: "alpha"))
        let model = makeModel(scope: .pinned)
        func isRepository(_ name: String) -> Bool? {
            model.tree.root.children?.first { $0.item.name == name }?.item.isGitRepository
        }
        #expect(names(model) == ["alpha", "plain"])
        #expect(await waitUntil { isRepository("alpha") == true })
        #expect(isRepository("plain") == false)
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

    /// Expands `folder` in the tree as a click on its triangle would, and waits for its rows.
    private func expand(_ name: String, in model: BrowserModel, showing child: String) async throws {
        let outline = model.tree.outlineView
        let node = try #require((0..<outline.numberOfRows).lazy.compactMap { outline.item(atRow: $0) as? FileNode }.first { $0.item.name == name })
        outline.expandItem(node)
        #expect(await waitUntil { names(model).contains(child) })
    }

    @Test func homeAndPinnedComeBackAsTheyWereLeft() async throws {
        for index in 10..<60 { try dir.file("many/file\(index).txt", "f\n") }
        try dir.file("plain/deep/b.txt", "b\n")
        let model = makeModel()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = model.tree.scrollView
        #expect(await waitUntil { names(model).contains("plain") })
        try await expand("many", in: model, showing: "file10.txt")
        try await expand("plain", in: model, showing: "deep")
        try await expand("deep", in: model, showing: "b.txt")
        window.layoutIfNeeded()
        let selected = dir.url.appending(path: "many/file12.txt")
        model.select(selected)
        // Scrolled away from the selection.
        model.tree.outlineView.scroll(NSPoint(x: 0, y: 640))
        let rows = names(model)
        let expanded = model.tree.expandedURLs().map(\.pathKey)
        let offset = model.tree.scrollOffset
        #expect(expanded.count == 3 && offset == 640)

        func expectHomeAsLeft(_ comment: Comment) {
            #expect(model.scope == .folder(dir.url), comment)
            #expect(names(model) == rows, comment)
            #expect(model.tree.expandedURLs().map(\.pathKey) == expanded, comment)
            #expect(model.selection?.pathKey == selected.pathKey, comment)
            #expect(model.tree.selectedURL?.pathKey == selected.pathKey, comment)
            #expect(model.tree.scrollOffset == offset, comment)
        }

        // At once, with no loading in between.
        model.goToPinned()
        model.goHome()
        expectHomeAsLeft("Home")
        model.goHome()
        expectHomeAsLeft("Home again, already there")

        // Pinning goes to Pinned; Back and Home both return to the same place.
        model.fileTree(model.tree, didTogglePinOf: dir.url.appending(path: "plain"))
        #expect(names(model) == ["plain"])
        try await expand("plain", in: model, showing: "deep")
        model.goBack()
        expectHomeAsLeft("Back")
        model.goToLocations()
        model.goHome()
        expectHomeAsLeft("Home from Locations")

        // Pinned keeps its own open folders, also when another folder joins it.
        model.goToPinned()
        #expect(names(model) == ["plain", "deep", "a.txt"])
        model.goHome()
        model.fileTree(model.tree, didTogglePinOf: dir.url.appending(path: "alpha"))
        #expect(names(model) == ["alpha", "plain", "deep", "a.txt"])
        #expect(model.selection?.lastPathComponent == "alpha")

        // Visiting many other folders doesn't lose Home.
        for name in ["alpha", "beta", "work", "plain", "many", "plain/deep", "work/alpha"] {
            model.navigate(to: .folder(dir.url.appending(path: name)))
            #expect(await waitUntil { model.tree.root.children != nil })
        }
        model.goHome()
        expectHomeAsLeft("Home after many folders")

        // Still so once the folders have been read again.
        try await Task.sleep(for: .milliseconds(400))
        expectHomeAsLeft("Home refreshed")
    }

    @Test func aViewCatchesUpWithChangesMadeWhileAway() async throws {
        let model = makeModel()
        #expect(await waitUntil { names(model).contains("plain") })
        try await expand("plain", in: model, showing: "a.txt")
        model.select(dir.url.appending(path: "plain/a.txt"))
        model.goToPinned()
        try dir.file("plain/new.txt", "n\n")
        try dir.file("top.txt", "t\n")
        try FileManager.default.removeItem(at: dir.url.appending(path: "plain/a.txt"))
        model.goHome()
        #expect(await waitUntil { names(model).contains("new.txt") && names(model).contains("top.txt") && !names(model).contains("a.txt") })
        #expect(model.selection == nil, "the selected file is gone")
        // It is watched again.
        try dir.file("plain/later.txt", "l\n")
        #expect(await waitUntil { names(model).contains("later.txt") })

        // Hidden files shown while away show on return.
        try dir.file("plain/.hidden", "h\n")
        #expect(await waitUntil { model.tree.root.children?.first { $0.item.name == "plain" }?.children?.contains { $0.item.name == ".hidden" } == true })
        model.goToPinned()
        model.showHiddenFiles = true
        model.goHome()
        #expect(names(model).contains(".hidden"))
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
