import AppKit
import SwiftUI

/// A committed version of the selected file, a commit's changes or the local changes, with a bar
/// that says which and a way back to the working copy.
struct RevisionView: View {
    let revision: RevisionState
    @Bindable var model: BrowserModel
    var focusedPane: FocusState<Pane?>.Binding

    var body: some View {
        VStack(spacing: 0) {
            RevisionBar(request: revision.request, model: model)
            switch revision.content {
            case nil:
                DelayedProgressView()
            case .file(let content)?:
                PreviewContentView(content: content, model: model, focusedPane: focusedPane)
            case .diff(let diff)?:
                if diff.isEmpty {
                    ContentUnavailableView("No Changes", systemImage: "equal",
                                           description: Text(revision.request.isLocalChanges
                                                             ? "The file matches the last commit."
                                                             : "This commit didn’t change the file’s contents."))
                        .focusable()
                        .focusEffectDisabled()
                        .focused(focusedPane, equals: .preview)
                } else {
                    DiffView(diff: diff, model: model)
                }
            case .unavailable(let message)?:
                ContentUnavailableView("Can’t Show This Version", systemImage: "exclamationmark.triangle", description: Text(message))
                    .focusable()
                    .focusEffectDisabled()
                    .focused(focusedPane, equals: .preview)
            }
        }
    }
}

private struct RevisionBar: View {
    let request: GitRevisionRequest
    let model: BrowserModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: request.isLocalChanges ? "pencil" : "clock.arrow.circlepath")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                if let commit = request.commit {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(commit.displaySubject)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text("\(commit.shortHash) · \(commit.author) · \(commit.date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .textSelection(.enabled)
                    }
                    .help(commit.hash)
                    .accessibilityElement(children: .combine)
                } else {
                    Text("Local Changes").font(.headline)
                    Text("compared with the last commit").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 12)
                if request.commit != nil {
                    Picker("Show", selection: Binding(get: { request.kind }, set: { model.setRevisionKind($0) })) {
                        Text("Changes").tag(GitRevisionRequest.Kind.changes)
                        Text("File").tag(GitRevisionRequest.Kind.file)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help("Show what this commit changed, or the whole file as it was")
                }
                Button {
                    model.showWorkingCopy()
                } label: {
                    Label("Working Copy", systemImage: "arrow.uturn.backward")
                }
                .keyboardShortcut(.cancelAction)
                .help("Back to the working copy (Esc)")
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            Divider()
        }
        .background(.bar)
    }
}

/// A unified diff in a read-only text view, each added, removed and hunk line tinted across the
/// whole width.
struct DiffView: NSViewRepresentable {
    let diff: DiffPreview
    let model: BrowserModel

    final class Coordinator {
        var shownID: UUID?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        let textView = DiffTextView(usingTextLayoutManager: false)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.usesFontPanel = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.setAccessibilityLabel(String(localized: "Changes"))
        scrollView.documentView = textView
        model.previewFocusView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? DiffTextView else { return }
        model.previewFocusView = textView
        guard context.coordinator.shownID != diff.id else { return }
        context.coordinator.shownID = diff.id
        textView.show(diff)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scroll(.zero)
    }
}

final class DiffTextView: NSTextView {
    private var lines: [DiffPreview.Line] = []

    private static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private static let boldFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)

    func show(_ diff: DiffPreview) {
        lines = diff.lines
        let storage = textStorage ?? NSTextStorage()
        storage.beginEditing()
        storage.setAttributedString(NSAttributedString(string: diff.text, attributes: [
            .font: Self.font, .foregroundColor: NSColor.textColor,
        ]))
        for line in diff.lines where line.range.length > 0 {
            switch line.kind {
            case .header:
                storage.addAttributes([.font: Self.boldFont, .foregroundColor: NSColor.secondaryLabelColor], range: line.range)
            case .hunk, .note:
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: line.range)
            case .added, .removed, .context:
                break
            }
        }
        storage.endEditing()
        needsDisplay = true
    }

    private static func tint(for kind: DiffLineKind) -> NSColor? {
        switch kind {
        case .added: NSColor.systemGreen.withAlphaComponent(0.16)
        case .removed: NSColor.systemRed.withAlphaComponent(0.16)
        case .hunk: NSColor.systemBlue.withAlphaComponent(0.08)
        case .header, .context, .note: nil
        }
    }

    /// Tints whole line fragments for the visible lines only.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layoutManager, let textContainer, !lines.isEmpty else { return }
        let origin = textContainerOrigin
        let visible = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: textContainer)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var low = 0, high = lines.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lines[mid].range.location <= characters.location { low = mid } else { high = mid - 1 }
        }
        var index = low
        while index < lines.count, lines[index].range.location <= NSMaxRange(characters) {
            let line = lines[index]
            index += 1
            guard let color = Self.tint(for: line.kind) else { continue }
            // Include the line's newline so empty lines are tinted too.
            let length = min(line.range.length + 1, (string as NSString).length - line.range.location)
            guard length > 0 else { continue }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: NSRange(location: line.range.location, length: length), actualCharacterRange: nil)
            var bounds = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            bounds.origin.y += origin.y
            bounds.origin.x = 0
            bounds.size.width = self.bounds.width
            color.setFill()
            bounds.intersection(rect).fill(using: .sourceOver)
        }
    }
}
