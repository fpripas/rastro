import AppKit

/// Fonts and spacing for rendered Markdown at one zoom level. At 100% the sizes match the system
/// text styles exactly.
@MainActor
struct MarkdownStyle {
    let zoom: Double
    let body: NSFont
    let code: NSFont

    init(zoom: Double) {
        self.zoom = zoom
        body = .systemFont(ofSize: Self.size(.body, zoom))
        code = .monospacedSystemFont(ofSize: Self.size(.callout, zoom), weight: .regular)
    }

    static func size(_ style: NSFont.TextStyle, _ zoom: Double) -> CGFloat {
        NSFont.preferredFont(forTextStyle: style).pointSize * zoom
    }

    func heading(_ level: Int) -> NSFont {
        switch level {
        case 1: .systemFont(ofSize: Self.size(.largeTitle, zoom), weight: .bold)
        case 2: .systemFont(ofSize: Self.size(.title1, zoom), weight: .bold)
        case 3: .systemFont(ofSize: Self.size(.title2, zoom), weight: .semibold)
        case 4: .systemFont(ofSize: Self.size(.title3, zoom), weight: .semibold)
        default: .systemFont(ofSize: Self.size(.headline, zoom), weight: .bold)
        }
    }

    /// Space between blocks.
    var gap: CGFloat { 12 * zoom }
    /// Space between list items, and between blocks inside one.
    var listGap: CGFloat { 4 * zoom }
    var lineSpacing: CGFloat { 3 * zoom }
    var cellPadding: NSSize { NSSize(width: 10 * zoom, height: 6 * zoom) }
}

struct MarkdownHeadingMark: Equatable {
    let level: Int
    let title: String
    /// The heading's text, without its line break.
    let range: NSRange
}

/// A document's rendered text, and what the view needs to finish it: where headings are, which
/// images and drawings to load, and the tables whose columns follow the view's width.
@MainActor
final class MarkdownRendering {
    let text = NSMutableAttributedString()
    /// Heading slugs and HTML anchors, to character locations.
    private(set) var anchors: [String: Int] = [:]
    private(set) var headings: [MarkdownHeadingMark] = []
    fileprivate(set) var images: [MarkdownImageCell] = []
    fileprivate(set) var drawings: [MarkdownWebCell] = []
    fileprivate(set) var tables: [MarkdownTableLayout] = []

    fileprivate func addAnchor(_ name: String, at location: Int) {
        guard !name.isEmpty, anchors[name] == nil else { return }
        anchors[name] = location
    }

    fileprivate func addHeading(_ heading: MarkdownHeadingMark) { headings.append(heading) }

    /// Where `#fragment` points: a heading slug or an HTML anchor, matched as GitHub does.
    func location(forFragment fragment: String) -> Int? {
        let decoded = fragment.removingPercentEncoding ?? fragment
        for candidate in [decoded, decoded.lowercased(), MarkdownAnchors.slug(decoded)] {
            if let location = anchors[candidate] { return location }
        }
        return nil
    }

    var cells: [MarkdownAttachmentCell] { images + drawings }
}

/// A table whose column widths are recomputed for the width of the view, so it never needs to
/// scroll sideways: columns get the width their content needs when it fits, and otherwise share
/// the room in proportion to it, wrapping cell text between words.
@MainActor
final class MarkdownTableLayout {
    let table: NSTextTable
    /// Each column's cell blocks.
    let columns: [[NSTextTableBlock]]
    /// Each column's cell text ranges, without their line breaks.
    let cellRanges: [[NSRange]]
    let range: NSRange
    /// Horizontal space taken by enclosing lists and quotes.
    let inset: CGFloat
    let padding: CGFloat
    let zoom: Double
    private var measured: [(min: CGFloat, max: CGFloat)]?
    private var applied: [CGFloat] = []

    fileprivate init(table: NSTextTable, columns: [[NSTextTableBlock]], cellRanges: [[NSRange]], range: NSRange,
                     inset: CGFloat, padding: CGFloat, zoom: Double) {
        self.table = table
        self.columns = columns
        self.cellRanges = cellRanges
        self.range = range
        self.inset = inset
        self.padding = padding
        self.zoom = zoom
    }

