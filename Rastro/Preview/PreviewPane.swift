import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PreviewPane: View {
    @Bindable var model: BrowserModel
    var focusedPane: FocusState<Pane?>.Binding

    var body: some View {
        Group {
            // A revision doesn't wait for the working copy, which may be large or gone.
            if let revision = model.revision {
                RevisionView(revision: revision, model: model, focusedPane: focusedPane)
            } else {
                switch model.preview {
                case .empty:
                    if model.scope != .pinned {
                        ContentUnavailableView("Choose a Location", systemImage: "folder",
                                               description: Text("Select a location to see its contents. Press Return to open it."))
                    } else if model.pins.folders.isEmpty {
                        ContentUnavailableView("No Pinned Folders", systemImage: "pin",
                                               description: Text("Point at a folder in the list and click its pin to keep it here."))
                    } else {
                        ContentUnavailableView("Choose a Pinned Folder", systemImage: "pin",
                                               description: Text("Select a folder to see its details. Press Return to open it."))
                    }
                case .loading:
                    DelayedProgressView()
                case .loaded(let content):
                    PreviewContentView(content: content, model: model, focusedPane: focusedPane)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .environment(model)
    }
}

struct PreviewContentView: View {
    let content: PreviewContent
    @Bindable var model: BrowserModel
    var focusedPane: FocusState<Pane?>.Binding

    /// A file with a commit's changes marked opens as its source, where they show; its choice of
    /// view is kept apart from the one for working copies.
    private func markdownMode(for text: TextPreview) -> Binding<MarkdownMode> {
        text.changes == nil ? $model.markdownMode : $model.revisionMarkdownMode
    }

    private func structuredMode(for text: TextPreview) -> Binding<StructuredMode> {
        text.changes == nil ? $model.structuredMode : $model.revisionStructuredMode
    }

    @ViewBuilder private func source(_ text: TextPreview) -> some View {
        if let changes = text.changes {
            DiffView(diff: changes, model: model)
        } else {
            TextPreviewView(preview: text, model: model)
        }
    }

    var body: some View {
        switch content {
        case .directory(let summary):
            TrailHeaderIfNeeded(url: summary.url, model: model) {
                DirectorySummaryView(summary: summary, isScope: summary.url.pathKey == model.scope.folderURL?.pathKey)
                    .focusable()
                    .focusEffectDisabled()
                    .focused(focusedPane, equals: .preview)
            }
        case .markdown(let markdown):
            VStack(spacing: 0) {
                PreviewHeader(url: markdown.source.url) {
                    if markdown.document == nil {
                        TruncationLabel(text: markdown.source, note: String(localized: "Too large to render"))
                    } else {
                        Picker("View", selection: markdownMode(for: markdown.source)) {
                            Text("Rendered").tag(MarkdownMode.rendered)
                            Text("Source").tag(MarkdownMode.source)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()
                        .help("Show rendered Markdown or its source")
                    }
                    TextZoomButtons(model: model)
                }
                if let document = markdown.document, markdownMode(for: markdown.source).wrappedValue == .rendered {
                    MarkdownView(document: document, url: markdown.source.url, model: model)
                } else {
                    source(markdown.source)
                }
            }
        case .text(let text):
            VStack(spacing: 0) {
                PreviewHeader(url: text.url) {
                    StructureLabel(text: text)
                    if text.structure?.isViewable == true {
                        Picker("View", selection: structuredMode(for: text)) {
                            Text(text.structure?.viewName ?? "").tag(StructuredMode.structured)
                            Text("Source").tag(StructuredMode.source)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .fixedSize()
                        .help("Show the file as an outline or table, or as text")
                    }
                    TextZoomButtons(model: model)
                }
                switch structuredMode(for: text).wrappedValue == .structured ? text.structure : nil {
                case .json(let root)?:
                    JSONOutlineView(id: text.id, root: root, zoom: model.textZoom, text: text.text,
                                    registerFocusView: { model.previewFocusView = $0 })
                case .table(let table)?:
                    CSVTableView(id: text.id, table: table, zoom: model.textZoom,
                                 registerFocusView: { model.previewFocusView = $0 })
                default:
                    source(text)
                }
            }
        case .image(let image):
            ImagePreviewView(preview: image, model: model)
        case .pdf(let pdf):
            PDFPreviewView(preview: pdf, model: model)
        case .unavailable(let unavailable):
            TrailHeaderIfNeeded(url: content.url, model: model) {
                UnavailablePreviewView(preview: unavailable)
                    .focusable()
                    .focusEffectDisabled()
                    .focused(focusedPane, equals: .preview)
            }
        }
    }
}

/// File name on the left, context-specific details and controls on the right. Below it, the
/// document trail while one is shown, and any problem with the last link followed.
struct PreviewHeader<Trailing: View>: View {
    let url: URL
    @ViewBuilder var trailing: Trailing
    @Environment(BrowserModel.self) private var model: BrowserModel?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(url.lastPathComponent)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(PathFormatting.absolutePath(of: url))
                Spacer(minLength: 12)
                trailing
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            Divider()
            if let model {
                DocumentTrailBar(model: model)
                LinkMessageBar(model: model)
            }
        }
        .background(.bar)
    }
}

/// Puts a header over previews that have none, so the trail stays visible when a link leads to
/// a folder summary or a file that can't be previewed.
private struct TrailHeaderIfNeeded<Content: View>: View {
    let url: URL
    let model: BrowserModel
    @ViewBuilder var content: Content

    var body: some View {
        if model.trailItems.isEmpty {
            content
        } else {
            VStack(spacing: 0) {
                PreviewHeader(url: url) { EmptyView() }
                content.frame(maxHeight: .infinity)
            }
        }
    }
}

/// The documents opened by following links, oldest first. Earlier ones can be clicked to go back
/// to them; the last is the one shown.
struct DocumentTrailBar: View {
    let model: BrowserModel

    var body: some View {
        let items = model.trailItems
        if !items.isEmpty {
            let names = Self.names(for: items)
            HStack(spacing: 6) {
                Button { model.goBack() } label: {
                    Label("Back", systemImage: "chevron.backward")
                        .labelStyle(.iconOnly)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(String(localized: "Back to \(names[max(items.count - 2, 0)])"))
                .accessibilityLabel(Text("Back to \(names[max(items.count - 2, 0)])"))
                // Left-aligned while it fits; scrollable, showing the end, once it doesn't.
                ViewThatFits(in: .horizontal) {
                    crumbs(items, names: names)
                    ScrollView(.horizontal, showsIndicators: false) {
                        crumbs(items, names: names)
                    }
                    .defaultScrollAnchor(.trailing)
                }
                Spacer(minLength: 0)
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Document trail"))
            Divider()
        }
    }

    private func crumbs(_ items: [URL], names: [String]) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, url in
                if index > 0 {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                if index == items.count - 1 {
                    Text(names[index])
                        .fontWeight(.semibold)
                        .help(PathFormatting.absolutePath(of: url))
                        .accessibilityAddTraits(.isSelected)
                } else {
                    Button(names[index]) { model.goToTrailItem(index) }
                        .buttonStyle(.link)
                        .linkCursor()
                        .help(String(localized: "Go back to \(PathFormatting.absolutePath(of: url))"))
                }
            }
        }
        .lineLimit(1)
        .fixedSize()
    }

    /// File names, with the folder added where two documents share a name.
    static func names(for items: [URL]) -> [String] {
        let counts = Dictionary(grouping: items, by: \.lastPathComponent).mapValues(\.count)
        return items.map { url in
            guard counts[url.lastPathComponent, default: 0] > 1 else { return url.lastPathComponent }
            return url.deletingLastPathComponent().lastPathComponent + "/" + url.lastPathComponent
        }
    }
}

/// The pointing hand over a control that reads as a link.
private struct LinkCursor: ViewModifier {
    @State private var isPushed = false

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.pointerStyle(.link)
        } else {
            content
                .onHover { isInside in
                    if isInside, !isPushed {
                        NSCursor.pointingHand.push()
                        isPushed = true
                    } else if !isInside, isPushed {
                        NSCursor.pop()
                        isPushed = false
                    }
                }
                // A crumb clicked becomes the current one, which isn't a link.
                .onDisappear {
                    if isPushed { NSCursor.pop() }
                    isPushed = false
                }
        }
    }
}

extension View {
    func linkCursor() -> some View { modifier(LinkCursor()) }
}

/// A one-line problem with the last link followed, such as a missing file.
struct LinkMessageBar: View {
    let model: BrowserModel

    var body: some View {
        if let message = model.linkMessage {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .accessibilityHidden(true)
                Text(message)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                Button {
                    model.dismissLinkMessage()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Dismiss")
                .accessibilityLabel(Text("Dismiss"))
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .accessibilityElement(children: .combine)
            Divider()
        }
    }
}

private struct TruncationLabel: View {
    let text: TextPreview
    let note: String?

    var body: some View {
        let truncated = text.isTruncated
            ? String(localized: "Showing first \(ByteCountFormatter.string(fromByteCount: Int64(text.displayedBytes), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: text.totalBytes, countStyle: .file))")
            : nil
        Text([note, text.encodingName, String(AttributedString(localized: "^[\(text.lineCount) line](inflect: true)").characters), truncated].compactMap { $0 }.joined(separator: " · "))
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

/// Encoding, size and truncation for text; for a data file also what the structured view
/// leaves out, or why the file couldn't be read as JSON.
private struct StructureLabel: View {
    let text: TextPreview

    var body: some View {
        switch text.structure {
        case .invalidJSON(let error)?:
            Label(error.isLimit ? String(localized: "Too large for an outline")
                                : String(localized: "Not valid JSON at line \(error.line), column \(error.column)"),
                  systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(error.message)
        case .table(let table)? where table.isTruncated:
            TruncationLabel(text: text, note: String(localized: "Table cut short at \(table.rows.count.formatted()) rows"))
        case nil where text.isTruncated && PreviewLoader.isStructured(text.url):
            TruncationLabel(text: text, note: String(localized: "Too large for the structured view"))
        default:
            TruncationLabel(text: text, note: nil)
        }
    }
}

extension TextStructure {
    /// Whether there is an outline or table to switch to.
    var isViewable: Bool {
        switch self {
        case .json, .table: true
        case .invalidJSON: false
        }
    }

    var viewName: String {
        switch self {
        case .json: String(localized: "Outline")
        case .table, .invalidJSON: String(localized: "Table")
        }
    }
}

/// Shows a spinner only if loading takes long enough to notice.
struct DelayedProgressView: View {
    @State private var isVisible = false

    var body: some View {
        ZStack {
            if isVisible { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            try? await Task.sleep(for: .milliseconds(200))
            isVisible = true
        }
    }
}

struct DirectorySummaryView: View {
    let summary: DirectorySummary
    let isScope: Bool

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(summary.name)
            } icon: {
                Image(nsImage: NSWorkspace.shared.icon(for: summary.isPackage ? (UTType.package) : .folder))
                    .resizable()
                    .frame(width: 64, height: 64)
            }
        } description: {
            VStack(spacing: 4) {
                Text(summary.kind)
                if let modified = summary.modified {
                    Text("Modified \(modified.formatted(date: .abbreviated, time: .shortened))")
                }
                if summary.isPackage {
                    Text("Packages are shown as single items.")
                } else if !isScope {
                    Text("Press Return to open this folder.")
                }
            }
        }
    }
}

struct UnavailablePreviewView: View {
    let preview: UnavailablePreview

    var body: some View {
        ContentUnavailableView {
            Label(preview.title, systemImage: preview.symbolName)
        } description: {
            VStack(spacing: 6) {
                Text(preview.name).fontWeight(.medium)
                Text(preview.message)
                let details = [preview.kind, preview.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }].compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator: " · ")).foregroundStyle(.tertiary)
                }
            }
        }
    }
}
