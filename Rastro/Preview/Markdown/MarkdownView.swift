import AppKit
import SwiftUI

/// Rendered Markdown in one read-only text view. Text wraps to the full width of the panel,
/// tables fit it, links show the pointing hand and act only when clicked. Local images load from
/// disk with the same limits as image previews; remote images are never fetched. Diagrams and math
/// are drawn by `WebRenderer` and shown as pictures.
struct MarkdownView: NSViewRepresentable {
    let document: MarkdownDocument
    let url: URL
    let model: BrowserModel

    final class Coordinator {
        var shownID: UUID?
        var shownURL: String?
        var shownZoom: Double?
        var handledAnchor: Int?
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
        let textView = MarkdownTextView()
        scrollView.documentView = textView
        model.previewFocusView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? MarkdownTextView else { return }
        model.previewFocusView = textView
        let documentURL = url
        let model = model
        textView.onLink = { [weak model, weak textView] link in
            guard let model, let textView else { return }
            LinkPolicy.follow(link, from: documentURL, model: model, textView: textView)
        }

        let coordinator = context.coordinator
        let zoom = model.textZoom
        if coordinator.shownID != document.id || coordinator.shownZoom != zoom {
            let sameDocument = coordinator.shownID == document.id
            let sameFile = coordinator.shownURL == url.pathKey
            let origin = scrollView.contentView.bounds.origin
            coordinator.shownID = document.id
            coordinator.shownURL = url.pathKey
            coordinator.shownZoom = zoom
            let rendering = MarkdownRenderer.render(document, zoom: zoom)
            if sameDocument {
                textView.keepingTopLine { textView.show(rendering, images: .keep) }
            } else if sameFile {
                // The file changed on disk: stay where the reader was.
                textView.show(rendering, images: .refresh)
                textView.scroll(origin)
            } else {
                textView.show(rendering, images: .reset)
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                textView.scroll(.zero)
            }
        }

        if let request = model.anchorRequest, request.id != coordinator.handledAnchor, request.url.pathKey == url.pathKey {
            coordinator.handledAnchor = request.id
            // After this update's layout, so the heading has a position.
            DispatchQueue.main.async { [weak textView, weak model] in
                guard let textView, let model else { return }
                if !textView.scrollToFragment(request.fragment) {
                    model.showLinkMessage(LinkPolicy.missingAnchorMessage(request.fragment))
                }
            }
        }
    }
}

/// The text view behind `MarkdownView`. TextKit 1, so tables, text blocks and attachment cells work.
@MainActor
final class MarkdownTextView: NSTextView, NSTextViewDelegate, @preconcurrency NSAccessibilityCustomRotorItemSearchDelegate {
    enum ImagePolicy {
        /// Same document at another zoom: reuse what's loaded.
        case keep
        /// Same file, changed on disk: show what's loaded, then load again.
        case refresh
        /// Another file.
        case reset
    }

    var onLink: ((URL) -> Void)?
    private(set) var rendering: MarkdownRendering?
    private let storage = NSTextStorage()
    private var imageCache: [String: NSImage] = [:]
    private var imageTask: Task<Void, Never>?
    private var drawingTask: Task<Void, Never>?
    private var tableWidth: CGFloat = -1
    private var isTableLayoutPending = false
    private var lastLink: (url: URL, time: Date)?

    init() {
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)

