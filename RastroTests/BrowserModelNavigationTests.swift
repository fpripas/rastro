import Foundation
import Testing
@testable import Rastro

@MainActor
struct BrowserModelNavigationTests {
    let defaults: UserDefaults
    let suiteName = "RastroTests.\(UUID().uuidString)"

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
    }

    private func makeModel(scope: Scope = .locations) -> BrowserModel {
        BrowserModel(defaults: defaults, homeURL: URL(filePath: "/Users/someone", directoryHint: .isDirectory), initialScope: scope)
    }

    @Test func parentSelectsTheFolderWeCameFrom() {
        let model = makeModel(scope: .folder(URL(filePath: "/a/b/c", directoryHint: .isDirectory)))
        model.goToParent()
        #expect(model.scope == .folder(URL(filePath: "/a/b")))
        #expect(model.selection?.pathKey == "/a/b/c")
        #expect(model.canGoBack)
    }

    @Test func parentOfRootIsLocations() {
        let model = makeModel(scope: .folder(URL(filePath: "/", directoryHint: .isDirectory)))
        model.goToParent()
        #expect(model.scope == .locations)
        #expect(model.selection?.pathKey == "/")
        #expect(!model.canGoToParent)
    }

    @Test func backAndForwardRestoreSelection() {
        let model = makeModel()
        model.navigate(to: .folder(URL(filePath: "/a")))
        model.select(URL(filePath: "/a/file.txt"))
        model.navigate(to: .folder(URL(filePath: "/b")))
        #expect(model.selection == nil)

        model.goBack()
        #expect(model.scope == .folder(URL(filePath: "/a/")))
        #expect(model.selection?.pathKey == "/a/file.txt")
        #expect(model.canGoForward)

        model.goForward()
        #expect(model.scope == .folder(URL(filePath: "/b")))
        #expect(!model.canGoForward)
    }

    @Test func homeUsesTheDiscoveredHomeFolder() {
        let model = makeModel()
        model.goHome()
        #expect(model.scope == .folder(URL(filePath: "/Users/someone")))
        #expect(model.title == "someone")
    }

    @Test func remembersTheLastFolderAcrossWindowsAndHistory() async throws {
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let dir = try TemporaryDirectory()
        let first = try dir.directory("First folder")
        let second = try dir.directory("Second folder")
        let link = try dir.symlink("Folder link", to: "Second folder")
        let model = makeModel()
        #expect(await StartupOptions.initialScope(defaults: defaults) == .locations)
        model.navigate(to: .folder(first))
        model.navigate(to: .folder(second))
        #expect(await StartupOptions.initialScope(defaults: defaults) == .folder(second))
        model.goBack()
        let restored = await StartupOptions.initialScope(defaults: defaults)
        let otherWindow = makeModel(scope: restored)
        #expect(otherWindow.scope == .folder(first))
        #expect(!otherWindow.canGoBack)
        otherWindow.goToLocations()
        #expect(model.scope == .folder(first))
        #expect(await StartupOptions.initialScope(defaults: defaults) == .folder(first))
        model.goForward()
        #expect(await StartupOptions.initialScope(defaults: defaults) == .folder(second))
        model.navigate(to: .folder(link))
        #expect(await StartupOptions.initialScope(defaults: defaults) == .folder(link))
    }

    @Test func startupFallsBackForMissingOrUnreadableFoldersAndHonorsOverrides() async throws {
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let dir = try TemporaryDirectory()
        let locked = try dir.directory("locked")
        try dir.setPermissions("locked", 0o000)
        defaults.set(locked.pathKey, forKey: StartupOptions.lastFolderPathKey)
        #expect(await StartupOptions.initialScope(defaults: defaults) == .locations)
        defaults.set(dir.url.appending(path: "missing").pathKey, forKey: StartupOptions.lastFolderPathKey)
        #expect(await StartupOptions.initialScope(defaults: defaults) == .locations)
        let file = try dir.file("notes.txt", "Test fixture")
        defaults.set(file.pathKey, forKey: StartupOptions.lastFolderPathKey)
        #expect(await StartupOptions.initialScope(defaults: defaults) == .locations)
        let startup = await StartupOptions.initialScope(startPath: dir.url.pathKey, defaults: defaults)
        #expect(startup == .folder(dir.url))
        let model = BrowserModel(defaults: defaults, initialScope: startup, remembersFolder: false, discoversLocations: false)
        model.navigate(to: .folder(dir.url))
        #expect(defaults.string(forKey: StartupOptions.lastFolderPathKey) == file.pathKey)
        #expect(await StartupOptions.initialScope(startPath: "", defaults: defaults) == .locations)
    }

    @Test func statusBarIsShownUntilHiddenAndRemembered() {
        let model = makeModel()
        #expect(model.isStatusBarVisible)
        model.isStatusBarVisible = false
        #expect(defaults.object(forKey: BrowserModel.showStatusBarKey) as? Bool == false)
        #expect(!makeModel().isStatusBarVisible)
        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test func textZoomSharesOneLevelAndStopsAtItsLimits() {
        let model = makeModel()
        #expect(model.textZoom == 1)
        #expect(!model.canZoom(.zoomIn), "Nothing to zoom while Locations is empty")
        model.zoomTextIn()
        #expect(model.textZoom == 1.1)
        model.zoomTextOut()
        model.zoomTextOut()
        #expect(model.textZoom == 0.9)
        for _ in 0..<20 { model.zoomTextIn() }
        #expect(model.textZoom == BrowserModel.textZoomLevels.last)
        #expect(!model.canZoomTextIn)
        for _ in 0..<20 { model.zoomTextOut() }
        #expect(model.textZoom == BrowserModel.textZoomLevels.first)
        #expect(!model.canZoomTextOut)
        model.resetTextZoom()
        #expect(model.textZoom == 1)
        #expect(defaults.dictionaryRepresentation().keys.allSatisfy { !$0.lowercased().contains("zoom") }, "Zoom is never stored")
    }

    @Test func hiddenFilesPreferenceIsStoredInAppDefaults() {
        let model = makeModel()
        #expect(!model.showHiddenFiles)
        model.showHiddenFiles = true
        #expect(defaults.bool(forKey: BrowserModel.showHiddenFilesKey))
        defaults.removePersistentDomain(forName: suiteName)
    }
}

@MainActor
struct NavigationBarTests {
    @Test func theCurrentPlaceIsMarked() throws {
        let dir = try TemporaryDirectory()
        _ = try dir.file("sub/a.txt", "a")
        let model = BrowserModel(defaults: UserDefaults(suiteName: "RastroTests.\(UUID().uuidString)")!, homeURL: dir.url,
                                 initialScope: .locations, discoversLocations: false)
        #expect(model.currentShortcut == .locations)
        model.goHome()
        #expect(model.currentShortcut == .home)
        model.navigate(to: .folder(dir.url.appending(path: "sub")))
        #expect(model.currentShortcut == nil)
        model.goBack()
        #expect(model.currentShortcut == .home, "Home stays marked when going back to it")
    }
}
