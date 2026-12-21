import AppKit
import SwiftUI

/// A read-only outline of a parsed JSON document: Key and Value columns, members in file order,
/// everything collapsed at first. Reloads only when `id` changes; zoom keeps expansion,
/// selection and the top row. Edit ▸ Copy copies the selected value's original text.
struct JSONOutlineView: NSViewRepresentable {
    /// Reload only when this changes.
    let id: UUID
    let root: JSONNode
    /// Text zoom, 1 = 100%.
    let zoom: Double
    /// The parsed source, for Copy (each node's `sourceRange`).
    let text: String
    /// Called with the outline view, for example to make it the preview's focus target.
    var registerFocusView: ((NSView) -> Void)? = nil

    func makeCoordinator() -> JSONOutlineController { JSONOutlineController() }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(id: id, root: root, text: text, zoom: zoom)
        registerFocusView?(context.coordinator.outlineView)
    }
}

/// One outline row. NSOutlineView tracks expansion by object identity, so nodes are wrapped in
/// a class; children are wrapped only when their parent is first expanded.
final class JSONOutlineItem {
    let node: JSONNode
    let level: Int
    private(set) lazy var children: [JSONOutlineItem] = (node.children ?? []).map { JSONOutlineItem(node: $0, level: level + 1) }

    init(node: JSONNode, level: Int) {
        self.node = node
        self.level = level
    }

    var isExpandable: Bool { !(node.children?.isEmpty ?? true) }

    /// The Key column: the member name, the element index, or nothing for the root.
    var keyText: String {
        if let key = node.key { return key.isEmpty ? "\"\"" : StructuredText.singleLine(key) }
        if let index = node.index { return String(index) }
        return ""
    }

    /// The Value column: a container's summary, a quoted string, or a scalar as written.
    var valueText: String {
        switch node.kind {
        case .string: "\"" + StructuredText.singleLine(node.value) + "\""
        default: StructuredText.singleLine(node.summary)
        }
    }

    var valueToolTip: String? {
        switch node.kind {
        case .object, .array: nil
        case .string: StructuredText.toolTip(node.value) ?? String(localized: "Empty string")
        case .number, .bool, .null: node.value
        }
    }

    /// "key, value" or "item N, value", in words VoiceOver reads naturally.
    var accessibilityLabel: String {
        let value: String
        switch node.kind {
        case .object:
            let count = node.children?.count ?? 0
            value = count == 1 ? String(localized: "object, 1 key") : String(localized: "object, \(count) keys")
        case .array:
            let count = node.children?.count ?? 0
            value = count == 1 ? String(localized: "array, 1 item") : String(localized: "array, \(count) items")
        case .string:
            value = node.value.isEmpty ? String(localized: "empty string") : StructuredText.truncated(node.value, limit: StructuredText.toolTipLimit)
        case .number, .bool, .null:
            value = node.value
        }
        if let key = node.key { return (key.isEmpty ? String(localized: "empty key") : key) + ", " + value }
        if let index = node.index { return String(localized: "item \(index)") + ", " + value }
        return value
    }
}