        isEditable = false
        isSelectable = true
        isRichText = true
        importsGraphics = false
        allowsUndo = false
        usesFontPanel = false
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        drawsBackground = true
        backgroundColor = .textBackgroundColor
        textContainerInset = NSSize(width: 23, height: 22)
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        // Links carry their own tooltips: a path for files, the address for web and mail links.
        displaysLinkToolTips = false
        delegate = self
        setAccessibilityLabel(String(localized: "Rendered Markdown"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit {
        imageTask?.cancel()
        drawingTask?.cancel()
    }

    private var isDark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    // MARK: Content

    func show(_ rendering: MarkdownRendering, images policy: ImagePolicy) {
        imageTask?.cancel()
        drawingTask?.cancel()
        if policy == .reset { imageCache = [:] }
        self.rendering = rendering

        // Fill in what's already known before the text is laid out, so nothing jumps.
        var toLoad: [MarkdownImageCell] = []
        for cell in rendering.images {
            guard let url = cell.reference.url else { cell.loadState = .failed; continue }
            guard url.isFileURL else {
                let isRemote = ["http", "https"].contains(url.scheme?.lowercased() ?? "")
                cell.loadState = isRemote ? .blocked : .failed
                continue
            }
            if let cached = imageCache[url.absoluteString] {
                cell.loadState = .loaded(cached)
                if policy == .refresh { toLoad.append(cell) }
            } else {
                toLoad.append(cell)
            }
        }
        let dark = isDark
        for cell in rendering.drawings {
            cell.isDark = dark
            for appearance in [dark, !dark] {
                if let cached = WebRenderer.shared.cached(cell.request(dark: appearance)) { cell.apply(cached, dark: appearance) }
            }
        }
        for cell in rendering.cells {
            cell.onChange = { [weak self] in self?.cellDidChange($0) }
        }

        storage.setAttributedString(rendering.text)
        tableWidth = -1
        layoutTables()
        loadImages(toLoad)
        requestDrawings()
    }

    private func loadImages(_ cells: [MarkdownImageCell]) {
        guard !cells.isEmpty else { return }
        let urls = cells.compactMap(\.reference.url)
        imageTask = Task { [weak self] in
            await withTaskGroup(of: (Int, MarkdownImageLoader.Payload?).self) { group in
                var next = 0
                var running = 0
                while next < urls.count || running > 0 {
                    while running < MarkdownImageLoader.concurrency, next < urls.count {
                        let index = next
                        let url = urls[index]
                        group.addTask(priority: .utility) { (index, MarkdownImageLoader.payload(for: url)) }
                        next += 1
                        running += 1
                    }
                    guard let (index, payload) = await group.next() else { break }
                    running -= 1
                    guard !Task.isCancelled, let self else { group.cancelAll(); return }
                    self.applyImage(payload, to: cells[index])
                }
            }
        }
    }

    private func applyImage(_ payload: MarkdownImageLoader.Payload?, to cell: MarkdownImageCell) {
        guard let url = cell.reference.url else { return }
        if let payload, let image = MarkdownImageLoader.image(from: payload) {
            imageCache[url.absoluteString] = image
            cell.loadState = .loaded(image)
        } else {
            imageCache[url.absoluteString] = nil
            cell.loadState = .failed
        }
    }

    /// Asks the renderer for drawings this appearance still lacks, in document order.
    private func requestDrawings() {
        drawingTask?.cancel()
        guard let cells = rendering?.drawings, !cells.isEmpty else { return }
        let dark = isDark
        drawingTask = Task { [weak self] in
            for cell in cells where cell.needsDrawing(dark: dark) {
                let outcome = await WebRenderer.shared.render(cell.request(dark: dark))
                guard !Task.isCancelled, self != nil else { return }
                cell.apply(outcome, dark: dark)
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard let rendering, !rendering.drawings.isEmpty else { return }
        let dark = isDark
        for cell in rendering.drawings {
            cell.isDark = dark
            if let cached = WebRenderer.shared.cached(cell.request(dark: dark)) { cell.apply(cached, dark: dark) }
        }
        needsDisplay = true
        requestDrawings()
    }

    private func cellDidChange(_ cell: MarkdownAttachmentCell) {
        let index = cell.characterIndex
        guard let layoutManager, index < storage.length,
              (storage.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment)?.attachmentCell === cell
        else { return }
        layoutManager.invalidateLayout(forCharacterRange: NSRange(location: index, length: storage.length - index), actualCharacterRange: nil)
        needsDisplay = true
        if let tables = rendering?.tables {
            var touched = false
            for table in tables where NSLocationInRange(index, table.range) {
                table.invalidate()
                touched = true
            }
            if touched {
                tableWidth = -1
                scheduleTableLayout()
            }
        }
    }

    // MARK: Tables

    override func setFrameSize(_ newSize: NSSize) {
        let oldWidth = frame.width
        super.setFrameSize(newSize)
        if abs(newSize.width - oldWidth) >= 0.5 { scheduleTableLayout() }
    }

    private func scheduleTableLayout() {
        guard rendering?.tables.isEmpty == false, !isTableLayoutPending else { return }
        isTableLayoutPending = true
        // Not during the frame change itself, which may be part of a layout pass.
        DispatchQueue.main.async { [weak self] in
            self?.isTableLayoutPending = false
            self?.layoutTables()
        }
    }

    /// Fits every table's columns to the current width.
    private func layoutTables() {
        guard let rendering, !rendering.tables.isEmpty, let textContainer, let layoutManager else { return }
        let width = textContainer.size.width - textContainer.lineFragmentPadding * 2
        guard width > 0, abs(width - tableWidth) >= 0.5 else { return }
        tableWidth = width
        var first: Int?
        for table in rendering.tables where table.apply(width: width, linePadding: textContainer.lineFragmentPadding, text: storage) {
            first = min(first ?? table.range.location, table.range.location)
        }
        guard let first else { return }
        layoutManager.invalidateLayout(forCharacterRange: NSRange(location: first, length: storage.length - first), actualCharacterRange: nil)
        needsDisplay = true
    }

    // MARK: Anchors

    /// Scrolls a heading or HTML anchor to the top. Returns false when the document has no such target.
    @discardableResult
    func scrollToFragment(_ fragment: String) -> Bool {
        guard let rendering, let layoutManager else { return false }
        if fragment.isEmpty || fragment.lowercased() == "top" {
            scroll(.zero)
            return true
        }
        guard let location = rendering.location(forFragment: fragment), storage.length > 0 else { return false }
        let character = min(location, storage.length - 1)
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: character + 1))
        let glyph = layoutManager.glyphIndexForCharacter(at: character)
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        scroll(NSPoint(x: 0, y: max(0, line.minY + textContainerOrigin.y - 6)))
        if let heading = rendering.headings.first(where: { $0.range.location == location }), heading.range.length > 0 {
            setSelectedRange(NSRange(location: heading.range.location, length: 0))
            showFindIndicator(for: heading.range)
        }
        return true
    }

    // MARK: Links

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        follow(link)
        return true
    }

    func textView(_ textView: NSTextView, clickedOn cell: any NSTextAttachmentCellProtocol, in cellFrame: NSRect, at charIndex: Int) {
        guard charIndex < storage.length, let link = storage.attribute(.link, at: charIndex, effectiveRange: nil) else { return }
        follow(link)
    }

    private func follow(_ link: Any) {
        let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        guard let url else { return }
        // A click on a linked image can arrive both as a link click and as a cell click.
        if let last = lastLink, last.url == url, Date().timeIntervalSince(last.time) < 0.4 { return }
        lastLink = (url, Date())
        onLink?(url)
    }

    // MARK: Accessibility

    override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] {
        guard rendering?.headings.isEmpty == false else { return super.accessibilityCustomRotors() }
        return [NSAccessibilityCustomRotor(rotorType: .heading, itemSearchDelegate: self)] + super.accessibilityCustomRotors()
    }

