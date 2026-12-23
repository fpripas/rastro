import AppKit

/// The navigation outline, with the keyboard contract from SPEC.md:
/// ←/→ collapse/expand (← on a child selects its parent), Return enters a folder or focuses the
/// preview, ⌘↑ parent, ⌘←/⌘→ back/forward. Arrow shortcuts apply only while this view is focused.
final class FileOutlineView: NSOutlineView {
    var onReturn: ((Int) -> Void)?
    var onParent: (() -> Void)?
    var onBack: (() -> Void)?
    var onForward: (() -> Void)?

    private var didTakeInitialFocus = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !didTakeInitialFocus else { return }
        didTakeInitialFocus = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window === window else { return }
            window.makeFirstResponder(self)
        }
    }

    // MARK: Hover

    private var hoverArea: NSTrackingArea?
    /// Where the pointer is, in window coordinates; nil when it isn't over the list. Kept so the
    /// row under a still pointer is right after scrolling or when rows come and go.
    private var hoverLocation: NSPoint?
    private weak var hoveredCell: FileCellView?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
        refreshHover()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea === hoverArea { hover(at: event.locationInWindow) }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hover(at: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea === hoverArea { hover(at: nil) }
    }

    override func layout() {
        super.layout()
        refreshHover()
    }

    /// `location` is in window coordinates.
    func hover(at location: NSPoint?) {
        hoverLocation = location
        refreshHover()
    }

    func refreshHover() {
        var cell: FileCellView?
        if let hoverLocation {
            let point = convert(hoverLocation, from: nil)
            let row = visibleRect.contains(point) ? row(at: point) : -1
            if row >= 0 { cell = view(atColumn: 0, row: row, makeIfNecessary: false) as? FileCellView }
        }
        if cell !== hoveredCell { hoveredCell?.isHovered = false }
        cell?.isHovered = true
        hoveredCell = cell
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        switch (event.specialKey, flags) {
        case (.carriageReturn?, []), (.enter?, []):
            onReturn?(selectedRow)
        case (.leftArrow?, []):
            collapseOrSelectParent()
        case (.rightArrow?, []):
            expandOrSelectFirstChild()
        case (.upArrow?, [.command]):
            onParent?()
        case (.leftArrow?, [.command]):
            onBack?()
        case (.rightArrow?, [.command]):
            onForward?()
        default:
            super.keyDown(with: event)
        }
    }

    private func collapseOrSelectParent() {
        let row = selectedRow
        guard row >= 0, let item = item(atRow: row) else { return }
        if isExpandable(item), isItemExpanded(item) {
            collapseItem(item)
        } else if let parent = parent(forItem: item) {
            let parentRow = self.row(forItem: parent)
            guard parentRow >= 0 else { return }
            selectRowIndexes(IndexSet(integer: parentRow), byExtendingSelection: false)
            scrollRowToVisible(parentRow)
        }
    }

    private func expandOrSelectFirstChild() {
        let row = selectedRow
        guard row >= 0, let item = item(atRow: row), isExpandable(item) else { return }
        if !isItemExpanded(item) {
            expandItem(item)
        } else if numberOfChildren(ofItem: item) > 0 {
            selectRowIndexes(IndexSet(integer: row + 1), byExtendingSelection: false)
            scrollRowToVisible(row + 1)
        }
    }
}