@MainActor
final class JSONOutlineController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let outlineView = StructuredOutlineView()
    let scrollView = NSScrollView()

    private let keyColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("key"))
    private let valueColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("value"))
    private static let keyCell = NSUserInterfaceItemIdentifier("JSONKeyCell")
    private static let valueCell = NSUserInterfaceItemIdentifier("JSONValueCell")
    private static let row = NSUserInterfaceItemIdentifier("JSONRow")

    private(set) var shownID: UUID?
    private(set) var items: [JSONOutlineItem] = []
    private var text = ""
    private(set) var zoom: Double = 1
    private var font = JSONOutlineController.font(zoom: 1)
    private var userResizedKeyColumn = false
    private var isSizingKeyColumn = false

    override init() {
        super.init()
        keyColumn.title = String(localized: "Key")
        keyColumn.isEditable = false
        keyColumn.resizingMask = .userResizingMask
        keyColumn.minWidth = 40
        keyColumn.maxWidth = 2_000
        valueColumn.title = String(localized: "Value")
        valueColumn.isEditable = false
        valueColumn.resizingMask = [.autoresizingMask, .userResizingMask]
        valueColumn.minWidth = 60
        outlineView.addTableColumn(keyColumn)
        outlineView.addTableColumn(valueColumn)
        outlineView.outlineTableColumn = keyColumn
        outlineView.style = .fullWidth
        outlineView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outlineView.autoresizesOutlineColumn = false
        outlineView.usesAlternatingRowBackgroundColors = false
        outlineView.allowsMultipleSelection = false
        outlineView.allowsEmptySelection = true
        outlineView.allowsColumnReordering = false
        outlineView.allowsColumnSelection = false
        outlineView.allowsTypeSelect = true
        outlineView.backgroundColor = .textBackgroundColor
        outlineView.setAccessibilityLabel(String(localized: "JSON outline"))
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.onCopy = { [weak self] in self?.copySelection() }
        outlineView.target = self
        outlineView.doubleAction = #selector(toggleClickedItem(_:))
        applyMetrics()

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
    }

    static func font(zoom: Double) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: 12 * zoom, weight: .regular)
    }

    // MARK: Updates

    func update(id: UUID, root: JSONNode, text: String, zoom: Double) {
        if shownID != id {
            shownID = id
            self.text = text
            self.zoom = zoom
            font = Self.font(zoom: zoom)
            applyMetrics()
            let isContainer = root.kind == .object || root.kind == .array
            let rootItem = JSONOutlineItem(node: root, level: -1)
            items = isContainer && !(root.children?.isEmpty ?? true) ? rootItem.children : [JSONOutlineItem(node: root, level: 0)]
            userResizedKeyColumn = false
            outlineView.reloadData()
            sizeKeyColumn(toFit: items, replacing: true)
            outlineView.deselectAll(nil)
            scrollToTop()
        } else if zoom != self.zoom {
            setZoom(zoom)
        }
    }

    private func setZoom(_ zoom: Double) {
        let scale = zoom / self.zoom
        let topRow = firstVisibleRow()
        self.zoom = zoom
        font = Self.font(zoom: zoom)
        isSizingKeyColumn = true
        keyColumn.width = min(keyColumn.maxWidth, (keyColumn.width * scale).rounded())
        isSizingKeyColumn = false
        applyMetrics()
        outlineView.enumerateAvailableRowViews { rowView, row in
            guard let item = self.outlineView.item(atRow: row) as? JSONOutlineItem else { return }
            for column in 0..<rowView.numberOfColumns {
                guard let cell = rowView.view(atColumn: column) as? StructuredTextCellView else { continue }
                self.configure(cell, isKey: column == 0, item: item)
            }
        }
        if let topRow { scrollRowToTop(topRow) }
    }

    private func applyMetrics() {
        outlineView.rowHeight = StructuredText.rowHeight(for: font)
        outlineView.indentationPerLevel = (14 * zoom).rounded()
        outlineView.intercellSpacing = NSSize(width: 6, height: 0)
    }

    /// The first row sits below the header, at minus the clip view's top inset.
    private func scrollToTop() {
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: -clip.contentInsets.left, y: -clip.contentInsets.top))
        scrollView.reflectScrolledClipView(clip)
    }

    private func firstVisibleRow() -> Int? {
        let clip = scrollView.contentView
        let top = clip.bounds.minY + clip.contentInsets.top
        let row = outlineView.row(at: NSPoint(x: 0, y: max(0, top) + 1))
        return row >= 0 ? row : nil
    }

    private func scrollRowToTop(_ row: Int) {
        guard row < outlineView.numberOfRows else { return }
        outlineView.layoutSubtreeIfNeeded()
        let clip = scrollView.contentView
        let y = outlineView.rect(ofRow: row).minY - clip.contentInsets.top
        let target = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: y), size: clip.bounds.size))
        clip.scroll(to: target.origin)
        scrollView.reflectScrolledClipView(clip)
    }

    /// Widens the Key column to fit `items` (up to a cap), unless the user has resized it.
    private func sizeKeyColumn(toFit items: [JSONOutlineItem], replacing: Bool) {
        guard !userResizedKeyColumn, let level = items.first?.level else { return }
        let sample = items.prefix(5_000).lazy.map(\.keyText)
        let textWidth = StructuredText.widestWidth(of: sample, font: font)
        // Room for the disclosure triangle and the indentation of this level.
        let indent = 18 * zoom + outlineView.indentationPerLevel * CGFloat(max(0, level))
        let cap = (280 * zoom).rounded()
        let width = min(cap, max((60 * zoom).rounded(), indent + textWidth + 12))
        guard replacing || width > keyColumn.width else { return }
        isSizingKeyColumn = true
        keyColumn.width = width
        isSizingKeyColumn = false
    }

    /// A double-click expands or collapses the clicked object or array.
    @objc private func toggleClickedItem(_ sender: Any?) {
        guard let item = outlineView.item(atRow: outlineView.clickedRow) as? JSONOutlineItem, item.isExpandable else { return }
        if outlineView.isItemExpanded(item) {
            outlineView.collapseItem(item)
        } else {
            outlineView.expandItem(item)
        }
    }

    // MARK: Copy

    /// The selected value's original text, or nil when nothing is selected or its range is invalid.
    var selectedSourceText: String? {
        guard let item = outlineView.item(atRow: outlineView.selectedRow) as? JSONOutlineItem else { return nil }
        let range = item.node.sourceRange
        guard range.location != NSNotFound, range.length > 0, let bounds = Range(range, in: text) else { return nil }
        return String(text[bounds])
    }

    @discardableResult
    func copySelection(to pasteboard: NSPasteboard = .general) -> Bool {
        guard let source = selectedSourceText else { return false }
        pasteboard.clearContents()
        pasteboard.setString(source, forType: .string)
        return true
    }

    // MARK: NSOutlineViewDataSource

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item = item as? JSONOutlineItem else { return items.count }
        return item.isExpandable ? item.children.count : 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let item = item as? JSONOutlineItem else { return items[index] }
        return item.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? JSONOutlineItem)?.isExpandable ?? false
    }

    // MARK: NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? JSONOutlineItem else { return nil }
        let isKey = tableColumn === keyColumn
        let identifier = isKey ? Self.keyCell : Self.valueCell
        let cell = outlineView.makeView(withIdentifier: identifier, owner: nil) as? StructuredTextCellView
            ?? StructuredTextCellView(identifier: identifier)
        configure(cell, isKey: isKey, item: item)
        return cell
    }

    private func configure(_ cell: StructuredTextCellView, isKey: Bool, item: JSONOutlineItem) {
        if isKey {
            let isMember = item.node.key != nil
            cell.configure(text: item.keyText, font: font, color: isMember ? .labelColor : .secondaryLabelColor,
                           toolTip: item.node.key.flatMap(StructuredText.toolTip), accessibilityLabel: nil)
        } else {
            let isContainer = item.node.kind == .object || item.node.kind == .array
            cell.configure(text: item.valueText, font: font, color: isContainer ? .secondaryLabelColor : .labelColor,
                           toolTip: item.valueToolTip, accessibilityLabel: nil)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rowView = outlineView.makeView(withIdentifier: Self.row, owner: nil) as? NSTableRowView ?? {
            let view = NSTableRowView()
            view.identifier = Self.row
            return view
        }()
        rowView.setAccessibilityLabel((item as? JSONOutlineItem)?.accessibilityLabel)
        return rowView
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        guard tableColumn == nil || tableColumn === keyColumn, let node = (item as? JSONOutlineItem)?.node else { return nil }
        return node.key ?? node.index.map(String.init)
    }

    func outlineView(_ outlineView: NSOutlineView, shouldEdit tableColumn: NSTableColumn?, item: Any) -> Bool {
        false
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let item = notification.userInfo?["NSObject"] as? JSONOutlineItem else { return }
        sizeKeyColumn(toFit: item.children, replacing: false)
    }

    func outlineViewColumnDidResize(_ notification: Notification) {
        guard !isSizingKeyColumn, (notification.userInfo?["NSTableColumn"] as? NSTableColumn) === keyColumn else { return }
        userResizedKeyColumn = true
    }
}
