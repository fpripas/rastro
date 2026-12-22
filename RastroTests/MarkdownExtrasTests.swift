import AppKit
import Foundation
import Testing
@testable import Rastro

/// Math, HTML, anchors, diagrams and rendering details of the Markdown preview.
struct MarkdownMathTests {
    @Test func inlineAndDisplayMathBecomeMarkers() {
        let math = MarkdownMathExtraction.extract("Energy $E = mc^2$ and\n\n$$\n\\int_0^1 x\\,dx\n$$\n")
        #expect(math.formulas == [.init(source: "E = mc^2", isDisplay: false), .init(source: "\\int_0^1 x\\,dx", isDisplay: true)])
        #expect(!math.source.contains("$"))
        #expect(math.formula(forCode: math.token + "0")?.source == "E = mc^2")
        #expect(math.formula(forCode: "not a marker") == nil)
    }

    @Test func pricesCodeAndEscapesStayText() {
        for text in ["It costs $5 and $10.", "Use `$x$` in code", "Escaped \\$x\\$ dollars", "```\n$x$\n```", "A lone $ sign", "$ spaced $"] {
            #expect(MarkdownMathExtraction.extract(text).formulas.isEmpty, "\(text)")
        }
    }

    @Test func mathBetweenBacktickFencesRendersAndCodeStaysLiteral() {
        let source = [
            "```sh", "echo ready", "```", "$x$",
            "```swift", #"let price = "$y$""#, "```",
        ].joined(separator: "\n")
        let math = MarkdownMathExtraction.extract(source)
        #expect(math.formulas == [.init(source: "x", isDisplay: false)])
        #expect(math.source == source.replacingOccurrences(of: "\n$x$\n", with: "\n`\(math.token)0`\n"))
    }

    @Test(arguments: ["```", "~~~"])
    func aClosingFenceRequiresACompleteLine(_ fence: String) {
        let source = [
            fence, fence + " still code", "$inside$", "   " + fence + String(fence.prefix(1)) + " \t",
            "$outside$",
        ].joined(separator: "\r\n")
        let math = MarkdownMathExtraction.extract(source)
        #expect(math.formulas == [.init(source: "outside", isDisplay: false)])
        #expect(math.source.hasSuffix("\r\n`\(math.token)0`"))
        #expect(math.source.contains(fence + " still code\r\n$inside$"))
    }

    @Test func backtickMathAndUnderscoresSurviveMarkdown() throws {
        let document = MarkdownDocument.parse("Value $`a_1 * b_2`$ and $x_1 * y_2$.", baseURL: URL(filePath: "/tmp/m.md"))
        guard case .paragraph(let inline) = document.blocks.first else { Issue.record("expected paragraph"); return }
        let formulas = inline.segments.compactMap { if case .math(let source) = $0 { source } else { nil } }
        #expect(formulas == ["a_1 * b_2", "x_1 * y_2"])
    }

    @Test func displayMathAloneIsABlockAndFencesBecomeMathOrDiagrams() {
        let source = "$$x^2$$\n\n```math\n\\frac{1}{2}\n```\n\n```mermaid\ngraph LR\n  A --> B\n```\n\n```swift\nlet a = 1\n```\n"
        let blocks = MarkdownDocument.parse(source, baseURL: URL(filePath: "/tmp/m.md")).blocks
        #expect(blocks.count == 4)
        guard case .math(let first) = blocks[0], case .math(let second) = blocks[1], case .diagram(let diagram) = blocks[2],
              case .codeBlock(let language, _) = blocks[3]
        else { Issue.record("unexpected blocks"); return }
        #expect(first == "x^2")
        #expect(second == "\\frac{1}{2}")
        #expect(diagram.hasPrefix("graph LR"))
        #expect(language == "swift")
    }
}

struct MarkdownHTMLTests {
    let base = URL(filePath: "/tmp/doc/README.md")

    @Test func tagsAreReadAsData() throws {
        let tag = try #require(MarkdownHTML.tag(#"<img src="docs/a b.png" ALT='A &amp; B' width=200 height="100px" />"#))
        #expect(tag.name == "img")
        #expect(tag.isSelfClosing)
        #expect(tag.attributes["alt"] == "A & B")
        let image = try #require(MarkdownHTML.image(tag, baseURL: base, link: nil))
        #expect(image.url?.path(percentEncoded: false) == "/tmp/doc/docs/a b.png")
        #expect(image.width == 200)
        #expect(image.height == 100)
        #expect(MarkdownHTML.tag("<!-- comment -->") == nil)
        #expect(MarkdownHTML.tag("<3 not a tag>") == nil)
    }

