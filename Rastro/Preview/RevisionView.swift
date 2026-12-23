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
            RevisionBar(request: revision.request, showsZoom: revision.isShowingDiff, model: model)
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
    let showsZoom: Bool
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
                        // Opened from a folder's commits, the file may not be selected anywhere else.
                        Text("\(model.commitFile.map { $0.lastPathComponent + " · " } ?? "")\(commit.shortHash) · \(commit.author) · \(commit.date.formatted(date: .abbreviated, time: .shortened))")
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
                if showsZoom {
                    TextZoomButtons(model: model)
                }
                if request.commit != nil {
                    Picker("Show", selection: Binding(get: { request.kind }, set: { model.setRevisionKind($0) })) {
                        Text("Changes").tag(GitRevisionRequest.Kind.changes)
                        Text("File").tag(GitRevisionRequest.Kind.file)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .help("Show only what this commit changed, or the whole file with its changes marked")
                }
                Button {
                    model.showWorkingCopy()
                } label: {
                    Label("Working Copy", systemImage: "arrow.uturn.backward")
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)
                .help("Back to the working copy (Esc)")
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            Divider()
        }
        .background(.bar)
    }
}

/// The changed lines in a read-only text view: line numbers and +/− markers in a gutter, each
/// added and removed line tinted across the whole width, and a separator where unchanged lines
/// are skipped. Only the file's own lines are text, so Copy never picks up the gutter.
struct DiffView: NSViewRepresentable {
    let diff: DiffPreview
    let model: BrowserModel

    final class Coordinator {
        var shownID: UUID?
        var shownZoom: Double?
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
        textView.textContainerInset = NSSize(width: 0, height: 8)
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
        let coordinator = context.coordinator
        if coordinator.shownID != diff.id {
            coordinator.shownID = diff.id
            coordinator.shownZoom = model.textZoom
            textView.show(diff, zoom: model.textZoom)
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.scroll(.zero)
            // In a whole file the first change can be far down. Wait for the view to have its size.
            if diff.isWholeFile {
                DispatchQueue.main.async { [weak textView] in textView?.scrollToFirstChange() }
            }
        } else if coordinator.shownZoom != model.textZoom {
            coordinator.shownZoom = model.textZoom
            textView.keepingTopLine { textView.show(diff, zoom: model.textZoom) }
        }
    }
}

final class DiffTextView: NSTextView, @preconcurrency NSAccessibilityCustomRotorItemSearchDelegate {
    private var rows: [DiffPreview.Row] = []
    private var metrics = Metrics(zoom: 1, largestLineNumber: 1)
    private lazy var changedLinesRotor = NSAccessibilityCustomRotor(
        label: String(localized: "Changed lines"), itemSearchDelegate: self
    )

    /// Sizes for one zoom level: the gutter holds two number columns and a marker column.
    private struct Metrics {
        let font: NSFont
        let noteFont: NSFont
        let numberFont: NSFont
        let numberWidth: CGFloat
        let markerWidth: CGFloat
        let padding: CGFloat

        init(zoom: Double, largestLineNumber: Int) {
            let zoom = CGFloat(zoom)
            font = NSFont.monospacedSystemFont(ofSize: 12 * zoom, weight: .regular)
            noteFont = NSFont.systemFont(ofSize: 11 * zoom)
            numberFont = NSFont.monospacedDigitSystemFont(ofSize: 10 * zoom, weight: .regular)
            padding = ceil(8 * zoom)
            // A change with no line numbers (a rename, a binary file) needs no gutter.
            guard largestLineNumber > 0 else {
                numberWidth = 0
                markerWidth = 0
                return
            }
            let digits = String(repeating: "0", count: max(2, String(largestLineNumber).count)) as NSString
            numberWidth = ceil(digits.size(withAttributes: [.font: numberFont]).width) + 12 * zoom
            markerWidth = ceil(14 * zoom)
        }

        var hasGutter: Bool { numberWidth > 0 }

        var gutterWidth: CGFloat { numberWidth * 2 + markerWidth }
        var textIndent: CGFloat { hasGutter ? gutterWidth + padding : padding * 2 }
    }

