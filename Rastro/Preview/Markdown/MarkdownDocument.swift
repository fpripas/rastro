import Foundation

/// A Markdown file parsed into display blocks with Foundation's GitHub-flavored parser.
///
/// HTML is read only for images, links and simple formatting (see `MarkdownHTML`); nothing in it
/// runs. Link and image URLs are resolved against the document's folder; whether they are followed
/// or loaded is decided by the view. Math is lifted out before parsing so Markdown can't alter it.
struct MarkdownDocument: Sendable {
    /// New for every parse, so the view can tell a reload from a zoom change.
    let id = UUID()
    let blocks: [MarkdownBlock]

    static func parse(_ source: String, baseURL: URL) -> MarkdownDocument {
        let state = Performance.signposter.beginInterval("Parse Markdown")
        defer { Performance.signposter.endInterval("Parse Markdown", state) }

        let (frontMatter, body) = MarkdownFrontMatter.split(source)
        let leading = frontMatter.map { [MarkdownBlock.frontMatter($0)] } ?? []
        let math = MarkdownMathExtraction.extract(String(body))
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let attributed = try? AttributedString(markdown: math.source, options: options, baseURL: baseURL) else {
            return MarkdownDocument(blocks: leading + [.paragraph(MarkdownInline(segments: [.text(AttributedString(body))]))])
        }
        var builder = BlockBuilder(attributed, math: math, baseURL: baseURL)
        return MarkdownDocument(blocks: leading + builder.build())
    }
}

indirect enum MarkdownBlock: Sendable {
    case paragraph(MarkdownInline)
    /// `anchor` is the GitHub-style fragment that links to the heading (`#getting-started`).
    case heading(level: Int, MarkdownInline, anchor: String)
    case codeBlock(language: String?, code: String)
    /// Display math, from `$$…$$` alone in a paragraph or a ` ```math ` block.
    case math(String)
    /// A ` ```mermaid ` block.
    case diagram(String)
    /// HTML reduced to text, images and links; `anchors` are `<a name>` and `id` targets.
    case html(MarkdownHTMLBlock)
    case quote([MarkdownBlock])
    case list(ordered: Bool, items: [MarkdownListItem])
    case table(MarkdownTable)
    case thematicBreak
    /// YAML front matter at the top of the file, shown as keys and values.
    case frontMatter(MarkdownFrontMatter)
}

/// An image reference, from Markdown (`![alt](src)`) or HTML (`<img>`).
struct MarkdownImage: Sendable, Equatable {
    /// nil when the source couldn't be read as a URL.
    let url: URL?
    let alt: String
    /// Size requested by an HTML `width`/`height`, in points.
    var width: Double?
    var height: Double?
    /// Where clicking the image goes, when it is inside a link.
    var link: URL?
}

struct MarkdownInline: Sendable {
    enum Segment: Sendable {
        case text(AttributedString)
        case image(MarkdownImage)
        /// Inline math: the TeX source.
        case math(String)
    }

    var segments: [Segment]
    /// `<a name>` and `id` targets in the content's HTML, for `#links`.
    var anchors: [String] = []

    var plainText: String {
        segments.map {
            switch $0 {
            case .text(let text): String(text.characters)
            case .image(let image): image.alt
            case .math(let source): source
            }
        }.joined()
    }

    /// No text, images or math.
    var isVisuallyEmpty: Bool {
        segments.allSatisfy {
            if case .text(let text) = $0 { return text.characters.allSatisfy { $0.isWhitespace || $0 == "\u{2028}" } }
            return false
        }
    }
}

struct MarkdownListItem: Sendable {
    var ordinal: Int
    /// nil for an ordinary item; true/false for a checked/unchecked task.
    var isChecked: Bool?
    var blocks: [MarkdownBlock]
}

struct MarkdownTable: Sendable {
    enum Alignment: Sendable { case leading, center, trailing }

    var alignments: [Alignment]
    var header: [MarkdownInline]
    var rows: [[MarkdownInline]]
    /// The first column names what each row holds, as in front matter: shaded and in bold.
    var hasKeyColumn = false
}

/// GitHub-style heading fragments: lowercase, punctuation removed, spaces as hyphens, and `-1`,
/// `-2`… for repeated titles.
struct MarkdownAnchors {
    private var used: [String: Int] = [:]

