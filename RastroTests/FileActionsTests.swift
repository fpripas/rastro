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
}