    func show(_ diff: DiffPreview, zoom: Double) {
        rows = diff.rows
        let hasChangedLines = rows.contains { $0.kind == .added || $0.kind == .removed }
        setAccessibilityCustomRotors(hasChangedLines ? [changedLinesRotor] : [])
        setAccessibilityLabel(diff.isWholeFile ? String(localized: "File with changes") : String(localized: "Changes"))
        setAccessibilityHelp(hasChangedLines ? String(localized: "Use the Changed lines rotor to read additions and removals with their line numbers.") : nil)
        metrics = Metrics(zoom: zoom, largestLineNumber: diff.largestLineNumber)
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = metrics.textIndent
        paragraph.headIndent = metrics.textIndent
        let gapParagraph = paragraph.mutableCopy() as! NSMutableParagraphStyle
        gapParagraph.paragraphSpacingBefore = ceil(4 * zoom)
        gapParagraph.paragraphSpacing = ceil(4 * zoom)

        let storage = textStorage ?? NSTextStorage()
        let length = (diff.text as NSString).length
        storage.beginEditing()
        storage.setAttributedString(NSAttributedString(string: diff.text, attributes: [
            .font: metrics.font, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph,
        ]))
        SyntaxTheme.applyColors(diff.syntax, to: storage)
        for row in diff.rows {
            switch row.kind {
            case .note:
                storage.addAttributes([.font: metrics.noteFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: gapParagraph],
                                      range: Self.paragraphRange(of: row, length: length))
            case .gap:
                storage.addAttribute(.paragraphStyle, value: gapParagraph, range: Self.paragraphRange(of: row, length: length))
            case .added, .removed, .context:
                break
            }
        }
        storage.endEditing()
        needsDisplay = true
    }

    /// Puts the first changed line a quarter of the way down, unless it already shows.
    func scrollToFirstChange() {
        guard let layoutManager, let textContainer, let scrollView = enclosingScrollView,
              let row = rows.first(where: { $0.kind == .added || $0.kind == .removed }),
              let line = rowBounds(row, length: (string as NSString).length, layoutManager: layoutManager, textContainer: textContainer)
        else { return }
        let height = scrollView.contentView.bounds.height
        let top = line.minY + textContainerOrigin.y
        guard top + line.height > height else { return }
        scroll(NSPoint(x: 0, y: max(0, top - height / 4)))
    }

    func rotor(_ rotor: NSAccessibilityCustomRotor, resultFor searchParameters: NSAccessibilityCustomRotor.SearchParameters)
        -> NSAccessibilityCustomRotor.ItemResult? {
        guard !rows.isEmpty else { return nil }
        let forward = searchParameters.searchDirection == .next
        let current = searchParameters.currentItem?.targetRange.location ?? NSNotFound
        var index = forward ? rows.startIndex : rows.index(before: rows.endIndex)
        if current != NSNotFound {
            index = rowIndex(at: current)
            if !forward || rows[index].range.location <= current { index += forward ? 1 : -1 }
        }
        let contents = string as NSString
        let filter = searchParameters.filterString
        while rows.indices.contains(index) {
            let row = rows[index]
            index += forward ? 1 : -1
            let position: String
            switch row.kind {
            case .added:
                guard let line = row.newLine else { continue }
                position = String(localized: "Added, new line \(line)")
            case .removed:
                guard let line = row.oldLine else { continue }
                position = String(localized: "Removed, old line \(line)")
            default:
                continue
            }
            let text = contents.substring(with: row.range)
            let label = text.isEmpty ? String(localized: "\(position), blank") : "\(position): \(text)"
            guard filter.isEmpty || label.localizedStandardContains(filter) else { continue }
            let result = NSAccessibilityCustomRotor.ItemResult(targetElement: self)
            result.customLabel = label
            result.targetRange = row.range.length == 0 ? Self.paragraphRange(of: row, length: contents.length) : row.range
            return result
        }
        return nil
    }

    /// The row's text plus its newline, so paragraph attributes reach empty rows too.
    private static func paragraphRange(of row: DiffPreview.Row, length: Int) -> NSRange {
        NSRange(location: row.range.location, length: min(row.range.length + 1, length - row.range.location))
    }