    func rotor(_ rotor: NSAccessibilityCustomRotor,
               resultFor searchParameters: NSAccessibilityCustomRotor.SearchParameters) -> NSAccessibilityCustomRotor.ItemResult? {
        var headings = rendering?.headings ?? []
        let filter = searchParameters.filterString.trimmingCharacters(in: .whitespaces)
        if !filter.isEmpty { headings = headings.filter { $0.title.localizedCaseInsensitiveContains(filter) } }
        let current = searchParameters.currentItem?.targetRange.location
        let heading: MarkdownHeadingMark?
        switch searchParameters.searchDirection {
        case .previous:
            heading = current.map { location in headings.last { $0.range.location < location } } ?? headings.last
        default:
            heading = current.map { location in headings.first { $0.range.location > location } } ?? headings.first
        }
        guard let heading else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: self)
        result.targetRange = heading.range
        result.customLabel = heading.title
        return result
    }
}

/// Reads and decodes images referenced by a Markdown document, off the main thread.
enum MarkdownImageLoader {
    static let maximumBytes = 25 * 1024 * 1024
    static let maximumPixelSize = 2048
    static let maximumSourcePixels = 100_000_000
    static let concurrency = 4

    enum Payload: Sendable {
        case bitmap(DecodedImage)
        /// SVG, drawn by `NSImage`, which runs no scripts and fetches nothing.
        case vector(Data)
    }

    static func payload(for url: URL) -> Payload? {
        guard let read = try? SafeFileReader.read(url, limit: maximumBytes), !read.isTruncated else { return nil }
        if isSVG(url: url, data: read.data) { return .vector(read.data) }
        guard let image = try? ImageDecoder.decode(read.data, maxPixelSize: maximumPixelSize, maxSourcePixels: maximumSourcePixels) else {
            return nil
        }
        return .bitmap(image)
    }

    static func isSVG(url: URL, data: Data) -> Bool {
        if url.pathExtension.lowercased() == "svg" { return true }
        let head = String(decoding: data.prefix(1024), as: UTF8.self).lowercased()
        return head.contains("<svg")
    }

    @MainActor
    static func image(from payload: Payload) -> NSImage? {
        switch payload {
        case .bitmap(let decoded):
            return NSImage(cgImage: decoded.cgImage, size: NSSize(width: decoded.pixelWidth, height: decoded.pixelHeight))
        case .vector(let data):
            guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
            return image
        }
    }
}
