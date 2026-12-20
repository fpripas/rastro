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

    func testParsingFiveThousandCommitsOfHistory() throws {
        let root = URL(filePath: "/repo", directoryHint: .isDirectory)
        let repository = GitRepository(rootURL: root, gitDirectory: root.appending(path: ".git"),
                                       commonDirectory: root.appending(path: ".git"), superprojectURL: nil)
        let request = GitHistoryRequest(location: GitLocation(repository: repository, relativePath: "Sources/App/Model.swift", isFolder: false),
                                         limit: 5000, followRenames: true)
        let hash = String(repeating: "0123456789", count: 4)
        let record = "\u{1E}\(hash)\u{1F}0123456\u{1F}Ann Example\u{1F}1700000000\u{1F}Refine the model so that it loads faster\0\nM\0Sources/App/Model.swift\0"
        let data = Data(String(repeating: record, count: 5000).utf8)
        measure(metrics: [XCTClockMetric()]) {
            XCTAssertEqual(GitHistory.parse(data, request: request, isTruncated: false).commits.count, 5000)
        }
    }

    func testClassifyingATwoMegabyteDiff() throws {
        let hunk = "@@ -1,4 +1,4 @@\n context line that stays the same\n-a removed line of ordinary source code\n+an added line of ordinary source code\n context\n"
        let text = "diff --git a/f b/f\n--- a/f\n+++ b/f\n" + String(repeating: hunk, count: 2 * 1024 * 1024 / hunk.utf8.count)
        measure(metrics: [XCTClockMetric()]) {
            XCTAssertGreaterThan(DiffPreview(text: text, isTruncated: false).lines.count, 50_000)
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
