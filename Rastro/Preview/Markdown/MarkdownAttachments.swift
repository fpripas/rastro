import AppKit

/// An attachment cell that sizes itself to the line it sits on. Images, math and diagrams load
/// after the text is shown; when one does, the text view relays out its character.
@MainActor
class MarkdownAttachmentCell: NSTextAttachmentCell {
    /// Where the attachment character is in the rendered text, for relayout and accessibility.
    var characterIndex = 0
    /// Set by the text view: called when the cell's size changes after loading.
    var onChange: ((MarkdownAttachmentCell) -> Void)?
    let zoom: Double

    init(zoom: Double) {
        self.zoom = zoom
        super.init(textCell: "")
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Size for a line of the given width, and how far below the baseline the cell reaches.
    func layout(lineWidth: CGFloat) -> (size: NSSize, descent: CGFloat) { (NSSize(width: 1, height: 1), 0) }

    func drawContent(in rect: NSRect) {}

    var accessibilityText: String { "" }

    /// Whether the cell scales down to fit a narrow line (images and drawings) rather than
    /// overhanging it (small symbols).
    var shrinksToFit: Bool { true }

    override nonisolated func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
                                        glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let available = max(1, lineFrag.width - textContainer.lineFragmentPadding * 2 - 2)
        return MainActor.assumeIsolated {
            let (size, descent) = layout(lineWidth: available)
            return NSRect(x: 0, y: -descent, width: shrinksToFit ? min(size.width, available) : size.width, height: size.height)
        }
    }

    override nonisolated var cellSize: NSSize { MainActor.assumeIsolated { layout(lineWidth: 10_000).size } }

    override nonisolated func cellBaselineOffset() -> NSPoint {
        MainActor.assumeIsolated { NSPoint(x: 0, y: -layout(lineWidth: 10_000).descent) }
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        drawIfVisible(cellFrame)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int) {
        drawIfVisible(cellFrame)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int,
                       layoutManager: NSLayoutManager) {
        drawIfVisible(cellFrame)
    }

    /// A line narrower than the cell can leave it an empty frame, which AppKit can't draw into.
    private func drawIfVisible(_ frame: NSRect) {
        guard frame.size.width >= 1, frame.size.height >= 1, frame.size.width.isFinite, frame.size.height.isFinite else { return }
        drawContent(in: frame)
    }

    /// Clicks go to the text view, which follows the attachment's link if it has one.
    override func wantsToTrackMouse() -> Bool { false }

    override func wantsToTrackMouse(for theEvent: NSEvent, in cellFrame: NSRect, of controlView: NSView?,
                                    atCharacterIndex charIndex: Int) -> Bool { false }

    func changed() { onChange?(self) }

    override func accessibilityLabel() -> String? { accessibilityText }

    /// Text drawn inside a cell (placeholders and fallbacks).
    static func attributes(size: CGFloat, color: NSColor, monospaced: Bool = false) -> [NSAttributedString.Key: Any] {
        [.font: monospaced ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : NSFont.systemFont(ofSize: size),
         .foregroundColor: color]
    }
}

/// A small SF Symbol in the text: task checkboxes and the arrow after external links.
final class MarkdownSymbolCell: MarkdownAttachmentCell {
    let symbol: String
    let pointSize: CGFloat
    let color: NSColor
    let label: String

    init(symbol: String, pointSize: CGFloat, color: NSColor, label: String, zoom: Double) {
        self.symbol = symbol
        self.pointSize = pointSize
        self.color = color
        self.label = label
        super.init(zoom: zoom)
    }