    @Test func centeredBlockWithLinkedImageAndCaption() throws {
        let html = """
        <p align="center">
          <a href="https://example.com"><img src="logo.svg" alt="Logo" width="120"></a>
          <br>
          <em>Caption</em>
        </p>
        """
        let block = try #require(MarkdownHTML.block(html, baseURL: base))
        #expect(block.isCentered)
        let images = block.inline.segments.compactMap { if case .image(let image) = $0 { image } else { nil } }
        #expect(images.first?.link?.absoluteString == "https://example.com")
        #expect(images.first?.url?.lastPathComponent == "logo.svg")
        #expect(block.inline.plainText.contains("Caption"))
    }

    @Test func scriptsStylesAndCommentsAreDropped() {
        let html = "<div><script>alert('x')</script><style>p{}</style><!-- hidden -->Visible</div>"
        let block = MarkdownHTML.block(html, baseURL: base)
        #expect(block?.inline.plainText == "Visible")
        #expect(MarkdownHTML.block("<script>only()</script>", baseURL: base) == nil)
    }

    @Test func inlineHTMLInParagraphs() throws {
        let source = "Press <kbd>Cmd</kbd> and <b>bold <i>both</i></b><br>next <img src=\"x.png\" alt=\"X\"> end"
        let blocks = MarkdownDocument.parse(source, baseURL: base).blocks
        guard case .paragraph(let inline) = blocks.first else { Issue.record("expected paragraph"); return }
        #expect(inline.plainText == "Press Cmd and bold both\u{2028}next X end")
        #expect(inline.segments.contains { if case .image(let image) = $0 { image.alt == "X" } else { false } })
    }

    @Test func anchorTargetsFromHTML() {
        let blocks = MarkdownDocument.parse("<a name=\"install\"></a>\n\nText", baseURL: base).blocks
        guard case .html(let html) = blocks.first else { Issue.record("expected html"); return }
        #expect(html.anchors == ["install"])
    }
}

struct MarkdownAnchorTests {
    @Test func slugsMatchGitHub() {
        #expect(MarkdownAnchors.slug("Getting Started") == "getting-started")
        #expect(MarkdownAnchors.slug("What's new in v0.2?") == "whats-new-in-v02")
        #expect(MarkdownAnchors.slug("C++ & Swift_6") == "c--swift_6")
        #expect(MarkdownAnchors.slug("Ünïcödé 日本") == "ünïcödé-日本")
    }

    @Test func repeatedTitlesGetNumbers() {
        var anchors = MarkdownAnchors()
        #expect(["Usage", "Usage", "usage"].map { anchors.unique($0) } == ["usage", "usage-1", "usage-2"])
    }
}

@MainActor
struct MarkdownRendererTests {
    let base = URL(filePath: "/tmp/doc/README.md")

    private func render(_ source: String) -> MarkdownRendering {
        MarkdownRenderer.render(MarkdownDocument.parse(source, baseURL: base), zoom: 1)
    }

    @Test func headingsAndAnchorsHaveLocations() throws {
        let rendering = render("# Title\n\nIntro\n\n## Getting Started\n\n<a name=\"deep\"></a>\n\nDeep text")
        #expect(rendering.headings.map(\.title) == ["Title", "Getting Started"])
        #expect(rendering.headings.map(\.level) == [1, 2])
        let string = rendering.text.string as NSString
        let location = try #require(rendering.location(forFragment: "getting-started"))
        #expect(string.substring(with: NSRange(location: location, length: 15)) == "Getting Started")
        #expect(rendering.location(forFragment: "Getting%20Started") == location, "a title in the fragment is slugged")
        let deep = try #require(rendering.location(forFragment: "deep"))
        #expect(string.substring(with: NSRange(location: deep, length: 4)) == "Deep")
        #expect(rendering.location(forFragment: "missing") == nil)
    }

