import AppKit
import SwiftUI

/// Read-only, selectable monospaced text with line numbers. TextKit 1 with non-contiguous layout
/// keeps large files responsive; scroll position is kept when the same file reloads.
struct TextPreviewView: NSViewRepresentable {
    let preview: TextPreview
    let model: BrowserModel

    final class Coordinator {
        var shownID: UUID?
        var shownURL: String?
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

        let textView = NSTextView(usingTextLayoutManager: false)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.usesFontPanel = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textColor = .textColor
        textView.font = Self.font
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.setAccessibilityLabel(String(localized: "File contents"))

        scrollView.documentView = textView
        let ruler = LineNumberRulerView(scrollView: scrollView, textView: textView)
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
        model.previewFocusView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        model.previewFocusView = textView
        guard context.coordinator.shownID != preview.id else { return }
        let sameFile = context.coordinator.shownURL == preview.url.pathKey
        let origin = scrollView.contentView.bounds.origin
        context.coordinator.shownID = preview.id
        context.coordinator.shownURL = preview.url.pathKey

        textView.string = preview.text
        textView.font = Self.font
        textView.textColor = .textColor
        (scrollView.verticalRulerView as? LineNumberRulerView)?.lineStarts = preview.lineStarts

        if sameFile {
            textView.scroll(origin)
        } else {
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.scroll(.zero)
        }
    }

    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
}

/// Draws line numbers for the visible part of the text only.
final class LineNumberRulerView: NSRulerView {
    var lineStarts: [Int] = [0] {
        didSet {
            let digits = String(max(lineStarts.count, 1)).count
            ruleThickness = max(32, CGFloat(digits) * 7 + 16)
            needsDisplay = true
        }
    }

    private let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)

    init(scrollView: NSScrollView, textView: NSTextView) {
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 32
        scrollView.contentView.postsBoundsChangedNotifications = true
        textView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(setNeedsRedraw), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(setNeedsRedraw), name: NSView.frameDidChangeNotification, object: textView)
        // Left as an ordinary accessibility element: marking it ignored makes NSScrollView
        // report no children at all, which hides the text from VoiceOver.
        setAccessibilityLabel(String(localized: "Line numbers"))
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func setNeedsRedraw() { needsDisplay = true }

    override var requiredThickness: CGFloat { ruleThickness }
    override var isFlipped: Bool { true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        guard let textView = clientView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let container = textView.textContainer,
              let scrollView
        else { return }

        let visible = scrollView.contentView.bounds
        let length = (textView.string as NSString).length
        let glyphRange = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        let containerOrigin = textView.textContainerOrigin
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]

        // First line that starts at or before the visible range.
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= charRange.location { low = mid } else { high = mid - 1 }
        }
        var line = low
        while line < lineStarts.count {
            let start = lineStarts[line]
            if start > NSMaxRange(charRange) { break }
            let fragment: NSRect
            if start >= length {
                fragment = layoutManager.extraLineFragmentRect
                if fragment.isEmpty, length > 0 { break }
            } else {
                fragment = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: start), effectiveRange: nil)
            }
            let label = String(line + 1) as NSString
            let size = label.size(withAttributes: attributes)
            // Convert from text coordinates so content insets and header bars are accounted for.
            let top = convert(NSPoint(x: 0, y: fragment.minY + containerOrigin.y), from: textView).y
            let y = top + (fragment.height - size.height) / 2
            label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: y), withAttributes: attributes)
            line += 1
        }
    }
}