    private var symbolImage: NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
            .applying(NSImage.SymbolConfiguration(hierarchicalColor: color))
        return NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(configuration)
    }

    override func layout(lineWidth: CGFloat) -> (size: NSSize, descent: CGFloat) {
        let size = symbolImage?.size ?? NSSize(width: pointSize, height: pointSize)
        return (NSSize(width: size.width + 2, height: size.height), size.height * 0.15)
    }

    override func drawContent(in rect: NSRect) {
        // `size.width`, not `width`: CGRect's `width` is always positive.
        let target = NSRect(x: rect.minX + 1, y: rect.minY, width: rect.size.width - 2, height: rect.size.height)
        guard let symbolImage, target.size.width > 0 else { return }
        symbolImage.draw(in: target)
    }

    override var accessibilityText: String { label }

    override var shrinksToFit: Bool { false }
}

/// A horizontal rule across the whole line.
final class MarkdownRuleCell: MarkdownAttachmentCell {
    override func layout(lineWidth: CGFloat) -> (size: NSSize, descent: CGFloat) {
        (NSSize(width: lineWidth, height: 12 * zoom), 0)
    }

    override func drawContent(in rect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: rect.minX, y: rect.midY.rounded(.down), width: rect.width, height: 1).fill()
    }

    override var accessibilityText: String { String(localized: "Horizontal rule") }
}

/// An image, scaled down to fit the line. Only local files are loaded; a remote image shows a
/// placeholder that names it.
final class MarkdownImageCell: MarkdownAttachmentCell {
    enum State { case loading, loaded(NSImage), blocked, failed }

    let reference: MarkdownImage
    var loadState: State = .loading {
        didSet { changed() }
    }

    init(reference: MarkdownImage, zoom: Double) {
        self.reference = reference
        super.init(zoom: zoom)
    }

    /// The size the document asks for, in points at 100%.
    private func naturalSize(of image: NSImage) -> NSSize {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return NSSize(width: 1, height: 1) }
        switch (reference.width, reference.height) {
        case let (width?, height?): return NSSize(width: width, height: height)
        case let (width?, nil): return NSSize(width: width, height: width * size.height / size.width)
        case let (nil, height?): return NSSize(width: height * size.width / size.height, height: height)
        case (nil, nil): return size
        }
    }

    private var isBlocked: Bool { if case .blocked = loadState { true } else { false } }

    private var placeholderText: NSAttributedString {
        let base = isBlocked ? String(localized: "Remote image not loaded") : String(localized: "Image not available")
        let text = reference.alt.isEmpty ? base : "\(base): \(reference.alt)"
        return NSAttributedString(string: text, attributes: Self.attributes(size: 11 * zoom, color: .secondaryLabelColor))
    }

    override func layout(lineWidth: CGFloat) -> (size: NSSize, descent: CGFloat) {
        switch loadState {
        case .loading:
            let width = reference.width.map { $0 * zoom } ?? 1
            let height = reference.height.map { $0 * zoom } ?? 1
            return (NSSize(width: min(width, lineWidth), height: height), 0)
        case .loaded(let image):
            var size = naturalSize(of: image)
            size = NSSize(width: size.width * zoom, height: size.height * zoom)
            if size.width > lineWidth {
                size = NSSize(width: lineWidth, height: size.height * lineWidth / size.width)
            }
            return (NSSize(width: max(1, size.width.rounded()), height: max(1, size.height.rounded())), 0)
        case .blocked, .failed:
            let text = placeholderText.size()
            return (NSSize(width: text.width + 30 * zoom, height: text.height + 10 * zoom), 4 * zoom)
        }
    }

    override func drawContent(in rect: NSRect) {
        switch loadState {
        case .loading:
            break
        case .loaded(let image):
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                       hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
        case .blocked, .failed:
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
            NSColor.separatorColor.setStroke()
            path.stroke()
            let symbolSize = 11 * zoom
            if let symbol = NSImage(systemSymbolName: isBlocked ? "network.slash" : "photo", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: symbolSize, weight: .regular).applying(.init(hierarchicalColor: .secondaryLabelColor))) {
                symbol.draw(in: NSRect(x: rect.minX + 6 * zoom, y: rect.midY - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
            }
            let text = placeholderText
            text.draw(at: NSPoint(x: rect.minX + 24 * zoom, y: rect.midY - text.size().height / 2))
        }
    }

    override var accessibilityText: String {
        reference.alt.isEmpty ? String(localized: "Image") : reference.alt
    }
}

