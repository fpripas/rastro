import Foundation

/// A Markdown file parsed into display blocks with Foundation's GitHub-flavored parser.
///
/// Raw HTML is kept as literal text and never interpreted. Link and image URLs are resolved
/// against the document's folder; whether they are followed or loaded is decided by the view.
struct MarkdownDocument: Sendable {
    let blocks: [MarkdownBlock]

    static func parse(_ source: String, baseURL: URL) -> MarkdownDocument {
        let state = Performance.signposter.beginInterval("Parse Markdown")
        defer { Performance.signposter.endInterval("Parse Markdown", state) }

        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let attributed = try? AttributedString(markdown: source, options: options, baseURL: baseURL) else {
            return MarkdownDocument(blocks: [.paragraph(MarkdownInline(segments: [.text(AttributedString(source))]))])
        }
        return MarkdownDocument(blocks: BlockBuilder(attributed).build())
    }
}

indirect enum MarkdownBlock: Sendable {
    case paragraph(MarkdownInline)
    case heading(level: Int, MarkdownInline)
    case codeBlock(language: String?, code: String)
    /// Raw HTML shown as source text, never rendered.
    case html(String)
    case quote([MarkdownBlock])
    case list(ordered: Bool, items: [MarkdownListItem])
    case table(MarkdownTable)
    case thematicBreak
}

struct MarkdownInline: Sendable {
    enum Segment: Sendable {
        case text(AttributedString)
        case image(url: URL?, alt: String)
    }

    var segments: [Segment]

    var plainText: String {
        segments.map {
            switch $0 {
            case .text(let text): String(text.characters)
            case .image(_, let alt): alt
            }
        }.joined()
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
    var header: [AttributedString]
    var rows: [[AttributedString]]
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

    init(_ attributed: AttributedString) {
        self.attributed = attributed
    }

    func build() -> [MarkdownBlock] {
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
                // Block HTML carries no leaf intent; keep it as a literal block in its container.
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

    private func blocks(_ nodes: [Node]) -> [MarkdownBlock] {
        nodes.compactMap(block)
    }

    private func block(_ node: Node) -> MarkdownBlock? {
        if node.isHTML {
            let text = String(node.content.characters).trimmingCharacters(in: .newlines)
            return text.isEmpty ? nil : .html(text)
        }
        guard let kind = node.kind else { return nil }
        switch kind {
        case .paragraph:
            return .paragraph(inline(node.content))
        case .header(let level):
            return .heading(level: level, inline(node.content))
        case .codeBlock(let language):
            var code = String(node.content.characters)
            if code.hasSuffix("\n") { code.removeLast() }
            return .codeBlock(language: language.flatMap { $0.isEmpty ? nil : $0 }, code: code)
        case .blockQuote:
            return .quote(blocks(node.children))
        case .orderedList, .unorderedList:
            let ordered = if case .orderedList = kind { true } else { false }
            let items = node.children.enumerated().map { index, child in listItem(child, fallbackOrdinal: index + 1) }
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

    private func listItem(_ node: Node, fallbackOrdinal: Int) -> MarkdownListItem {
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
        func cells(_ row: Node) -> [AttributedString] {
            var result = Array(repeating: AttributedString(), count: max(columns.count, 1))
            for (index, cell) in row.children.enumerated() {
                var column = index
                if case .tableCell(let value)? = cell.kind { column = value }
                if column >= result.count { result.append(contentsOf: Array(repeating: AttributedString(), count: column - result.count + 1)) }
                result[column] = cell.content
            }
            return result
        }
        var header: [AttributedString] = []
        var rows: [[AttributedString]] = []
        for row in node.children {
            if case .tableHeaderRow? = row.kind { header = cells(row) } else { rows.append(cells(row)) }
        }
        return MarkdownTable(alignments: alignments, header: header, rows: rows)
    }

    /// Splits inline content into text and images, so images can be shown as blocks.
    private func inline(_ content: AttributedString) -> MarkdownInline {
        var segments: [MarkdownInline.Segment] = []
        for (imageURL, range) in content.runs[\.imageURL] {
            let slice = AttributedString(content[range])
            if let imageURL {
                segments.append(.image(url: imageURL.absoluteURL, alt: String(slice.characters)))
            } else if case .text(let previous)? = segments.last {
                segments[segments.count - 1] = .text(previous + slice)
            } else {
                segments.append(.text(slice))
            }
        }
        return MarkdownInline(segments: segments)
    }
}