    /// Forget measurements, after an image or drawing in the table changed size.
    func invalidate() { measured = nil }

    /// Sets column widths for a text area `width` wide, whose lines lose `linePadding` at each end
    /// (inside table cells too). Returns whether any width changed.
    func apply(width: CGFloat, linePadding: CGFloat, text: NSAttributedString) -> Bool {
        let measured = self.measured ?? measure(text)
        self.measured = measured
        let count = measured.count
        guard count > 0 else { return false }
        let extras = CGFloat(count) * (padding * 2 + 1 + linePadding * 2) + 1
        let available = max(width - inset - extras, CGFloat(count) * 24 * zoom)
        let sumMax = measured.reduce(0) { $0 + $1.max }
        let sumMin = measured.reduce(0) { $0 + $1.min }
        var widths: [CGFloat]
        if sumMax <= available {
            widths = measured.map(\.max)
        } else if sumMin >= available {
            widths = measured.map { max(12 * zoom, $0.min * available / max(sumMin, 1)) }
        } else {
            let share = (available - sumMin) / max(sumMax - sumMin, 1)
            widths = measured.map { $0.min + ($0.max - $0.min) * share }
        }
        widths = widths.map { ($0 + linePadding * 2).rounded(.up) }
        guard widths != applied else { return false }
        applied = widths
        for (column, blocks) in columns.enumerated() {
            for block in blocks { block.setValue(widths[column], type: .absoluteValueType, for: .width) }
        }
        return true
    }

    /// Each column's narrowest sensible width (its longest word or an image's minimum) and the width
    /// its longest line needs. Large tables are measured from their first rows.
    private func measure(_ text: NSAttributedString) -> [(min: CGFloat, max: CGFloat)] {
        let length = text.length
        return cellRanges.map { ranges in
            var low: CGFloat = 8 * zoom
            var high: CGFloat = 8 * zoom
            for range in ranges.prefix(400) where range.length > 0 && NSMaxRange(range) <= length {
                let cell = NSMutableAttributedString(attributedString: text.attributedSubstring(from: range))
                cell.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: cell.length))
                let bounds = cell.boundingRect(with: NSSize(width: 100_000, height: 100_000), options: [.usesLineFragmentOrigin])
                high = max(high, bounds.width.rounded(.up) + 2)
                low = max(low, Self.longestWord(in: cell, zoom: zoom))
            }
            return (min(low, high), high)
        }
    }

    private static func longestWord(in cell: NSAttributedString, zoom: Double) -> CGFloat {
        let string = cell.string as NSString
        var widest: CGFloat = 0
        // Attachments can shrink to fit, so they only ask for a modest minimum.
        cell.enumerateAttribute(.attachment, in: NSRange(location: 0, length: cell.length)) { value, _, _ in
            if let cellObject = (value as? NSTextAttachment)?.attachmentCell as? MarkdownAttachmentCell {
                widest = max(widest, min(cellObject.layout(lineWidth: 10_000).size.width, 60 * zoom))
            }
        }
        var longest = NSRange(location: 0, length: 0)
        var start = 0
        for index in 0...string.length {
            let isBreak = index == string.length || {
                let c = string.character(at: index)
                return c == 0x20 || c == 0x0A || c == 0x09 || c == 0x2028 || c == 0xFFFC || c == 0xA0
            }()
            if isBreak {
                if index - start > longest.length { longest = NSRange(location: start, length: index - start) }
                start = index + 1
            }
        }
        if longest.length > 0 {
            widest = max(widest, cell.attributedSubstring(from: longest).size().width.rounded(.up) + 2)
        }
        return widest
    }
}

/// A text block whose fill stays inside its margins, with rounded corners. AppKit paints a
/// block's own background color over its margins too, which would join a code block to the block
/// above it; borders it already draws inside the margins.
final class MarkdownTextBlock: NSTextBlock {
    var fill: NSColor?
    var cornerRadius: CGFloat = 0

