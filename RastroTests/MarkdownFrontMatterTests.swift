import AppKit
import Foundation
import Testing
@testable import Rastro

/// YAML front matter at the top of Markdown files.
struct MarkdownFrontMatterTests {
    private func entries(_ source: String) -> [String: String]? {
        MarkdownFrontMatter.split(source).frontMatter.map {
            Dictionary($0.entries.map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
        }
    }

    @Test func frontMatterIsSplitFromTheMarkdownAfterIt() throws {
        let source = "---\nname: mkp-site-ops\ndescription: Maintain, deploy, and troubleshoot the site.\n---\n\n# Site\n"
        let (frontMatter, body) = MarkdownFrontMatter.split(source)
        let entries = try #require(frontMatter?.entries)
        #expect(entries.map(\.key) == ["name", "description"], "keys stay in file order")
        #expect(entries.map(\.value) == ["mkp-site-ops", "Maintain, deploy, and troubleshoot the site."])
        #expect(body == "\n# Site\n")
    }

    @Test func valuesAreReadTheWayYAMLWritesThem() {
        let source = """
        ---
        title: "Quoted: with a colon"
        single: 'It''s here'
        url: https://example.com/path#part
        tags: [docs, "sample", web]
        authors:
          - Ada
          - "Grace"
        notes: |
          First line
          Second line
        summary: >
          Folded onto
          one line
        long: starts here
          and carries on
        nested:
          child: value
          other: 2
        # A comment
        empty:
        ---
        Body
        """
        let values = entries(source)
        #expect(values?["title"] == "Quoted: with a colon")
        #expect(values?["single"] == "It's here")
        #expect(values?["url"] == "https://example.com/path#part")
        #expect(values?["tags"] == "docs, sample, web")
        #expect(values?["authors"] == "Ada, Grace")
        #expect(values?["notes"] == "First line\nSecond line")
        #expect(values?["summary"] == "Folded onto one line")
        #expect(values?["long"] == "starts here and carries on")
        #expect(values?["nested"] == "child: value\nother: 2")
        #expect(values?["empty"] == "")
        #expect(values?["# A comment"] == nil)
    }

    @Test func windowsLineEndingsAByteOrderMarkAndDotsCloseWork() {
        #expect(entries("\u{FEFF}---\r\nname: a\r\n---\r\nText") == ["name": "a"])
        #expect(entries("---\nname: a\n...\nText") == ["name": "a"])
    }

    @Test func markdownThatOnlyLooksLikeFrontMatterStaysMarkdown() {
        for source in [
            "---\nJust a heading\n---\n",           // a rule, then a setext heading
            "---\nname: a\nno closing line\n",      // never closed
            "---\n---\nText",                       // nothing in it
            "Intro\n---\nname: a\n---\n",           // not at the top
            "---\n- a list\n---\n",                 // no key
        ] {
            let (frontMatter, body) = MarkdownFrontMatter.split(source)
            #expect(frontMatter == nil, "\(source)")
            #expect(body == source[...], "\(source)")
        }
    }

    @Test func veryLongBlocksAreLeftToMarkdown() {
        let lines = (0...MarkdownFrontMatter.maximumLines).map { "key\($0): value" }.joined(separator: "\n")
        #expect(MarkdownFrontMatter.split("---\n\(lines)\n---\n").frontMatter == nil)
    }

    @Test func documentsShowFrontMatterFirstAndNoHeadingFromIt() throws {
        let document = MarkdownDocument.parse("---\nname: skill\ndescription: Does things.\n---\n\n# Skill\n\nText.\n",
                                              baseURL: URL(filePath: "/tmp/SKILL.md"))
        guard case .frontMatter(let frontMatter) = document.blocks.first else { Issue.record("expected front matter"); return }
        #expect(frontMatter.entries.count == 2)
        let headings = document.blocks.compactMap { block -> Int? in
            if case .heading(let level, _, _) = block { level } else { nil }
        }
        #expect(headings == [1], "the closing --- doesn't make a heading")
        #expect(!document.blocks.contains { if case .thematicBreak = $0 { true } else { false } })
    }

    @MainActor @Test func frontMatterRendersAsAKeyAndValueTable() throws {
        let rendering = MarkdownRenderer.render(
            MarkdownDocument.parse("---\nname: skill\nnotes: |\n  one\n  two\n---\n\nText\n", baseURL: URL(filePath: "/tmp/a.md")),
            zoom: 1)
        let table = try #require(rendering.tables.first)
        #expect(table.columns.count == 2)
        #expect(table.columns[0].count == 2, "one row per key, and no header row")
        #expect(table.columns[0].allSatisfy { $0.backgroundColor != nil }, "keys are shaded")
        #expect(table.columns[1].allSatisfy { $0.backgroundColor == nil })
        let string = rendering.text.string
        #expect(string.contains("one\u{2028}two"), "a value's line breaks stay inside its cell")
        func font(of text: String) -> NSFont? {
            rendering.text.attribute(.font, at: (string as NSString).range(of: text).location, effectiveRange: nil) as? NSFont
        }
        let key = try #require(font(of: "name"))
        let value = try #require(font(of: "skill"))
        #expect(key != value, "keys are set apart from values")
    }
}
