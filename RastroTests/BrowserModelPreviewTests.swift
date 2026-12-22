import AppKit
import Foundation
import Testing
@testable import Rastro

@MainActor
struct BrowserModelPreviewTests {
    let dir: TemporaryDirectory
    let defaults = UserDefaults(suiteName: "RastroTests.\(UUID().uuidString)")!

    init() throws {
        dir = try TemporaryDirectory()
        try FixtureFactory.populate(dir)
    }

    private func makeModel(loader: @escaping BrowserModel.PreviewLoading = { PreviewLoader.load($0) }) -> BrowserModel {
        BrowserModel(defaults: defaults, homeURL: dir.url, initialScope: .folder(dir.url), discoversLocations: false, loadPreview: loader)
    }

    private func loadedURL(_ model: BrowserModel) -> URL? {
        if case .loaded(let content) = model.preview { return content.url }
        return nil
    }

    @Test func rapidSelectionNeverShowsAStaleResult() async throws {
        let model = makeModel { url in
            if url.lastPathComponent == "notes.txt" { Thread.sleep(forTimeInterval: 0.4) }
            return PreviewLoader.load(url)
        }
        model.select(dir.url.appending(path: "notes.txt"))   // slow
        model.select(dir.url.appending(path: "README.md"))   // fast
        #expect(await waitUntil { loadedURL(model)?.lastPathComponent == "README.md" })
        try await Task.sleep(for: .milliseconds(600))         // the slow load has finished by now
        #expect(loadedURL(model)?.lastPathComponent == "README.md")
        #expect(model.metadata?.name == "README.md")
    }

    @Test func noSelectionDescribesTheCurrentFolder() async throws {
        let model = makeModel()
        #expect(await waitUntil { model.metadata != nil })
        #expect(model.metadata?.url.pathKey == dir.url.pathKey)
        if case .loaded(.directory) = model.preview {} else { Issue.record("expected folder summary") }
    }

    @Test func refreshesWhenTheSelectedFileChanges() async throws {
        let model = makeModel()
        let url = dir.url.appending(path: "notes.txt")
        model.select(url)
        #expect(await waitUntil { loadedURL(model) != nil })
        try Data("Changed by another app\n".utf8).write(to: url, options: .atomic)
        #expect(await waitUntil {
            if case .loaded(.text(let text)) = model.preview { return text.text.hasPrefix("Changed") }
            return false
        })
    }

    @Test(arguments: [true, false])
    func oversizedImageRefreshesAfterReplacement(exceedsByteLimit: Bool) async throws {
        let smaller = FixtureFactory.png(width: 8, height: 6)
        let larger = FixtureFactory.png(width: 320, height: 200)
        let url = try dir.file("replacement.png", data: larger)
        var limits = PreviewLoader.Limits.standard
        let expected: UnavailablePreview.Reason
        if exceedsByteLimit {
            limits.imageBytes = Int64(smaller.count)
            expected = .tooLarge(limit: limits.imageBytes)
        } else {
            limits.imageSourcePixels = 8 * 6
            expected = .tooManyPixels(limit: limits.imageSourcePixels)
        }
        let configured = limits
        let model = makeModel { PreviewLoader.load($0, limits: configured) }
        model.select(url)
        try #require(await waitUntil {
            if case .loaded(.unavailable(let preview)) = model.preview { return preview.reason == expected }
            return false
        })

        try smaller.write(to: url, options: .atomic)

        #expect(await waitUntil {
            if case .loaded(.image(let preview)) = model.preview {
                return preview.image.pixelWidth == 8 && preview.image.pixelHeight == 6
            }
            return false
        })
        #expect(model.selection == url)
    }

    @Test func viewMenuZoomActsOnTextPreviewsOnly() async throws {
        let model = makeModel()
        #expect(await waitUntil { model.metadata != nil })
        #expect(!model.canZoom(.zoomIn), "A folder summary has nothing to zoom")
        model.zoom(.zoomIn)
        #expect(model.textZoom == 1)

        model.select(dir.url.appending(path: "README.md"))
        #expect(await waitUntil { loadedURL(model)?.lastPathComponent == "README.md" })
        #expect(model.canZoom(.zoomIn) && !model.canZoom(.actualSize))
        model.zoom(.zoomIn)
        #expect(model.textZoom == 1.1)
        #expect(model.canZoom(.actualSize))

        model.select(dir.url.appending(path: "notes.txt"))
        #expect(await waitUntil { loadedURL(model)?.lastPathComponent == "notes.txt" })
        #expect(model.textZoom == 1.1, "Every text preview shares the level")
        model.zoom(.actualSize)
        #expect(model.textZoom == 1)
    }

    @Test func copiesThePlainAbsolutePath() async throws {
        let model = makeModel()
        let url = dir.url.appending(path: "with space/ünïcödé 日本.txt")
        model.select(url)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("RastroTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        model.copyAbsolutePath(to: pasteboard)
        #expect(pasteboard.string(forType: .string) == dir.url.pathKey + "/with space/ünïcödé 日本.txt")
        #expect(pasteboard.types?.contains(.fileURL) == false, "a plain path, not a file reference")
    }

    @Test func goToFolderAndFile() async throws {
        let model = makeModel()
        #expect(await model.goTo(path: "docs") == nil)
        #expect(model.scope == .folder(dir.url.appending(path: "docs")))
        #expect(await model.goTo(path: dir.url.appending(path: "notes.txt").path(percentEncoded: false)) == nil)
        #expect(model.scope == .folder(dir.url))
        #expect(model.selection?.lastPathComponent == "notes.txt")
        #expect(await model.goTo(path: "no/such/thing") != nil)
        #expect(model.canGoBack)
    }

    @Test func openingAFolderFromTheTreeEntersIt() async throws {
        let model = makeModel()
        model.fileTree(model.tree, didOpenFolder: dir.url.appending(path: "src"))
        #expect(model.scope == .folder(dir.url.appending(path: "src")))
        #expect(model.title == "src")
        model.goToParent()
        #expect(model.selection?.lastPathComponent == "src")
        #expect(await waitUntil { model.tree.selectedURL?.lastPathComponent == "src" })
    }
}