    static func slug(_ title: String) -> String {
        var result = ""
        for scalar in title.lowercased().unicodeScalars {
            if scalar == " " || scalar == "-" {
                result.append("-")
            } else if scalar == "_" || scalar.properties.isAlphabetic || scalar.properties.numericType != nil
                        || scalar.properties.generalCategory == .nonspacingMark {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    mutating func unique(_ title: String) -> String {
        let base = Self.slug(title)
        let count = used[base, default: 0]
        used[base] = count + 1
        return count == 0 ? base : "\(base)-\(count)"
    }
}

/// Rebuilds the block tree from the flat runs of a parsed AttributedString.
///
/// Each run carries its stack of presentation intents (innermost first) with stable identities,
/// so walking outermost-first and reusing a container whose identity matches restores nesting.
private struct BlockBuilder {
    final class Node {
        let kind: PresentationIntent.Kind?
        let identity: Int
        let isHTML: Bool
        var children: [Node] = []
        var content = AttributedString()

        init(kind: PresentationIntent.Kind?, identity: Int, isHTML: Bool = false) {
            self.kind = kind
            self.identity = identity
            self.isHTML = isHTML
        }
    }

    let attributed: AttributedString
    let math: MarkdownMathExtraction
    let baseURL: URL
    var anchors = MarkdownAnchors()

    init(_ attributed: AttributedString, math: MarkdownMathExtraction, baseURL: URL) {
        self.attributed = attributed
        self.math = math
        self.baseURL = baseURL
    }

    mutating func build() -> [MarkdownBlock] {
        let root = Node(kind: nil, identity: -1)
        var htmlIdentity = -2
        for (intent, range) in attributed.runs[\.presentationIntent] {
            let slice = AttributedString(attributed[range])
            var current = root
            for component in (intent?.components ?? []).reversed() {
                if let last = current.children.last, last.identity == component.identity, !last.isHTML {
                    current = last
                } else {
                    let node = Node(kind: component.kind, identity: component.identity)
                    current.children.append(node)
                    current = node
                }
            }
            if current.kind.map(Self.isLeaf) ?? false {
                current.content.append(slice)
            } else {
                // Block HTML carries no leaf intent; keep it as its own block in its container.
                if let last = current.children.last, last.isHTML {
                    last.content.append(slice)
                } else {
                    let node = Node(kind: nil, identity: htmlIdentity, isHTML: true)
                    htmlIdentity -= 1
                    node.content = slice
                    current.children.append(node)
                }
            }
        }
        return blocks(root.children)
    }

    private static func isLeaf(_ kind: PresentationIntent.Kind) -> Bool {
        switch kind {
        case .paragraph, .header, .codeBlock, .thematicBreak, .tableCell: true
        default: false
        }
    }

    private mutating func blocks(_ nodes: [Node]) -> [MarkdownBlock] {
        var result: [MarkdownBlock] = []
        for node in nodes {
            if let block = block(node) { result.append(block) }
        }
        return result
    }

    private mutating func block(_ node: Node) -> MarkdownBlock? {
        if node.isHTML {
            let html = String(node.content.characters)
            return MarkdownHTML.block(html, baseURL: baseURL).map(MarkdownBlock.html)
        }
        guard let kind = node.kind else { return nil }
        switch kind {
        case .paragraph:
            let content = inline(node.content)
            // `$$…$$` alone in its paragraph is display math.
            if content.segments.count == 1, case .math(let source) = content.segments[0],
               isDisplayFormula(node.content) {
                return .math(source)
            }
            if content.isVisuallyEmpty {
                // Only an anchor, such as `<a name="install"></a>`: keep where it points.
                return content.anchors.isEmpty ? nil
                    : .html(MarkdownHTMLBlock(inline: content, isCentered: false, headingLevel: nil, anchors: content.anchors))
            }
            return .paragraph(content)
        case .header(let level):
            let content = inline(node.content)
            return .heading(level: level, content, anchor: anchors.unique(content.plainText))
        case .codeBlock(let language):
            var code = String(node.content.characters)
            if code.hasSuffix("\n") { code.removeLast() }
            let name = language.flatMap { $0.isEmpty ? nil : $0 }
            switch name?.split(separator: " ").first?.lowercased() {
            case "math"?: return .math(code)
            case "mermaid"?: return .diagram(code)
            default: return .codeBlock(language: name, code: code)
            }
        case .blockQuote:
            return .quote(blocks(node.children))
        case .orderedList, .unorderedList:
            let ordered = if case .orderedList = kind { true } else { false }
            var items: [MarkdownListItem] = []
            for (index, child) in node.children.enumerated() {
                items.append(listItem(child, fallbackOrdinal: index + 1))
            }
            return .list(ordered: ordered, items: items)
        case .listItem:
            return .list(ordered: false, items: [listItem(node, fallbackOrdinal: 1)])
        case .table(let columns):
            return .table(table(node, columns: columns))
        case .thematicBreak:
            return .thematicBreak
        default:
            let nested = blocks(node.children)
            if !nested.isEmpty { return .quote(nested) }
            return node.content.characters.isEmpty ? nil : .paragraph(inline(node.content))
        }
    }

    private func isDisplayFormula(_ content: AttributedString) -> Bool {
        for run in content.runs where run.inlinePresentationIntent?.contains(.code) == true {
            return math.formula(forCode: String(content[run.range].characters))?.isDisplay == true
        }
        return false
    }

    private mutating func listItem(_ node: Node, fallbackOrdinal: Int) -> MarkdownListItem {
        var ordinal = fallbackOrdinal
        if case .listItem(let value)? = node.kind { ordinal = value }
        var item = MarkdownListItem(ordinal: ordinal, isChecked: nil, blocks: blocks(node.children))
        // GitHub task lists: "[ ] " / "[x] " at the start of the item's first paragraph.
        if case .paragraph(var inline)? = item.blocks.first, case .text(var text)? = inline.segments.first {
            let prefix = String(text.characters.prefix(4))
            let marker: Bool? = switch prefix {
            case "[ ] ": false
            case "[x] ", "[X] ": true
            default: nil
            }
            if let marker {
                text.removeSubrange(text.startIndex..<text.index(text.startIndex, offsetByCharacters: 4))
                inline.segments[0] = .text(text)
                item.blocks[0] = .paragraph(inline)
                item.isChecked = marker
            }
        }
        return item
    }

    private func table(_ node: Node, columns: [PresentationIntent.TableColumn]) -> MarkdownTable {
        let alignments: [MarkdownTable.Alignment] = columns.map {
            switch $0.alignment {
            case .center: .center
            case .right: .trailing
            default: .leading
            }
        }
        func cells(_ row: Node) -> [MarkdownInline] {
            var result = Array(repeating: MarkdownInline(segments: []), count: max(columns.count, 1))
            for (index, cell) in row.children.enumerated() {
                var column = index
                if case .tableCell(let value)? = cell.kind { column = value }
                if column >= result.count {
                    result.append(contentsOf: Array(repeating: MarkdownInline(segments: []), count: column - result.count + 1))
                }
                result[column] = inline(cell.content)
            }
            return result
        }
        var header: [MarkdownInline] = []
        var rows: [[MarkdownInline]] = []
        for row in node.children {
            if case .tableHeaderRow? = row.kind { header = cells(row) } else { rows.append(cells(row)) }
        }
        return MarkdownTable(alignments: alignments, header: header, rows: rows)
    }

    /// Splits inline content into text, images and math, and applies inline HTML (images, line
    /// breaks, links and emphasis), which the parser reports as separate runs.
    private func inline(_ content: AttributedString) -> MarkdownInline {
        var state = InlineHTMLState(baseURL: baseURL)
        var pending = AttributedString()

        func flush(_ state: inout InlineHTMLState) {
            if !pending.characters.isEmpty { state.appendMarkdown(pending) }
            pending = AttributedString()
        }

        for run in content.runs {
            let slice = AttributedString(content[run.range])
            let intent = run.inlinePresentationIntent ?? []
            if let imageURL = run.imageURL {
                flush(&state)
                let image = MarkdownImage(url: imageURL.absoluteURL, alt: String(slice.characters), link: run.link ?? state.currentLink)
                state.appendSegment(.image(image))
            } else if intent.contains(.code), let formula = math.formula(forCode: String(slice.characters)) {
                flush(&state)
                state.appendSegment(.math(formula.source))
            } else if intent.contains(.inlineHTML) {
                // Adjacent tags arrive as one run ("</b><br>"), so read each one.
                for token in MarkdownHTML.tokens(String(slice.characters)) {
                    if token.hasPrefix("<"), let tag = MarkdownHTML.tag(token) {
                        flush(&state)
                        state.apply(tag)
                    } else if !token.hasPrefix("<!"), !token.hasPrefix("<?"), !state.isDropping {
                        pending.append(AttributedString(String(token)))
                    }
                }
            } else if intent.contains(.lineBreak) {
                pending.append(AttributedString("\u{2028}"))
            } else if intent.contains(.softBreak) {
                pending.append(AttributedString(" "))
            } else if state.isDropping {
                continue
            } else {
                pending.append(slice)
            }
        }
        flush(&state)
        return state.finish()
    }
}
