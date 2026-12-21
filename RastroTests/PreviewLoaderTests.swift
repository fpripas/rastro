import Foundation
import Testing
@testable import Rastro

struct PreviewLoaderTests {
    let dir: TemporaryDirectory

    init() throws {
        dir = try TemporaryDirectory()
        try FixtureFactory.populate(dir)
    }

    private func load(_ path: String, limits: PreviewLoader.Limits = .standard) -> PreviewContent {
        PreviewLoader.load(dir.url.appending(path: path), limits: limits)
    }

    private func reason(_ content: PreviewContent) -> UnavailablePreview.Reason? {
        if case .unavailable(let value) = content { return value.reason }
        return nil
    }

    @Test func markdownIsParsedAndKeepsItsSource() throws {
        guard case .markdown(let markdown) = load("README.md") else { Issue.record("expected markdown"); return }
        #expect(markdown.document != nil)
        #expect(markdown.source.encodingName == "UTF-8")
        #expect(markdown.source.text.hasPrefix("# Fixture Title"))
    }

    @Test func textWithLineStarts() {
        guard case .text(let text) = load("notes.txt") else { Issue.record("expected text"); return }
        #expect(text.text == "Line one\nLine two\nLine three\n")
        #expect(text.lineCount == 4)
        #expect(!text.isTruncated)
    }

    @Test func extensionlessTextIsSniffed() {
        guard case .text(let text) = load("Makefile") else { Issue.record("expected text"); return }
        #expect(text.text.hasPrefix("all:"))
    }

    @Test func legacyEncodingIsDecodedNotChanged() {
        guard case .text(let text) = load("latin1.txt") else { Issue.record("expected text"); return }
        #expect(text.text == "café\n")
        #expect(text.encodingName.contains("Latin"))
    }

    @Test func binaryFilesGetAnExplanation() {
        #expect(reason(load("blob")) == .binary)
        #expect(reason(load("App.app/Contents/Info.plist")) == nil, "XML property lists are sniffed as text")
    }

    @Test func imagesAreDecodedWithDimensions() {
        guard case .image(let image) = load("image.png") else { Issue.record("expected image"); return }
        #expect(image.image.pixelWidth == 320)
        #expect(image.image.pixelHeight == 200)
    }

    @Test func pdfIsLoaded() {
        guard case .pdf(let pdf) = load("document.pdf") else { Issue.record("expected pdf"); return }
        #expect(pdf.data.starts(with: Data("%PDF".utf8)))
    }

    @Test func foldersAndPackagesGetSummaries() {
        guard case .directory(let folder) = load("docs") else { Issue.record("expected folder"); return }
        #expect(!folder.isPackage)
        guard case .directory(let package) = load("App.app") else { Issue.record("expected package"); return }
        #expect(package.isPackage)
    }

    @Test func symbolicLinksPreviewTheirTargetUnderTheLinkPath() {
        guard case .text(let text) = load("link-to-notes.txt") else { Issue.record("expected text"); return }
        #expect(text.url.lastPathComponent == "link-to-notes.txt")
        #expect(text.text.hasPrefix("Line one"))
    }

    @Test func specialAndInaccessibleItems() {
        #expect(reason(load("broken-link")) == .brokenLink(destination: "does-not-exist"))
        #expect(reason(load("unreadable.txt")) == .permissionDenied)
        #expect(reason(load("missing.txt")) == .missing)
        if case .specialFile? = reason(load("pipe")) {} else { Issue.record("expected special file") }
    }

    @Test func largeTextIsTruncatedNotRefused() throws {
        try dir.file("large.log", String(repeating: "0123456789\n", count: 1000))
        var limits = PreviewLoader.Limits.standard
        limits.textBytes = 1000
        guard case .text(let text) = load("large.log", limits: limits) else { Issue.record("expected text"); return }
        #expect(text.isTruncated)
        #expect(text.displayedBytes == 1000)
        #expect(text.totalBytes == 11000)
    }

    @Test func largeMarkdownFallsBackToSource() {
        var limits = PreviewLoader.Limits.standard
        limits.markdownRenderBytes = 10
        guard case .markdown(let markdown) = load("README.md", limits: limits) else { Issue.record("expected markdown"); return }
        #expect(markdown.document == nil)
    }

    @Test func imagesOverTheLimitAreNotRead() {
        var limits = PreviewLoader.Limits.standard
        limits.imageBytes = 10
        #expect(reason(load("image.png", limits: limits)) == .tooLarge(limit: 10))
    }

    @Test func imagesOverThePixelLimitSaySo() throws {
        var limits = PreviewLoader.Limits.standard
        limits.imageSourcePixels = 1
        let content = load("image.png", limits: limits)
        #expect(reason(content) == .tooManyPixels(limit: 1))
        if case .unavailable(let value) = content {
            #expect(value.message.contains("megapixels"))
            #expect(!value.message.contains("MB"))
        }
    }
}
