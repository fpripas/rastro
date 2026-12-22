import AppKit
import Foundation
import Testing
@testable import Rastro

@MainActor
struct FileActionsTests {
    let dir: TemporaryDirectory
    let defaults = UserDefaults(suiteName: "RastroTests.\(UUID().uuidString)")!

    init() throws {
        dir = try TemporaryDirectory()
        try FixtureFactory.populate(dir)
    }

    @Test func textFilesListTheirDefaultAppFirstAndOnce() throws {
        let apps = OpenWithApplications.load(for: dir.url.appending(path: "notes.txt"))
        let defaultApp = try #require(apps.defaultApp)
        #expect(!apps.others.contains { $0.pathKey == defaultApp.pathKey })
        #expect(Set(apps.others.map(\.pathKey)).count == apps.others.count)
    }

    @Test func appsAreNeverOfferedToOpenThemselves() throws {
        _ = try dir.file("Tool.app/Contents/Info.plist", "<plist><dict/></plist>")
        #expect(OpenWithApplications.load(for: dir.url.appending(path: "Tool.app")) == .none)
    }

    @Test func theModelLoadsAppsWithTheMetadata() async {
        let app = URL(filePath: "/Applications/Example.app")
        let model = BrowserModel(defaults: defaults, homeURL: dir.url, initialScope: .folder(dir.url), discoversLocations: false,
                                 loadApplications: { _ in OpenWithApplications(defaultApp: app, others: []) })
        model.select(dir.url.appending(path: "notes.txt"))
        #expect(await waitUntil { model.openWithApplications.defaultApp == app })
        #expect(model.canRevealInFinder)

        model.select(dir.url.appending(path: "gone.txt"))
        #expect(await waitUntil { model.metadata != nil })
        #expect(!model.canRevealInFinder)
        #expect(model.openWithApplications == .none, "a missing item has nothing to open")
    }

    @Test func contextMenuShowsOtherActionsWhileLoadingOpenWith() async throws {
        let file = dir.url.appending(path: "notes.txt")
        let app = dir.url.appending(path: "Example.app")
        let calledOnMain = Locked<Bool?>(nil)
        let unblock = DispatchSemaphore(value: 0)
        let tree = FileTreeController(loadApplications: { _ in
            calledOnMain.withLock { $0 = Thread.isMainThread }
            _ = unblock.wait(timeout: .now() + 5)
            return OpenWithApplications(defaultApp: app, others: [])
        })
        defer { unblock.signal() }
        let menu = try #require(tree.outlineView.menu)

        tree.updateContextMenu(menu, for: file)

        #expect(menu.items.contains { $0.title == "Reveal in Finder" })
        #expect(menu.items.contains { $0.title == "Copy Absolute Path" })
        let submenu = try #require(menu.item(withTitle: "Open With")?.submenu)
        #expect(submenu.items.map(\.title) == ["Loading Applications…"])
        #expect(await waitUntil { calledOnMain.withLock { $0 } != nil })
        #expect(calledOnMain.withLock { $0 } == false)
        unblock.signal()

        #expect(await waitUntil { submenu.items.first is OpenWithMenuItem })
        let item = try #require(submenu.items.first as? OpenWithMenuItem)
        #expect(item.documentURL == file)
        #expect(item.appURL == app)
    }

    @Test func rebuildingTheContextMenuCancelsThePreviousRowsLookup() async throws {
        let first = dir.url.appending(path: "notes.txt")
        let second = dir.url.appending(path: "README.md")
        let app = dir.url.appending(path: "Example.app")
        let started = Locked(false)
        let cancelled = Locked(false)
        let unblock = DispatchSemaphore(value: 0)
        let tree = FileTreeController(loadApplications: { url in
            if url == first {
                started.withLock { $0 = true }
                _ = unblock.wait(timeout: .now() + 5)
                cancelled.withLock { $0 = Task.isCancelled }
            }
            return OpenWithApplications(defaultApp: app, others: [])
        })
        defer { unblock.signal() }
        let menu = try #require(tree.outlineView.menu)
        tree.updateContextMenu(menu, for: first)
        try #require(await waitUntil { started.withLock { $0 } })

        tree.updateContextMenu(menu, for: second)
        unblock.signal()

        #expect(await waitUntil { cancelled.withLock { $0 } })
        let submenu = try #require(menu.item(withTitle: "Open With")?.submenu)
        #expect(await waitUntil { submenu.items.first is OpenWithMenuItem })
        let item = try #require(submenu.items.first as? OpenWithMenuItem)
        #expect(item.documentURL == second)
    }

    @Test func openWithPopulatesInTheMenuTrackingRunLoop() throws {
        let file = dir.url.appending(path: "notes.txt")
        let app = dir.url.appending(path: "Example.app")
        let tree = FileTreeController(loadApplications: { _ in OpenWithApplications(defaultApp: app, others: []) })
        let menu = try #require(tree.outlineView.menu)
        tree.updateContextMenu(menu, for: file)
        let submenu = try #require(menu.item(withTitle: "Open With")?.submenu)

        let deadline = Date(timeIntervalSinceNow: 5)
        while !(submenu.items.first is OpenWithMenuItem), Date() < deadline {
            _ = RunLoop.main.run(mode: .eventTracking, before: min(deadline, Date(timeIntervalSinceNow: 0.02)))
        }
        let item = try #require(submenu.items.first as? OpenWithMenuItem)
        #expect(item.documentURL == file)
    }
}