/// Math or a Mermaid diagram, drawn by the hidden web renderer. Until the picture arrives (or if
/// it can't be drawn) the cell shows the source text.
final class MarkdownWebCell: MarkdownAttachmentCell {
    private struct Drawing {
        let result: WebRenderResult
        let image: NSImage?
    }

    let kind: WebRenderRequest.Kind
    let source: String
    private var drawings: [Bool: Drawing] = [:]
    private(set) var failure: String?
    /// Whether the text view is currently dark; picks which drawing to show.
    var isDark = false

    init(kind: WebRenderRequest.Kind, source: String, zoom: Double) {
        self.kind = kind
        self.source = source
        super.init(zoom: zoom)
    }

    func request(dark: Bool) -> WebRenderRequest { WebRenderRequest(kind: kind, source: source, dark: dark) }

    /// Whether this appearance's drawing still needs to be asked for.
    func needsDrawing(dark: Bool) -> Bool { drawings[dark] == nil && failure == nil }

    func apply(_ outcome: Result<WebRenderResult, WebRenderError>, dark: Bool) {
        switch outcome {
        case .success(let result):
            drawings[dark] = Drawing(result: result, image: NSImage(data: result.pdf))
            failure = nil
        case .failure(let error):
            guard drawings.isEmpty else { return }
            failure = error.message
        }
        changed()
    }

    private var current: WebRenderResult? { (drawings[isDark] ?? drawings[!isDark])?.result }
    private var currentImage: NSImage? { (drawings[isDark] ?? drawings[!isDark])?.image }

    private var isBlock: Bool {
        if case .math(display: false) = kind { return false }
        return true
    }

    private var fallbackText: NSAttributedString {
        let text = NSMutableAttributedString(string: source, attributes: Self.attributes(size: 12 * zoom, color: .secondaryLabelColor, monospaced: true))
        if let failure, isBlock {
            text.append(NSAttributedString(string: "\n" + failure, attributes: Self.attributes(size: 11 * zoom, color: .systemRed)))
        }
        return text
    }

    override func layout(lineWidth: CGFloat) -> (size: NSSize, descent: CGFloat) {
        if let result = current {
            var size = NSSize(width: result.size.width * zoom, height: result.size.height * zoom)
            var descent = (result.size.height - result.baseline) * zoom
            if size.width > lineWidth {
                let scale = lineWidth / size.width
                size = NSSize(width: lineWidth, height: size.height * scale)
                descent *= scale
            }
            return (size, isBlock ? 0 : descent)
        }
        let bounds = fallbackText.boundingRect(with: NSSize(width: max(40, lineWidth - 16 * zoom), height: .greatestFiniteMagnitude),
                                               options: [.usesLineFragmentOrigin])
        if isBlock {
            return (NSSize(width: min(lineWidth, bounds.width + 16 * zoom), height: bounds.height + 12 * zoom), 0)
        }
        let font = NSFont.monospacedSystemFont(ofSize: 12 * zoom, weight: .regular)
        return (NSSize(width: bounds.width, height: bounds.height), -font.descender)
    }

    override func drawContent(in rect: NSRect) {
        if current != nil, let image = currentImage {
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return
        }
        if isBlock {
            NSColor.quaternarySystemFill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            fallbackText.draw(with: rect.insetBy(dx: 8 * zoom, dy: 6 * zoom), options: [.usesLineFragmentOrigin])
        } else {
            fallbackText.draw(with: rect, options: [.usesLineFragmentOrigin])
        }
    }

    override var accessibilityText: String {
        switch kind {
        case .diagram: String(localized: "Diagram: \(source)")
        case .math: String(localized: "Math: \(source)")
        }
    }
}