    @Test func externalLinksGetAnArrowAndLocalLinksDoNot() {
        let rendering = render("[web](https://example.com) [mail](mailto:a@example.com) [file](docs/guide.md) [here](#top)")
        var arrows = 0
        rendering.text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: rendering.text.length)) { value, range, _ in
            guard (value as? NSTextAttachment)?.attachmentCell is MarkdownSymbolCell else { return }
            arrows += 1
            #expect(rendering.text.attribute(.link, at: range.location, effectiveRange: nil) != nil, "the arrow is part of the link")
        }
        #expect(arrows == 2)
    }

    @Test func tablesFitTheWidthAndWrap() throws {
        let rendering = render("| Name | Description |\n|---|---|\n| A | \(String(repeating: "long words here ", count: 30)) |\n")
        let table = try #require(rendering.tables.first)
        #expect(table.columns.count == 2)
        #expect(table.apply(width: 400, linePadding: 5, text: rendering.text))
        let narrow: [CGFloat] = table.columns.map { $0[0].value(for: .width) }
        let total: CGFloat = narrow.reduce(0, +) + 2 * (20 + 1) + 1
        #expect(total <= 401, "the columns fit the width")
        #expect(narrow[1] > narrow[0], "the wordy column gets the room")
        #expect(!table.apply(width: 400, linePadding: 5, text: rendering.text), "nothing changes at the same width")
        #expect(table.apply(width: 5000, linePadding: 5, text: rendering.text))
        #expect(table.columns[1][0].value(for: .width) > narrow[1], "a wide view needs no wrapping")
    }

    @Test func imagesDrawingsAndRulesAreAttachments() {
        let rendering = render("![a](a.png)\n\n$$x$$\n\n```mermaid\ngraph LR\nA-->B\n```\n\n---\n\n- [x] done\n")
        #expect(rendering.images.count == 1)
        #expect(rendering.drawings.count == 2)
        var kinds: [String] = []
        rendering.text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: rendering.text.length)) { value, range, _ in
            guard let cell = (value as? NSTextAttachment)?.attachmentCell as? MarkdownAttachmentCell else { return }
            #expect(cell.characterIndex == range.location)
            kinds.append(String(describing: type(of: cell)))
        }
        #expect(kinds == ["MarkdownImageCell", "MarkdownWebCell", "MarkdownWebCell", "MarkdownRuleCell", "MarkdownSymbolCell"])
    }
}

@MainActor
struct LinkPolicyTests {
    let document = URL(filePath: "/tmp/doc/README.md")

    @Test func decidesByScheme() {
        let web = URL(string: "https://example.com/a")!
        #expect(LinkPolicy.action(for: web, documentURL: document) == .openExternally(web))
        let mail = URL(string: "mailto:a@example.com")!
        #expect(LinkPolicy.action(for: mail, documentURL: document) == .openExternally(mail))
        #expect(LinkPolicy.action(for: URL(string: "javascript:alert(1)")!, documentURL: document) == .ignore)
        #expect(LinkPolicy.action(for: URL(string: "ftp://example.com/x")!, documentURL: document) == .ignore)
    }

    @Test func anchorsInTheSameDocumentScroll() {
        let anchor = URL(string: "#install", relativeTo: document)!.absoluteURL
        #expect(LinkPolicy.action(for: anchor, documentURL: document) == .scrollToFragment("install"))
        #expect(LinkPolicy.action(for: URL(string: "./README.md", relativeTo: document)!.absoluteURL, documentURL: document) == .scrollToFragment(""))
    }

    @Test func otherFilesAreFollowedWithTheirFragment() {
        let other = URL(string: "docs/guide.md#setup", relativeTo: document)!.absoluteURL
        guard case .follow(let url) = LinkPolicy.action(for: other, documentURL: document) else { Issue.record("expected follow"); return }
        #expect(url.pathKey == "/tmp/doc/docs/guide.md")
        #expect(url.fragment == "setup")
    }
}

struct DocumentTrailTests {
    let a = URL(filePath: "/d/a.md"), b = URL(filePath: "/d/b.md"), c = URL(filePath: "/d/c.md")

    @Test func followingBuildsAndRevisitingTruncates() {
        var trail = DocumentTrail(root: a)
        #expect(!trail.isActive)
        trail.follow(b)
        trail.follow(c)
        #expect(trail.items.map(\.lastPathComponent) == ["a.md", "b.md", "c.md"])
        trail.follow(URL(filePath: "/d/./b.md"))
        #expect(trail.items.map(\.lastPathComponent) == ["a.md", "b.md"], "an open document is gone back to, not repeated")
        trail.follow(a)
        #expect(!trail.isActive)
    }

    @Test func backAndForward() {
        var trail = DocumentTrail(root: a)
        trail.follow(b)
        trail.follow(c)
        trail.goBack()
        #expect(trail.current.lastPathComponent == "b.md")
        #expect(trail.canGoForward)
        trail.goBack()
        #expect(!trail.isActive)
        #expect(!trail.canGoBack)
        trail.goForward()
        trail.goForward()
        #expect(trail.current.lastPathComponent == "c.md")
        #expect(!trail.canGoForward)
        trail.goBack(to: 0)
        #expect(trail.current.lastPathComponent == "a.md")
        trail.follow(c)
        #expect(!trail.canGoForward, "following a link clears Forward")
    }
}

