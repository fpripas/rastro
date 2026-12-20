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
