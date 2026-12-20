import AppKit
import SwiftUI

/// Native Markdown rendering: no web view, no scripts, no remote resources.
/// Local images load from disk (bounded); remote images are shown as blocked placeholders.
struct MarkdownView: View {
    let document: MarkdownDocument
    let model: BrowserModel

    var body: some View {
        let zoom = model.textZoom
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14 * zoom) {
                ForEach(Array(document.blocks.enumerated()), id: \.offset) { _, block in
                    MarkdownBlockView(block: block)
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: 860 * zoom, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity)
        }
        .environment(\.openURL, OpenURLAction { LinkPolicy.open($0, model: model) })
        .environment(\.textZoom, zoom)
    }
}

extension EnvironmentValues {
    /// The shared text zoom level, for views that size their own fonts.
    @Entry var textZoom: Double = 1
}

/// System text styles at the current zoom level, so 100% matches the unzoomed styles exactly.
enum ZoomedFont {
    static func size(_ style: NSFont.TextStyle, _ zoom: Double) -> CGFloat {
        NSFont.preferredFont(forTextStyle: style).pointSize * zoom
    }

    static func font(_ style: NSFont.TextStyle, _ zoom: Double, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size(style, zoom), weight: weight, design: design)
    }
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock
    @Environment(\.textZoom) private var zoom

    var body: some View {
        switch block {
        case .paragraph(let inline):
            InlineView(inline: inline, font: ZoomedFont.font(.body, zoom))
        case .heading(let level, let inline):
            VStack(alignment: .leading, spacing: 6) {
                InlineView(inline: inline, font: Self.headingFont(level, zoom: zoom))
                    .padding(.top, level <= 2 ? 8 : 4)
                    .accessibilityAddTraits(.isHeader)
                if level <= 2 { Divider() }
            }
        case .codeBlock(let language, let code):
            CodeBlockView(language: language, code: code)
        case .html(let html):
            CodeBlockView(language: "html", code: html)
        case .quote(let blocks):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.quaternary)
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                        MarkdownBlockView(block: block)
                    }
                }
                .foregroundStyle(.secondary)
            }
        case .list(let ordered, let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        ListMarker(ordered: ordered, item: item)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(item.blocks.enumerated()), id: \.offset) { _, block in
                                MarkdownBlockView(block: block)
                            }
                        }
                    }
                }
            }
            .padding(.leading, 4)
        case .table(let table):
            TableView(table: table)
        case .thematicBreak:
            Divider().padding(.vertical, 4)
        }
    }

    static func headingFont(_ level: Int, zoom: Double) -> Font {
        switch level {
        case 1: ZoomedFont.font(.largeTitle, zoom, weight: .bold)
        case 2: ZoomedFont.font(.title1, zoom, weight: .bold)
        case 3: ZoomedFont.font(.title2, zoom, weight: .semibold)
        case 4: ZoomedFont.font(.title3, zoom, weight: .semibold)
        default: ZoomedFont.font(.headline, zoom, weight: .bold)
        }
    }
}

private struct ListMarker: View {
    let ordered: Bool
    let item: MarkdownListItem
    @Environment(\.textZoom) private var zoom

    var body: some View {
        marker.font(ZoomedFont.font(.body, zoom))
    }

    @ViewBuilder private var marker: some View {
        if let checked = item.isChecked {
            Image(systemName: checked ? "checkmark.square" : "square")
                .foregroundStyle(.secondary)
                .accessibilityLabel(checked ? "Completed task" : "Incomplete task")
        } else if ordered {
            Text("\(item.ordinal).").monospacedDigit().foregroundStyle(.secondary)
        } else {
            Text("•").foregroundStyle(.secondary)
        }
    }
}

/// Text with inline formatting and links, then any images in the paragraph as blocks.
private struct InlineView: View {
    let inline: MarkdownInline
    let font: Font

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(inline.segments.enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .text(let text):
                    if !text.characters.allSatisfy(\.isWhitespace) {
                        Text(text)
                            .font(font)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                case .image(let url, let alt):
                    MarkdownImageView(url: url, alt: alt)
                }
            }
        }
    }
}

private struct CodeBlockView: View {
    let language: String?
    let code: String
    @Environment(\.textZoom) private var zoom

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let language {
                Text(language)
                    .font(ZoomedFont.font(.caption1, zoom))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
            }
            ScrollView(.horizontal) {
                Text(code)
                    .font(ZoomedFont.font(.callout, zoom, design: .monospaced))
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .quaternarySystemFill)))
    }
}

private struct TableView: View {
    let table: MarkdownTable
    @Environment(\.textZoom) private var zoom

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                if !table.header.isEmpty {
                    GridRow {
                        ForEach(Array(table.header.enumerated()), id: \.offset) { column, cell in
                            cellView(cell, column: column).fontWeight(.semibold)
                        }
                    }
                    .background(Color(nsColor: .quaternarySystemFill))
                    Divider()
                }
                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                            cellView(cell, column: column)
                        }
                    }
                    if index < table.rows.count - 1 { Divider() }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary))
        }
    }

    private func cellView(_ cell: AttributedString, column: Int) -> some View {
        let alignment = column < table.alignments.count ? table.alignments[column] : .leading
        return Text(cell)
            .font(ZoomedFont.font(.body, zoom))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
            .gridColumnAlignment(alignment.horizontal)
    }
}

private extension MarkdownTable.Alignment {
    var horizontal: HorizontalAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var frameAlignment: Alignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

/// Loads a local image referenced by the document. Remote images are never fetched.
private struct MarkdownImageView: View {
    let url: URL?
    let alt: String
    @Environment(\.textZoom) private var zoom

    @State private var phase: Phase = .loading

    enum Phase {
        case loading
        case loaded(NSImage)
        case blocked
        case failed
    }

    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView().controlSize(.small).frame(height: 24)
            case .loaded(let image):
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: image.size.width * zoom)
                    .accessibilityLabel(alt.isEmpty ? String(localized: "Image") : alt)
            case .blocked:
                placeholder(symbol: "network.slash", text: String(localized: "Remote image not loaded"))
            case .failed:
                placeholder(symbol: "photo", text: String(localized: "Image not available"))
            }
        }
        .task(id: url) { await load() }
    }

    private func placeholder(symbol: String, text: String) -> some View {
        Label(alt.isEmpty ? text : "\(text): \(alt)", systemImage: symbol)
            .font(ZoomedFont.font(.callout, zoom))
            .foregroundStyle(.secondary)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
    }

    private func load() async {
        guard let url else { phase = .failed; return }
        guard url.isFileURL else { phase = .blocked; return }
        let result = await Task.detached(priority: .utility) { () -> DecodedImage? in
            guard let read = try? SafeFileReader.read(url, limit: 25 * 1024 * 1024), !read.isTruncated else { return nil }
            return try? ImageDecoder.decode(read.data, maxPixelSize: 2048, maxSourcePixels: 100_000_000)
        }.value
        guard !Task.isCancelled else { return }
        if let result {
            phase = .loaded(NSImage(cgImage: result.cgImage, size: NSSize(width: result.pixelWidth, height: result.pixelHeight)))
        } else {
            phase = .failed
        }
    }
}