@MainActor
struct BrowserModelLinkTests {
    let dir: TemporaryDirectory
    let defaults = UserDefaults(suiteName: "RastroTests.\(UUID().uuidString)")!

    init() throws {
        dir = try TemporaryDirectory()
        try FixtureFactory.populate(dir)
        _ = try dir.file("docs/setup.md", "# Setup\n")
    }

    private func makeModel() -> BrowserModel {
        BrowserModel(defaults: defaults, homeURL: dir.url, initialScope: .folder(dir.url), discoversLocations: false)
    }

    private var readme: URL { dir.url.appending(path: "README.md") }
    private func file(_ path: String) -> URL { dir.url.appending(path: path) }

    @Test func followingLinksBuildsATrailThatBackUnwinds() async {
        let model = makeModel()
        model.select(readme)
        await model.followLink(file("docs/guide.md"), from: readme)
        #expect(model.trailItems.map(\.lastPathComponent) == ["README.md", "guide.md"])
        #expect(model.target?.pathKey == file("docs/guide.md").pathKey)
        #expect(model.selection?.pathKey == file("docs/guide.md").pathKey, "the file list follows the document shown")
        #expect(await waitUntil { model.metadata?.name == "guide.md" })

        await model.followLink(URL(string: "setup.md#setup", relativeTo: file("docs/guide.md"))!.absoluteURL, from: file("docs/guide.md"))
        #expect(model.trailItems.map(\.lastPathComponent) == ["README.md", "guide.md", "setup.md"])
        #expect(model.anchorRequest?.fragment == "setup")

        model.goBack()
        model.goBack()
        #expect(model.trailItems.isEmpty, "back at the start, the trail is no longer shown")
        #expect(model.target?.pathKey == readme.pathKey)
        #expect(model.canGoForward)
        model.goForward()
        #expect(model.target?.pathKey == file("docs/guide.md").pathKey)

        await model.followLink(readme, from: file("docs/guide.md"))
        #expect(model.trailItems.isEmpty, "a link to the start goes back to it")
        #expect(model.target?.pathKey == readme.pathKey)
        #expect(!model.canGoForward, "following a link clears Forward")
    }

    @Test func followedDocumentsAreRevealedInTheFileList() async {
        let model = makeModel()
        model.select(readme)
        #expect(await waitUntil { model.tree.selectedURL?.pathKey == readme.pathKey })
        await model.followLink(file("docs/guide.md"), from: readme)
        #expect(await waitUntil { model.tree.selectedURL?.pathKey == file("docs/guide.md").pathKey },
                "the docs folder opens and the guide is selected")
        #expect(model.scope == .folder(dir.url), "the file list keeps its folder")
        #expect(model.trailItems.count == 2, "revealing the document doesn't end the trail")
        #expect(model.tree.expandedURLs().map(\.pathKey) == [file("docs").pathKey])

        await model.followLink(file("docs/setup.md"), from: file("docs/guide.md"))
        #expect(await waitUntil { model.tree.selectedURL?.pathKey == file("docs/setup.md").pathKey })
        model.goBack()
        #expect(model.tree.selectedURL?.pathKey == file("docs/guide.md").pathKey, "Back selects the previous document")
        model.goBack()
        #expect(model.tree.selectedURL?.pathKey == readme.pathKey)
        #expect(model.trailItems.isEmpty)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(model.canGoForward, "the tree reporting the selection back doesn't end the trail")
    }

    @Test func documentsTheFileListCantShowLeaveItUnselected() async throws {
        _ = try dir.file(".private/notes.md", "# Notes\n")
        let model = BrowserModel(defaults: defaults, homeURL: dir.url, initialScope: .folder(file("docs")), discoversLocations: false)
        let guide = file("docs/guide.md")
        model.select(guide)
        #expect(await waitUntil { model.tree.selectedURL?.pathKey == guide.pathKey })
        await model.followLink(readme, from: guide)
        #expect(model.scope == .folder(file("docs")), "a link never changes the file list's folder")
        #expect(model.target?.pathKey == readme.pathKey)
        #expect(model.selection == nil)
        #expect(model.tree.selectedURL == nil)
        model.goBack()
        #expect(model.tree.selectedURL?.pathKey == guide.pathKey)

        let home = makeModel()
        home.select(readme)
        await home.followLink(file(".private/notes.md"), from: readme)
        #expect(home.target?.lastPathComponent == "notes.md")
        #expect(home.selection == nil, "hidden files stay out of the list while they're hidden")
    }

    @Test func breadcrumbClicksGoBackAndSelectionEndsTheTrail() async {
        let model = makeModel()
        model.select(readme)
        await model.followLink(file("docs/guide.md"), from: readme)
        await model.followLink(file("docs/setup.md"), from: file("docs/guide.md"))
        model.goToTrailItem(1)
        #expect(model.trailItems.map(\.lastPathComponent) == ["README.md", "guide.md"])
        model.select(file("notes.txt"))
        #expect(model.trail == nil)
        #expect(model.target?.lastPathComponent == "notes.txt")
    }

    @Test func missingFilesSaySoAndChangeNothing() async {
        let model = makeModel()
        model.select(readme)
        await model.followLink(file("docs/missing.md"), from: readme)
        #expect(model.trail == nil)
        #expect(model.target?.pathKey == readme.pathKey)
        #expect(model.linkMessage?.contains("missing.md") == true)
        model.dismissLinkMessage()
        #expect(model.linkMessage == nil)
    }

    @Test func folderLinksOpenTheFolder() async {
        let model = makeModel()
        model.select(readme)
        await model.followLink(file("docs"), from: readme)
        #expect(model.scope == .folder(file("docs")))
        #expect(model.trail == nil)
        model.goBack()
        #expect(model.scope == .folder(dir.url))
    }

    @Test func linksFromADocumentNoLongerShownAreIgnored() async {
        let model = makeModel()
        model.select(file("notes.txt"))
        await model.followLink(file("docs/guide.md"), from: readme)
        #expect(model.trail == nil)
        #expect(model.target?.lastPathComponent == "notes.txt")
    }
}

