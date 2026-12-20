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

/// Icon, name and badges. The badges are symbols, so they don't rely on color alone: a branch
/// in the accent color marks a Git repository root, an arrow a symbolic link, a triangle a broken one.
final class FileCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("FileCell")

    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let gitBadge = NSImageView()
    private let linkBadge = NSImageView()
    private let badges = NSStackView()

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        gitBadge.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: String(localized: "Git repository"))
        gitBadge.contentTintColor = .controlAccentColor
        gitBadge.toolTip = String(localized: "Git repository")
        linkBadge.contentTintColor = .secondaryLabelColor
        for badge in [gitBadge, linkBadge] {
            badge.imageScaling = .scaleProportionallyDown
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.widthAnchor.constraint(equalToConstant: 12).isActive = true
            badge.heightAnchor.constraint(equalToConstant: 12).isActive = true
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

    @MainActor
    func configure(_ node: FileNode) {
        if node.isMessage {
            icon.image = nil
            label.stringValue = node.message
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize).withTraits(.italic)
            label.textColor = .secondaryLabelColor
            gitBadge.isHidden = true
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
        gitBadge.isHidden = !node.item.isGitRepository
        if node.item.isGitRepository { accessibility += ", " + String(localized: "Git repository") }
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
        if item.isExpandable { return cached("public.folder") { NSWorkspace.shared.icon(for: .folder) } }
        let type = item.contentType ?? .data
        return cached(type.identifier) { NSWorkspace.shared.icon(for: type) }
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