    /// Draws tints, gap separators and the gutter for the visible rows only.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layoutManager, let textContainer, !rows.isEmpty else { return }
        let origin = textContainerOrigin
        let length = (string as NSString).length
        let visible = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: textContainer)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)

        if metrics.hasGutter {
            NSColor.separatorColor.setFill()
            NSRect(x: metrics.gutterWidth, y: rect.minY, width: 1, height: rect.height).fill()
        }

        var index = rowIndex(at: characters.location)
        while index < rows.count, rows[index].range.location <= NSMaxRange(characters) {
            let row = rows[index]
            index += 1
            guard var bounds = rowBounds(row, length: length, layoutManager: layoutManager, textContainer: textContainer) else { continue }
            bounds.origin.y += origin.y
            bounds.origin.x = 0
            bounds.size.width = self.bounds.width
            guard bounds.intersects(rect) else { continue }
            drawRow(row, in: bounds, firstLineHeight: firstLineHeight(of: row, length: length, layoutManager: layoutManager), clip: rect)
        }
    }

    private func rowIndex(at location: Int) -> Int {
        var low = 0, high = rows.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if rows[mid].range.location <= location { low = mid } else { high = mid - 1 }
        }
        return low
    }

    private func rowBounds(_ row: DiffPreview.Row, length: Int, layoutManager: NSLayoutManager, textContainer: NSTextContainer) -> NSRect? {
        if row.range.location >= length {
            let extra = layoutManager.extraLineFragmentRect
            return extra.isEmpty ? nil : extra
        }
        let characters = Self.paragraphRange(of: row, length: length)
        let glyphs = layoutManager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        var bounds = NSRect.null
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, _, _ in
            bounds = bounds.union(fragment)
        }
        return bounds.isNull ? nil : bounds
    }

    /// Height of the row's first line fragment without paragraph spacing, to centre numbers on it.
    private func firstLineHeight(of row: DiffPreview.Row, length: Int, layoutManager: NSLayoutManager) -> CGFloat {
        guard row.range.location < length else { return layoutManager.extraLineFragmentUsedRect.height }
        return layoutManager.lineFragmentUsedRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: row.range.location), effectiveRange: nil).height
    }

    private func drawRow(_ row: DiffPreview.Row, in bounds: NSRect, firstLineHeight: CGFloat, clip: NSRect) {
        switch row.kind {
        case .added, .removed:
            let base: NSColor = row.kind == .added ? .systemGreen : .systemRed
            base.withAlphaComponent(0.14).setFill()
            bounds.intersection(clip).fill(using: .sourceOver)
            base.withAlphaComponent(0.12).setFill()
            NSRect(x: 0, y: bounds.minY, width: metrics.gutterWidth, height: bounds.height).intersection(clip).fill(using: .sourceOver)
        case .gap:
            NSColor.systemBlue.withAlphaComponent(0.06).setFill()
            bounds.intersection(clip).fill(using: .sourceOver)
        case .context, .note:
            break
        }

        let numberAttributes: [NSAttributedString.Key: Any] = [.font: metrics.numberFont, .foregroundColor: NSColor.secondaryLabelColor]
        let top = bounds.minY
        func draw(_ label: String, attributes: [NSAttributedString.Key: Any], right: CGFloat) {
            let text = label as NSString
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: right - size.width, y: top + (firstLineHeight - size.height) / 2), withAttributes: attributes)
        }
        let inset = 6 * (metrics.numberFont.pointSize / 10)
        if let old = row.oldLine { draw(String(old), attributes: numberAttributes, right: metrics.numberWidth - inset) }
        if let new = row.newLine { draw(String(new), attributes: numberAttributes, right: metrics.numberWidth * 2 - inset) }
        if metrics.hasGutter, row.kind == .added || row.kind == .removed {
            let color: NSColor = row.kind == .added ? .systemGreen : .systemRed
            let marker: [NSAttributedString.Key: Any] = [.font: metrics.font, .foregroundColor: color]
            let symbol = row.kind == .added ? "+" : "−"
            let width = (symbol as NSString).size(withAttributes: marker).width
            draw(symbol, attributes: marker, right: metrics.numberWidth * 2 + (metrics.markerWidth + width) / 2)
        }
        if row.kind == .gap {
            let label = switch row.skipped {
            case 1?: String(localized: "1 unchanged line")
            case let count?: String(localized: "\(count.formatted()) unchanged lines")
            case nil: String(localized: "Unchanged lines")
            }
            let attributes: [NSAttributedString.Key: Any] = [.font: metrics.noteFont, .foregroundColor: NSColor.secondaryLabelColor]
            let size = (label as NSString).size(withAttributes: attributes)
            let x = metrics.textIndent
            (label as NSString).draw(at: NSPoint(x: x, y: bounds.midY - size.height / 2), withAttributes: attributes)
            let dash = NSBezierPath()
            dash.move(to: NSPoint(x: x + size.width + metrics.padding, y: bounds.midY.rounded() + 0.5))
            dash.line(to: NSPoint(x: bounds.maxX - metrics.padding, y: bounds.midY.rounded() + 0.5))
            dash.setLineDash([3, 3], count: 2, phase: 0)
            dash.lineWidth = 1
            NSColor.separatorColor.setStroke()
            dash.stroke()
        }
    }
}