    override func drawBackground(withFrame frameRect: NSRect, in controlView: NSView?, characterRange charRange: NSRange,
                                 layoutManager: NSLayoutManager) {
        if let fill {
            let left = width(for: .margin, edge: .minX)
            let top = width(for: .margin, edge: .minY)
            let frame = NSRect(x: frameRect.minX + left, y: frameRect.minY + top,
                               width: frameRect.size.width - left - width(for: .margin, edge: .maxX),
                               height: frameRect.size.height - top - width(for: .margin, edge: .maxY))
            if frame.size.width > 0, frame.size.height > 0 {
                fill.setFill()
                NSBezierPath(roundedRect: frame, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            }
        }
        // The view is optional in the macOS 27 SDK and required in earlier ones; text is always
        // drawn in one here, so unwrapping it builds with both.
        if let controlView {
            super.drawBackground(withFrame: frameRect, in: controlView, characterRange: charRange, layoutManager: layoutManager)
        }
    }

    override func copy(with zone: NSZone? = nil) -> Any {
        let copy = super.copy(with: zone)
        if let copy = copy as? MarkdownTextBlock {
            copy.fill = fill
            copy.cornerRadius = cornerRadius
        }
        return copy
    }
}

/// Turns parsed Markdown into one attributed string for a TextKit 1 text view.
@MainActor
struct MarkdownRenderer {
    /// Where a block sits: enclosing quote and table blocks, list indentation, and the list marker
    /// still to be placed at the start of the item's first paragraph.
    private struct Context {
        var blocks: [NSTextBlock] = []
        var indent: CGFloat = 0
        /// Distance from the text area's leading edge, for table widths.
        var inset: CGFloat = 0
        var color: NSColor = .labelColor
        var listDepth = 0
        var marker: NSAttributedString?
        var markerWidth: CGFloat = 0
        /// Gap between consecutive blocks in this container.
        var gap: CGFloat
    }

    static let externalSchemes: Set<String> = ["http", "https", "mailto"]

    /// A text block as wide as its container. Without a width, a block shrinks to its narrowest
    /// content; margins, borders and padding come out of this width.
    private static func fullWidthBlock() -> MarkdownTextBlock {
        let block = MarkdownTextBlock()
        block.setContentWidth(100, type: .percentageValueType)
        return block
    }

    let style: MarkdownStyle
    let rendering = MarkdownRendering()
    private var fonts: [String: NSFont] = [:]

    init(zoom: Double) {
        style = MarkdownStyle(zoom: zoom)
    }

    static func render(_ document: MarkdownDocument, zoom: Double) -> MarkdownRendering {
        var renderer = MarkdownRenderer(zoom: zoom)
        var context = Context(gap: renderer.style.gap)
        renderer.blocks(document.blocks, context: &context, before: 0)
        renderer.finish()
        return renderer.rendering
    }

    private var text: NSMutableAttributedString { rendering.text }

    /// Gives every attachment cell its character index, which the view needs to relay it out.
    private func finish() {
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let cell = (value as? NSTextAttachment)?.attachmentCell as? MarkdownAttachmentCell {
                cell.characterIndex = range.location
            }
        }
    }

    // MARK: Blocks

    private mutating func blocks(_ blocks: [MarkdownBlock], context: inout Context, before first: CGFloat) {
        for (index, block) in blocks.enumerated() {
            self.block(block, context: &context, before: index == 0 ? first : context.gap)
        }
    }