/// Icon, name, badges and, for pinned folders and the folder under the pointer, a pin. The marks are symbols, so they don't rely on color
/// alone: a branch on the folder icon marks a Git repository root, an arrow a symbolic link, a
/// triangle a broken one, and a filled pin a pinned folder.
final class FileCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("FileCell")

    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let pinButton = NSButton()
    private let linkBadge = NSImageView()
    private let badges = NSStackView()
    private var isPinned: Bool?
    /// A pinned folder always shows its pin; other folders only under the pointer. A pin that
    /// isn't showing keeps its place, so names don't move, and stays available to VoiceOver.
    var isHovered = false {
        didSet { updatePinVisibility() }
    }
    var onTogglePin: (() -> Void)?

    /// The pin's accent color would vanish on the selection's.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updatePinColor() }
    }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        linkBadge.contentTintColor = .secondaryLabelColor
        linkBadge.imageScaling = .scaleProportionallyDown
        pinButton.isBordered = false
        pinButton.setButtonType(.momentaryChange)
        pinButton.imagePosition = .imageOnly
        pinButton.imageScaling = .scaleProportionallyDown
        pinButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        pinButton.refusesFirstResponder = true
        pinButton.alphaValue = 0
        pinButton.target = self
        pinButton.action = #selector(togglePin(_:))
        for (badge, size) in [(linkBadge, 12), (pinButton, 18)] as [(NSView, CGFloat)] {
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.widthAnchor.constraint(equalToConstant: size).isActive = true
            badge.heightAnchor.constraint(equalToConstant: size).isActive = true
            badges.addArrangedSubview(badge)
        }
        badges.orientation = .horizontal
        badges.spacing = 3
        for view in [icon, label, badges] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        imageView = icon
        textField = label
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badges.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            badges.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 4),
            badges.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            badges.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
    }

    @objc private func togglePin(_ sender: Any?) { onTogglePin?() }

    private func updatePinVisibility() {
        pinButton.alphaValue = isPinned == true || isHovered ? 1 : 0
    }

    private func updatePinColor() {
        pinButton.contentTintColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor
            : isPinned == true ? .controlAccentColor : .secondaryLabelColor
    }

    /// `isPinned` is nil for rows without a pin.
    @MainActor
    func configure(_ node: FileNode, isPinned: Bool?) {
        self.isPinned = isPinned
        pinButton.isHidden = isPinned == nil
        updatePinVisibility()
        if node.isMessage {
            icon.image = nil
            label.stringValue = node.message
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize).withTraits(.italic)
            label.textColor = .secondaryLabelColor
            linkBadge.isHidden = true
            alphaValue = 1
            setAccessibilityLabel(node.message)
            return
        }
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        label.textColor = .labelColor
        label.stringValue = node.item.name
        icon.image = IconCache.icon(for: node)
        alphaValue = node.item.isHidden ? 0.55 : 1

        var accessibility = node.item.name
        if node.item.isGitRepository { accessibility += ", " + String(localized: "Git repository") }
        if let isPinned {
            let title = isPinned ? String(localized: "Unpin “\(node.item.name)”") : String(localized: "Pin “\(node.item.name)”")
            pinButton.image = NSImage(systemSymbolName: isPinned ? "pin.fill" : "pin", accessibilityDescription: title)
            pinButton.toolTip = isPinned ? String(localized: "Unpin this folder") : String(localized: "Pin this folder")
            pinButton.setAccessibilityLabel(title)
            updatePinColor()
            if isPinned { accessibility += ", " + String(localized: "pinned") }
        }
        if node.item.isBrokenSymbolicLink {
            linkBadge.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: String(localized: "Broken symbolic link"))
            linkBadge.isHidden = false
            accessibility += ", " + String(localized: "broken symbolic link")
        } else if node.item.isSymbolicLink {
            linkBadge.image = NSImage(systemSymbolName: "arrow.up.forward", accessibilityDescription: String(localized: "Symbolic link"))
            linkBadge.isHidden = false
            accessibility += ", " + String(localized: "symbolic link")
        } else {
            linkBadge.isHidden = true
        }
        if node.item.isHidden { accessibility += ", " + String(localized: "hidden") }
        setAccessibilityLabel(accessibility)
    }
}

/// Icons by type, never by file: no per-file disk access while scrolling.
@MainActor
enum IconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(for node: FileNode) -> NSImage? {
        if case .location(let location) = node.kind {
            return NSImage(systemSymbolName: location.symbolName, accessibilityDescription: nil)
        }
        let item = node.item
        if item.isExpandable, item.isGitRepository { return cached("rastro.git-folder", makeGitFolder) }
        if item.isExpandable { return cached("public.folder") { NSWorkspace.shared.icon(for: .folder) } }
        let type = item.contentType ?? .data
        return cached(type.identifier) { NSWorkspace.shared.icon(for: type) }
    }

    /// The system's folder icon with a branch drawn on its front, sharp at any scale.
    private static func makeGitFolder() -> NSImage {
        let folder = NSWorkspace.shared.icon(for: .folder)
        // Dark, because folders can be tinted light colors.
        let configuration = NSImage.SymbolConfiguration(pointSize: 8, weight: .heavy)
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor(white: 0, alpha: 0.7)]))
        let branch = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        return NSImage(size: NSSize(width: 16, height: 16), flipped: false) { bounds in
            folder.draw(in: bounds)
            if let branch {
                let height = bounds.height * 0.58
                let width = height * branch.size.width / branch.size.height
                branch.draw(in: NSRect(x: bounds.midX - width / 2, y: bounds.minY + bounds.height * 0.16, width: width, height: height))
            }
            return true
        }
    }

    private static func cached(_ key: String, _ make: () -> NSImage) -> NSImage {
        if let image = cache[key] { return image }
        let image = make()
        cache[key] = image
        return image
    }
}

private extension NSFont {
    func withTraits(_ traits: NSFontDescriptor.SymbolicTraits) -> NSFont {
        NSFont(descriptor: fontDescriptor.withSymbolicTraits(traits), size: pointSize) ?? self
    }
}
