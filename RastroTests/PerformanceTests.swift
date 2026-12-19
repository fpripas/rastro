import XCTest
@testable import Rastro

/// Baselines, not promises. Run in Release on documented hardware before quoting numbers.
final class PerformanceTests: XCTestCase {
    private var dir: TemporaryDirectory!

    override func setUpWithError() throws {
        dir = try TemporaryDirectory("Performance")
    }

    override func tearDown() {
        dir.remove()
        dir = nil
    }

    func testListingFiveThousandEntries() throws {
        let folder = try dir.directory("many")
        for index in 0..<5000 {
            FileManager.default.createFile(atPath: folder.appending(path: "file-\(index).txt").path(percentEncoded: false), contents: Data("x".utf8))
        }
        measure(metrics: [XCTClockMetric()]) {
            XCTAssertEqual(try? DirectoryReader.contents(of: folder).count, 5000)
        }
    }

    func testLoadingAOneMegabyteTextPreview() throws {
        let line = "let value = \"The quick brown fox jumps over the lazy dog\" // comment\n"
        let url = try dir.file("big.swift", String(repeating: line, count: 1024 * 1024 / line.utf8.count))
        measure(metrics: [XCTClockMetric()]) {
            guard case .text = PreviewLoader.load(url) else { return XCTFail("expected text") }
        }
    }

    func testParsingTwoHundredKilobytesOfMarkdown() throws {
        let source = String(repeating: FixtureFactory.markdown + "\n\n", count: 200 * 1024 / FixtureFactory.markdown.utf8.count)
        let base = dir.url.appending(path: "README.md")
        measure(metrics: [XCTClockMetric()]) {
            XCTAssertFalse(MarkdownDocument.parse(source, baseURL: base).blocks.isEmpty)
        }
    }
}