    private mutating func block(_ block: MarkdownBlock, context: inout Context, before: CGFloat) {
        switch block {
        case .paragraph(let inline):
            paragraph(self.inline(inline, font: style.body, color: context.color), font: style.body, context: &context, before: before)

        case .heading(let level, let inline, let anchor):
            heading(level: level, content: inline, anchors: [anchor], context: &context, before: before)

        case .codeBlock(let language, let code):
            codeBlock(code, language: language, context: &context, before: before)

        case .math(let source):
            let cell = MarkdownWebCell(kind: .math(display: true), source: source, zoom: style.zoom)
            rendering.drawings.append(cell)
            paragraph(attachment(cell, font: style.body), font: style.body, context: &context, before: before, alignment: .center)

        case .diagram(let source):
            let cell = MarkdownWebCell(kind: .diagram, source: source, zoom: style.zoom)
            rendering.drawings.append(cell)
            paragraph(attachment(cell, font: style.body), font: style.body, context: &context, before: before, alignment: .center)

        case .html(let html):
            if html.inline.isVisuallyEmpty {
                // Only anchors: they point at whatever comes next.
                for anchor in html.anchors { rendering.addAnchor(anchor, at: text.length) }
            } else if let level = html.headingLevel {
                heading(level: level, content: html.inline, anchors: html.anchors, context: &context, before: before,
                        alignment: html.isCentered ? .center : .natural)
            } else {
                for anchor in html.anchors { rendering.addAnchor(anchor, at: text.length) }
                paragraph(inline(html.inline, font: style.body, color: context.color), font: style.body, context: &context,
                          before: before, alignment: html.isCentered ? .center : .natural)
            }

        case .quote(let children):
            guard !children.isEmpty else { return }
            let spacing = placeMarkerAlone(&context, before: before)
            let block = Self.fullWidthBlock()
            block.setWidth(3 * style.zoom, type: .absoluteValueType, for: .border, edge: .minX)
            block.setBorderColor(.quaternaryLabelColor, for: .minX)
            block.setWidth(12 * style.zoom, type: .absoluteValueType, for: .padding, edge: .minX)
            block.setWidth(spacing, type: .absoluteValueType, for: .margin, edge: .minY)
            block.setWidth(context.indent, type: .absoluteValueType, for: .margin, edge: .minX)
            var inner = Context(blocks: context.blocks + [block], inset: context.inset + context.indent + 15 * style.zoom,
                                color: .secondaryLabelColor, listDepth: context.listDepth, gap: context.gap)
            blocks(children, context: &inner, before: 0)

        case .list(let ordered, let items):
            list(ordered: ordered, items: items, context: &context, before: before)

        case .table(let table):
            self.table(table, context: &context, before: before)

        case .thematicBreak:
            let cell = MarkdownRuleCell(zoom: style.zoom)
            paragraph(attachment(cell, font: style.body), font: style.body, context: &context, before: before)

        case .frontMatter(let frontMatter):
            let rows = frontMatter.entries.map { entry in
                [entry.key, entry.value].map { text in
                    // Line separators keep a value's line breaks inside its cell.
                    MarkdownInline(segments: [.text(AttributedString(text.replacingOccurrences(of: "\n", with: "\u{2028}")))])
                }
            }
            table(MarkdownTable(alignments: [.leading, .leading], header: [], rows: rows, hasKeyColumn: true),
                  context: &context, before: before)
        }
    }

    private mutating func heading(level: Int, content: MarkdownInline, anchors: [String], context: inout Context,
                                  before: CGFloat, alignment: NSTextAlignment = .natural) {
        let font = style.heading(level)
        let spacing = text.length == 0 ? before : max(before, (level <= 2 ? 22 : 16) * style.zoom)
        let start = text.length
        let line = inline(content, font: font, color: context.color)
        if level <= 2 {
            // Top-level headings are underlined across the column, as on GitHub.
            let block = Self.fullWidthBlock()
            block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
            block.setBorderColor(.separatorColor, for: .maxY)
            block.setWidth(6 * style.zoom, type: .absoluteValueType, for: .padding, edge: .maxY)
            block.setWidth(spacing, type: .absoluteValueType, for: .margin, edge: .minY)
            var inner = context
            inner.blocks.append(block)
            paragraph(line, font: font, context: &inner, before: 0, alignment: alignment, headerLevel: level)
            context.marker = inner.marker
        } else {
            paragraph(line, font: font, context: &context, before: spacing, alignment: alignment, headerLevel: level)
        }
        for anchor in anchors { rendering.addAnchor(anchor, at: start) }
        rendering.addHeading(MarkdownHeadingMark(level: level, title: content.plainText,
                                                 range: NSRange(location: start, length: max(0, text.length - start - 1))))
    }

