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

    @Test(arguments: [
        (String.Encoding.utf16LittleEndian, Data([0xFF, 0xFE]), "UTF-16 LE"),
        (.utf16BigEndian, Data([0xFE, 0xFF]), "UTF-16 BE"),
        (.utf32LittleEndian, Data([0xFF, 0xFE, 0x00, 0x00]), "UTF-32 LE"),
        (.utf32BigEndian, Data([0x00, 0x00, 0xFE, 0xFF]), "UTF-32 BE"),
    ])
    func largeExtensionlessUnicodeTextIsSniffed(encoding: String.Encoding, mark: Data, expectedEncoding: String) throws {
        let source = String(repeating: "Coast survey café 🌊\n", count: 8_000)
        let data = mark + (try #require(source.data(using: encoding)))
        try #require(data.count > PreviewLoader.Limits.standard.sniffBytes)
        try dir.file("observations", data: data)

        guard case .text(let preview) = load("observations") else { Issue.record("Expected a text preview"); return }
        #expect(preview.text == source)
        #expect(preview.encodingName == expectedEncoding)
    }

    @Test func aLargeExtensionlessBinaryStillGetsTheBinaryFallback() throws {
        let size = PreviewLoader.Limits.standard.sniffBytes + 1
        try dir.file("binaryData", data: Data(repeating: 0, count: size))
        #expect(reason(load("binaryData")) == .binary)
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

    @Test func dataFilesGetAnOutlineOrTable() throws {
        _ = try dir.file("data.json", #"{"name": "Rastro", "tags": ["a", "b"]}"#)
        _ = try dir.file("broken.json", "{\n  \"a\": 1,\n}")
        _ = try dir.file("people.csv", "name;age\nAna;30\nBo;41\n")
        _ = try dir.file("people.tsv", "name\tage\nAna\t30\n")
        guard case .text(let json) = load("data.json"), case .json(let root)? = json.structure else { Issue.record("expected an outline"); return }
        #expect(root.children?.map(\.key) == ["name", "tags"])
        guard case .text(let broken) = load("broken.json"), case .invalidJSON(let error)? = broken.structure else { Issue.record("expected an error"); return }
        #expect(error.line == 2, "a trailing comma is reported where it is")
        #expect(!error.isLimit)
        guard case .text(let csv) = load("people.csv"), case .table(let table)? = csv.structure else { Issue.record("expected a table"); return }
        #expect(table.header == ["name", "age"])
        #expect(table.rows == [["Ana", "30"], ["Bo", "41"]])
        guard case .text(let tsv) = load("people.tsv"), case .table(let tabs)? = tsv.structure else { Issue.record("expected a table"); return }
        #expect(tabs.rows == [["Ana", "30"]])
        guard case .text(let notes) = load("notes.txt") else { Issue.record("expected text"); return }
        #expect(notes.structure == nil)
    }

    @Test func dataFilesCutShortAreTextOnly() throws {
        _ = try dir.file("big.json", "[" + String(repeating: "1,", count: 1000) + "1]")
        var limits = PreviewLoader.Limits.standard
        limits.textBytes = 100
        guard case .text(let text) = load("big.json", limits: limits) else { Issue.record("expected text"); return }
        #expect(text.isTruncated)
        #expect(text.structure == nil)
        #expect(PreviewLoader.isStructured(text.url))
    }
}