@MainActor
struct WebRendererTests {
    @Test func drawsMathAndDiagramsAndReportsErrors() async throws {
        let renderer = WebRenderer(timeout: .seconds(20))
        let inline = try await renderer.render(WebRenderRequest(kind: .math(display: false), source: "x^2 + \\alpha", dark: false)).get()
        #expect(inline.size.width > 10 && inline.size.height > 5)
        #expect(inline.baseline > 0 && inline.baseline <= inline.size.height)
        #expect(NSImage(data: inline.pdf) != nil)

        let diagram = try await renderer.render(WebRenderRequest(kind: .diagram, source: "graph LR\n  A --> B", dark: true)).get()
        #expect(diagram.size.width > 40)

        let broken = await renderer.render(WebRenderRequest(kind: .math(display: true), source: "\\frac{1}{", dark: false))
        guard case .failure(.failed(let message)) = broken else { Issue.record("expected a parse error"); return }
        #expect(!message.isEmpty)
        #expect(renderer.cached(WebRenderRequest(kind: .math(display: true), source: "\\frac{1}{", dark: false)) != nil, "failures are cached too")
    }

    @Test func refusesOverlongSources() async {
        let renderer = WebRenderer()
        let result = await renderer.render(WebRenderRequest(kind: .diagram, source: String(repeating: "a", count: WebRenderer.maximumSourceLength + 1), dark: false))
        #expect(result == .failure(.tooLong))
    }
}

@MainActor
struct SyntaxColorTests {
    @Test func codeBlocksAndSourceFilesAreColored() throws {
        let rendering = MarkdownRenderer.render(
            MarkdownDocument.parse("```swift\nlet answer = 42 // note\n```\n", baseURL: URL(filePath: "/tmp/m.md")), zoom: 1)
        let string = rendering.text.string as NSString
        let keyword = string.range(of: "let")
        let color = rendering.text.attribute(.foregroundColor, at: keyword.location, effectiveRange: nil) as? NSColor
        #expect(color == SyntaxTheme.color(for: .keyword))

        let tokens = PreviewLoader.syntaxTokens("#!/usr/bin/env python3\nimport os\n", url: URL(filePath: "/tmp/tool"))
        #expect(tokens.contains { $0.kind == .keyword })
        #expect(PreviewLoader.syntaxTokens("import os\n", url: URL(filePath: "/tmp/notes.txt")).isEmpty)
    }
}

struct RevealChainTests {
    @Test func foldersBetweenTheBaseAndTheItem() {
        #expect(FileTreeController.folders(from: "/a", to: "/a/b/c/d.md", including: false) == ["/a/b", "/a/b/c"])
        #expect(FileTreeController.folders(from: "/a", to: "/a/d.md", including: false) == [])
        #expect(FileTreeController.folders(from: "/a", to: "/a/d.md", including: true) == ["/a"])
        #expect(FileTreeController.folders(from: "/", to: "/a/d.md", including: true) == ["/", "/a"])
        #expect(FileTreeController.folders(from: "/a", to: "/ab/d.md", including: false) == nil, "a sibling with a longer name isn't inside")
        #expect(FileTreeController.folders(from: "/a", to: "/a", including: false) == nil)
    }
}