    private mutating func codeBlock(_ code: String, language: String?, context: inout Context, before: CGFloat) {
        let spacing = placeMarkerAlone(&context, before: before)
        let block = Self.fullWidthBlock()
        block.fill = .quaternarySystemFill
        block.cornerRadius = 6 * style.zoom
        block.setWidth(12 * style.zoom, type: .absoluteValueType, for: .padding, edge: .minX)
        block.setWidth(12 * style.zoom, type: .absoluteValueType, for: .padding, edge: .maxX)
        block.setWidth(10 * style.zoom, type: .absoluteValueType, for: .padding, edge: .minY)
        block.setWidth(10 * style.zoom, type: .absoluteValueType, for: .padding, edge: .maxY)
        block.setWidth(spacing, type: .absoluteValueType, for: .margin, edge: .minY)
        block.setWidth(context.indent, type: .absoluteValueType, for: .margin, edge: .minX)
        let paragraph = NSMutableParagraphStyle()
        paragraph.textBlocks = context.blocks + [block]
        paragraph.lineSpacing = 2 * style.zoom
        paragraph.lineBreakMode = .byWordWrapping
        let fence = language.flatMap { SyntaxLanguage(fence: $0) }
        let content = NSMutableAttributedString(attributedString: SyntaxTheme.attributedString(code, language: fence, font: style.code))
        content.append(NSAttributedString(string: "\n", attributes: [.font: style.code]))
        content.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: content.length))
        text.append(content)
    }

    private mutating func list(ordered: Bool, items: [MarkdownListItem], context: inout Context, before: CGFloat) {
        let markerFont = NSFont.monospacedDigitSystemFont(ofSize: style.body.pointSize, weight: .regular)
        var markerWidth = 20 * style.zoom
        if ordered, let widest = items.map(\.ordinal).max() {
            let width = ("\(widest)." as NSString).size(withAttributes: [.font: markerFont]).width
            markerWidth = max(markerWidth, (width + 8 * style.zoom).rounded(.up))
        }
        for (index, item) in items.enumerated() {
            var inner = context
            inner.indent = context.indent + markerWidth
            inner.markerWidth = markerWidth
            inner.listDepth = context.listDepth + 1
            inner.gap = style.listGap * 2
            inner.marker = marker(ordered: ordered, item: item, depth: context.listDepth, font: markerFont)
            let itemBefore = index == 0 ? before : style.listGap
            if item.blocks.isEmpty {
                paragraph(NSAttributedString(), font: style.body, context: &inner, before: itemBefore)
            } else {
                blocks(item.blocks, context: &inner, before: itemBefore)
            }
        }
    }

    private func marker(ordered: Bool, item: MarkdownListItem, depth: Int, font: NSFont) -> NSAttributedString {
        if let checked = item.isChecked {
            let cell = MarkdownSymbolCell(symbol: checked ? "checkmark.square" : "square", pointSize: style.body.pointSize,
                                          color: .secondaryLabelColor,
                                          label: checked ? String(localized: "Completed task") : String(localized: "Incomplete task"),
                                          zoom: style.zoom)
            return attachment(cell, font: style.body)
        }
        let text = ordered ? "\(item.ordinal)." : ["•", "◦", "▪︎"][depth % 3]
        return NSAttributedString(string: text, attributes: [.font: ordered ? font : style.body, .foregroundColor: NSColor.secondaryLabelColor])
    }

    private mutating func table(_ table: MarkdownTable, context: inout Context, before: CGFloat) {
        let columnCount = max(table.alignments.count, table.header.count, table.rows.map(\.count).max() ?? 0)
        guard columnCount > 0 else { return }
        let spacing = placeMarkerAlone(&context, before: before)
        let textTable = NSTextTable()
        textTable.numberOfColumns = columnCount
        textTable.layoutAlgorithm = .automaticLayoutAlgorithm
        textTable.collapsesBorders = true
        textTable.hidesEmptyCells = false
        textTable.setWidth(spacing, type: .absoluteValueType, for: .margin, edge: .minY)
        textTable.setWidth(context.indent, type: .absoluteValueType, for: .margin, edge: .minX)

        let padding = style.cellPadding
        let bold = NSFont.systemFont(ofSize: style.body.pointSize, weight: .semibold)
        var columns = Array(repeating: [NSTextTableBlock](), count: columnCount)
        var ranges = Array(repeating: [NSRange](), count: columnCount)
        let start = text.length
        var rows: [(cells: [MarkdownInline], isHeader: Bool)] = []
        if !table.header.isEmpty { rows.append((table.header, true)) }
        rows += table.rows.map { ($0, false) }

        for (rowIndex, row) in rows.enumerated() {
            for column in 0..<columnCount {
                let block = NSTextTableBlock(table: textTable, startingRow: rowIndex, rowSpan: 1, startingColumn: column, columnSpan: 1)
                block.setWidth(padding.width, type: .absoluteValueType, for: .padding, edge: .minX)
                block.setWidth(padding.width, type: .absoluteValueType, for: .padding, edge: .maxX)
                block.setWidth(padding.height, type: .absoluteValueType, for: .padding, edge: .minY)
                block.setWidth(padding.height, type: .absoluteValueType, for: .padding, edge: .maxY)
                block.setWidth(1, type: .absoluteValueType, for: .border)
                block.setBorderColor(.separatorColor)
                let isKey = table.hasKeyColumn && column == 0
                if row.isHeader || isKey { block.backgroundColor = .quaternarySystemFill }
                columns[column].append(block)

                let paragraph = NSMutableParagraphStyle()
                paragraph.textBlocks = context.blocks + [block]
                paragraph.lineSpacing = 2 * style.zoom
                paragraph.alignment = switch column < table.alignments.count ? table.alignments[column] : .leading {
                case .leading: .natural
                case .center: .center
                case .trailing: .right
                }
                let cell = column < row.cells.count ? row.cells[column] : MarkdownInline(segments: [])
                let font = row.isHeader || isKey ? bold : style.body
                let content = NSMutableAttributedString(attributedString: inline(cell, font: font, color: context.color))
                ranges[column].append(NSRange(location: text.length, length: content.length))
                content.append(NSAttributedString(string: "\n", attributes: [.font: font]))
                content.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: content.length))
                text.append(content)
            }
        }
        rendering.tables.append(MarkdownTableLayout(
            table: textTable, columns: columns, cellRanges: ranges, range: NSRange(location: start, length: text.length - start),
            inset: context.inset + context.indent, padding: padding.width, zoom: style.zoom))
    }

    // MARK: Paragraphs

    /// Places a pending list marker on its own line before a block that can't hold it (code,
    /// quotes, tables). Returns the spacing left for the block itself.
    private mutating func placeMarkerAlone(_ context: inout Context, before: CGFloat) -> CGFloat {
        guard context.marker != nil else { return before }
        paragraph(NSAttributedString(), font: style.body, context: &context, before: before)
        return style.listGap
    }

    private mutating func paragraph(_ content: NSAttributedString, font: NSFont, context: inout Context, before: CGFloat,
                                    alignment: NSTextAlignment = .natural, headerLevel: Int = 0) {
        let line = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.textBlocks = context.blocks
        paragraph.paragraphSpacingBefore = before
        paragraph.lineSpacing = style.lineSpacing
        paragraph.alignment = alignment
        paragraph.headIndent = context.indent
        paragraph.firstLineHeadIndent = context.indent
        paragraph.tabStops = []
        paragraph.headerLevel = headerLevel
        if let marker = context.marker {
            // The marker hangs to the left of the item's text, which starts at a tab stop.
            line.append(marker)
            line.append(NSAttributedString(string: "\t", attributes: [.font: style.body]))
            paragraph.firstLineHeadIndent = context.indent - context.markerWidth
            paragraph.tabStops = [NSTextTab(textAlignment: .natural, location: context.indent)]
            context.marker = nil
        }
        line.append(content)
        line.append(NSAttributedString(string: "\n", attributes: [.font: font]))
        line.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: line.length))
        text.append(line)
    }

    // MARK: Inline content

    private mutating func inline(_ inline: MarkdownInline, font: NSFont, color: NSColor) -> NSAttributedString {
        // Called just before the content is added, so this is where it will start.
        for anchor in inline.anchors { rendering.addAnchor(anchor, at: text.length) }
        let result = NSMutableAttributedString()
        for segment in inline.segments {
            switch segment {
            case .text(let attributed):
                appendText(attributed, to: result, font: font, color: color)
            case .image(let image):
                let cell = MarkdownImageCell(reference: image, zoom: style.zoom)
                rendering.images.append(cell)
                var extra: [NSAttributedString.Key: Any] = [:]
                if let link = image.link {
                    extra[.link] = link
                    extra[.toolTip] = Self.toolTip(for: link)
                } else if !image.alt.isEmpty {
                    extra[.toolTip] = image.alt
                }
                result.append(attachment(cell, font: font, attributes: extra))
                if let link = image.link, Self.isExternal(link) { result.append(externalArrow(link, font: font)) }
            case .math(let source):
                let cell = MarkdownWebCell(kind: .math(display: false), source: source, zoom: style.zoom)
                rendering.drawings.append(cell)
                result.append(attachment(cell, font: font))
            }
        }
        return result
    }

    private mutating func appendText(_ attributed: AttributedString, to result: NSMutableAttributedString, font: NSFont, color: NSColor) {
        let runs = Array(attributed.runs)
        for (index, run) in runs.enumerated() {
            let string = String(attributed[run.range].characters)
            guard !string.isEmpty else { continue }
            let intent = run.inlinePresentationIntent ?? []
            var attributes: [NSAttributedString.Key: Any] = [.font: self.font(font, intent: intent), .foregroundColor: color]
            if intent.contains(.code) { attributes[.backgroundColor] = NSColor.quaternarySystemFill }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link {
                attributes[.link] = link
                attributes[.toolTip] = Self.toolTip(for: link)
            }
            result.append(NSAttributedString(string: string, attributes: attributes))
            // An arrow after the last run of a web or mail link marks it as leaving Rastro.
            if let link = run.link, Self.isExternal(link), index == runs.count - 1 || runs[index + 1].link != link {
                result.append(externalArrow(link, font: font))
            }
        }
    }

    private func externalArrow(_ link: URL, font: NSFont) -> NSAttributedString {
        let cell = MarkdownSymbolCell(symbol: "arrow.up.right", pointSize: (font.pointSize * 0.62).rounded(), color: .linkColor,
                                      label: String(localized: "Opens in your browser"), zoom: style.zoom)
        return attachment(cell, font: font, attributes: [.link: link, .toolTip: Self.toolTip(for: link)])
    }

    static func isExternal(_ url: URL) -> Bool { externalSchemes.contains(url.scheme?.lowercased() ?? "") }

    static func toolTip(for url: URL) -> String {
        if url.isFileURL {
            var path = PathFormatting.absolutePath(of: url)
            if let fragment = url.fragment(percentEncoded: false), !fragment.isEmpty { path += "#" + fragment }
            return path
        }
        if url.scheme?.lowercased() == "mailto" { return url.absoluteString.dropFirst("mailto:".count).removingPercentEncoding ?? url.absoluteString }
        return url.absoluteString
    }

    private func attachment(_ cell: MarkdownAttachmentCell, font: NSFont, attributes: [NSAttributedString.Key: Any] = [:]) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.attachmentCell = cell
        cell.attachment = attachment
        let result = NSMutableAttributedString(attachment: attachment)
        var all = attributes
        all[.font] = font
        result.addAttributes(all, range: NSRange(location: 0, length: result.length))
        return result
    }

    private mutating func font(_ base: NSFont, intent: InlinePresentationIntent) -> NSFont {
        let relevant = intent.intersection([.stronglyEmphasized, .emphasized, .code])
        guard !relevant.isEmpty else { return base }
        let key = "\(base.fontName) \(base.pointSize) \(relevant.rawValue)"
        if let cached = fonts[key] { return cached }
        var font = base
        if relevant.contains(.code) {
            let isBold = base.fontDescriptor.symbolicTraits.contains(.bold)
            font = .monospacedSystemFont(ofSize: (base.pointSize * 0.9).rounded(), weight: isBold ? .semibold : .regular)
        }
        var traits = font.fontDescriptor.symbolicTraits
        if relevant.contains(.stronglyEmphasized) { traits.insert(.bold) }
        if relevant.contains(.emphasized) { traits.insert(.italic) }
        if traits != font.fontDescriptor.symbolicTraits {
            font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) ?? font
        }
        fonts[key] = font
        return font
    }
}
