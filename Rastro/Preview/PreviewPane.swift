import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PreviewPane: View {
    @Bindable var model: BrowserModel
    var focusedPane: FocusState<Pane?>.Binding

    var body: some View {
        Group {
            switch model.preview {
            case .empty:
                ContentUnavailableView("Choose a Location", systemImage: "folder",
                                       description: Text("Select a location to see its contents. Press Return to open it."))
            case .loading:
                DelayedProgressView()
            case .loaded(let content):
                if let revision = model.revision {
                    RevisionView(revision: revision, model: model, focusedPane: focusedPane)
                } else {
                    PreviewContentView(content: content, model: model, focusedPane: focusedPane)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }
}

struct PreviewContentView: View {
    let content: PreviewContent
    @Bindable var model: BrowserModel
    var focusedPane: FocusState<Pane?>.Binding

    var body: some View {
        switch content {
        case .directory(let summary):
            DirectorySummaryView(summary: summary, isScope: summary.url.pathKey == model.scope.folderURL?.pathKey)
                .focusable()
                .focusEffectDisabled()
                .focused(focusedPane, equals: .preview)
        case .markdown(let markdown):
            VStack(spacing: 0) {
                PreviewHeader(url: markdown.source.url) {
                    if markdown.document == nil {
                        TruncationLabel(text: markdown.source, note: String(localized: "Too large to render"))
                    } else {
                        Picker("View", selection: $model.markdownMode) {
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
                if let document = markdown.document, model.markdownMode == .rendered {
                    MarkdownView(document: document, model: model)
                        .focusable()
                        .focusEffectDisabled()
                        .focused(focusedPane, equals: .preview)
                } else {
                    TextPreviewView(preview: markdown.source, model: model)
                }
            }
        case .text(let text):
            VStack(spacing: 0) {
                PreviewHeader(url: text.url) {
                    TruncationLabel(text: text, note: nil)
                    TextZoomButtons(model: model)
                }
                TextPreviewView(preview: text, model: model)
            }
        case .image(let image):
            ImagePreviewView(preview: image, model: model)
        case .pdf(let pdf):
            PDFPreviewView(preview: pdf, model: model)
        case .unavailable(let unavailable):
            UnavailablePreviewView(preview: unavailable)
                .focusable()
                .focusEffectDisabled()
                .focused(focusedPane, equals: .preview)
        }
    }
}

/// File name on the left, context-specific details and controls on the right.
struct PreviewHeader<Trailing: View>: View {
    let url: URL
    @ViewBuilder var trailing: Trailing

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
        }
        .background(.bar)
    }
}

private struct TruncationLabel: View {
    let text: TextPreview
    let note: String?

    var body: some View {
        let lines = text.lineCount.formatted()
        let truncated = text.isTruncated
            ? String(localized: "Showing first \(ByteCountFormatter.string(fromByteCount: Int64(text.displayedBytes), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: text.totalBytes, countStyle: .file))")
            : nil
        Text([note, text.encodingName, String(localized: "\(lines) lines"), truncated].compactMap { $0 }.joined(separator: " · "))
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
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

/// Links in previews open only on an explicit click: web and mail links in the default app,
/// local files inside Rastro. Other schemes are ignored.
@MainActor
enum LinkPolicy {
    static func open(_ url: URL, model: BrowserModel) -> OpenURLAction.Result {
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto":
            NSWorkspace.shared.open(url)
            return .handled
        case "file":
            var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
            components?.fragment = nil
            if let local = components?.url { model.reveal(local) }
            return .handled
        default:
            return .discarded
        }
    }
}
