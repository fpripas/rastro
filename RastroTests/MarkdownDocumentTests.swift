import Foundation
import Testing
@testable import Rastro

struct MarkdownDocumentTests {
    let blocks = MarkdownDocument.parse(FixtureFactory.markdown, baseURL: URL(filePath: "/tmp/doc/README.md")).blocks

    private func text(_ inline: MarkdownInline) -> String { inline.plainText }

    @Test func headingAndParagraphWithLink() throws {
        guard case .heading(let level, let title, let anchor) = blocks[0] else { Issue.record("expected heading"); return }
        #expect(level == 1)
        #expect(text(title) == "Fixture Title")
        #expect(anchor == "fixture-title")

        guard case .paragraph(let paragraph) = blocks[1], case .text(let attributed) = paragraph.segments.first else {
            Issue.record("expected paragraph"); return
        }
        let links = attributed.runs.compactMap(\.link)
        #expect(links.map(\.absoluteURL.path) == ["/tmp/doc/docs/guide.md"])
        #expect(text(paragraph).contains("strike"))
    }

    @Test func taskListWithNestedItems() throws {
        guard case .list(let ordered, let items) = blocks[2] else { Issue.record("expected list"); return }
        #expect(!ordered)
        #expect(items.map(\.isChecked) == [true, false])
        guard case .paragraph(let first) = items[0].blocks[0] else { Issue.record("expected paragraph"); return }
        #expect(text(first) == "Done task")
        #expect(items[1].blocks.contains { if case .list = $0 { true } else { false } })
    }

    @Test func orderedListQuoteAndCode() throws {
        guard case .list(true, let items) = blocks[3] else { Issue.record("expected ordered list"); return }
        #expect(items.map(\.ordinal) == [1, 2])
        guard case .quote(let quoted) = blocks[4], case .paragraph(let inner) = quoted.first else { Issue.record("expected quote"); return }
        #expect(text(inner) == "Quoted text")
        guard case .codeBlock(let language, let code) = blocks[5] else { Issue.record("expected code"); return }
        #expect(language == "swift")
        #expect(code == "let answer = 42")
    }

    @Test func tableWithAlignment() throws {
        guard case .table(let table) = blocks[6] else { Issue.record("expected table"); return }
        #expect(table.alignments == [.leading, .trailing])
        #expect(table.header.map(\.plainText) == ["Left", "Right"])
        #expect(table.rows.map { $0.map(\.plainText) } == [["a", "1"]])
        guard case .thematicBreak = blocks[7] else { Issue.record("expected rule"); return }
    }

    @Test func imagesResolveLocallyAndHTMLKeepsItsText() throws {
        guard case .paragraph(let paragraph) = blocks[8] else { Issue.record("expected image paragraph"); return }
        let images = paragraph.segments.compactMap { segment -> MarkdownImage? in
            if case .image(let image) = segment { return image }
            return nil
        }
        #expect(images.compactMap(\.url?.absoluteString) == ["file:///tmp/doc/docs/pixel.png", "https://example.com/remote.png"])
        #expect(images.map(\.alt) == ["Local image", "Remote image"])
        guard case .html(let html) = blocks[9] else { Issue.record("expected html block"); return }
        #expect(html.inline.plainText == "raw html")
        #expect(blocks.count == 10)
    }

    @Test func emptyDocument() {
        #expect(MarkdownDocument.parse("", baseURL: URL(filePath: "/tmp/a.md")).blocks.isEmpty)
    }
}
