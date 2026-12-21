import AppKit
import SwiftUI

/// A read-only table of a parsed CSV or TSV file: a row-number column, then one column per CSV
/// column titled by the header row. Reloads only when `id` changes; zoom keeps selection and
/// the top row. Edit ▸ Copy copies the selected rows as tab-separated text, header excluded.
struct CSVTableView: NSViewRepresentable {
    /// Reload only when this changes.
    let id: UUID
    let table: CSVTable
    /// Text zoom, 1 = 100%.
    let zoom: Double
    /// Called with the table view, for example to make it the preview's focus target.
    var registerFocusView: ((NSView) -> Void)? = nil

    func makeCoordinator() -> CSVTableController { CSVTableController() }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(id: id, table: table, zoom: zoom)
        registerFocusView?(context.coordinator.tableView)
    }
}

/// A CSV column and its position in each row.
final class CSVTableColumn: NSTableColumn {
    let index: Int

    init(index: Int) {
        self.index = index
        super.init(identifier: NSUserInterfaceItemIdentifier("column-\(index)"))
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

@MainActor
final class CSVTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let tableView = StructuredTableView()
    let scrollView = NSScrollView()

    private let rowNumberColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row-number"))
    private static let rowNumberCell = NSUserInterfaceItemIdentifier("CSVRowNumberCell")
    private static let valueCell = NSUserInterfaceItemIdentifier("CSVValueCell")

    /// Rows read to size columns at first; fewer when the table is very wide.
    static let sizingRowLimit = 200
    static let sizingCellBudget = 20_000

    private(set) var shownID: UUID?
    private(set) var table = CSVTable(header: [], rows: [], columnCount: 0, isTruncated: false)
    private(set) var zoom: Double = 1
    private var font = CSVTableController.font(zoom: 1)
    private var rowNumberFont = CSVTableController.rowNumberFont(zoom: 1)

    override init() {
        super.init()
        rowNumberColumn.title = ""
        rowNumberColumn.headerToolTip = String(localized: "Row number")
        rowNumberColumn.headerCell.setAccessibilityLabel(String(localized: "Row number"))
        rowNumberColumn.isEditable = false
        rowNumberColumn.resizingMask = []
        tableView.addTableColumn(rowNumberColumn)
        tableView.style = .fullWidth
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.gridStyleMask = .solidVerticalGridLineMask
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.allowsColumnReordering = false
        tableView.allowsColumnSelection = false
        tableView.allowsColumnResizing = true
        tableView.allowsTypeSelect = false
        tableView.setAccessibilityLabel(String(localized: "Table"))
        tableView.dataSource = self
        tableView.delegate = self
        tableView.onCopy = { [weak self] in self?.copySelection() }
        applyMetrics()

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
    }

    static func font(zoom: Double) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: 12 * zoom, weight: .regular)
    }

    static func rowNumberFont(zoom: Double) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: 11 * zoom, weight: .regular)
    }

    /// The column title: the header text, or "Column N" when it is blank.
    static func title(forColumn index: Int, header: [String]) -> String {
        let text = index < header.count ? header[index] : ""
        if text.allSatisfy(\.isWhitespace) { return String(localized: "Column \(index + 1)") }
        return StructuredText.singleLine(text, limit: 200)
    }

    // MARK: Updates

    func update(id: UUID, table: CSVTable, zoom: Double) {
        if shownID != id {
            shownID = id
            self.table = table
            self.zoom = zoom
            font = Self.font(zoom: zoom)
            rowNumberFont = Self.rowNumberFont(zoom: zoom)
            applyMetrics()
            rebuildColumns()
            tableView.reloadData()
            tableView.deselectAll(nil)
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
        rowNumberFont = Self.rowNumberFont(zoom: zoom)
        applyMetrics()
        sizeRowNumberColumn()
        for case let column as CSVTableColumn in tableView.tableColumns {
            column.minWidth = (40 * zoom).rounded()
            column.width = max(column.minWidth, (column.width * scale).rounded())
        }
        tableView.enumerateAvailableRowViews { rowView, row in
            for column in 0..<rowView.numberOfColumns {
                guard let cell = rowView.view(atColumn: column) as? StructuredTextCellView else { continue }
                self.configure(cell, column: self.tableView.tableColumns[column], row: row)
            }
        }
        if let topRow { scrollRowToTop(topRow) }
    }

    private func applyMetrics() {
        tableView.rowHeight = StructuredText.rowHeight(for: font)
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
    }

    private func rebuildColumns() {
        for column in tableView.tableColumns where column !== rowNumberColumn {
            tableView.removeTableColumn(column)
        }
        sizeRowNumberColumn()
        let widths = initialWidths()
        for index in 0..<table.columnCount {
            let column = CSVTableColumn(index: index)
            let title = Self.title(forColumn: index, header: table.header)
            column.title = title
            column.headerToolTip = index < table.header.count ? StructuredText.toolTip(table.header[index]) : nil
            column.isEditable = false
            column.resizingMask = .userResizingMask
            column.minWidth = (40 * zoom).rounded()
            column.maxWidth = 10_000
            column.width = widths[index]
            tableView.addTableColumn(column)
        }
    }

    private func sizeRowNumberColumn() {
        let digits = String(max(table.rows.count, 1)).count
        let digitWidth = ("0" as NSString).size(withAttributes: [.font: rowNumberFont]).width
        let width = max((28 * zoom).rounded(), (CGFloat(digits) * digitWidth + 14 * zoom).rounded(.up))
        rowNumberColumn.minWidth = width
        rowNumberColumn.maxWidth = width
        rowNumberColumn.width = width
    }

    /// From the header and the first rows, clamped to 40...360 points at 100%.
    private func initialWidths() -> [CGFloat] {
        guard table.columnCount > 0 else { return [] }
        let headerFont = rowNumberColumn.headerCell.font ?? .systemFont(ofSize: NSFont.smallSystemFontSize)
        let sampleRows = min(table.rows.count, Self.sizingRowLimit, max(20, Self.sizingCellBudget / table.columnCount))
        let minimum = (40 * zoom).rounded(), maximum = (360 * zoom).rounded()
        return (0..<table.columnCount).map { index in
            let titleWidth = StructuredText.widestWidth(of: [Self.title(forColumn: index, header: table.header)], font: headerFont) + 16
            let values = table.rows.prefix(sampleRows).lazy.map { StructuredText.singleLine($0[index], limit: 200) }
            let contentWidth = StructuredText.widestWidth(of: values, font: font) + 10
            return min(maximum, max(minimum, titleWidth, contentWidth))
        }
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
        let row = tableView.row(at: NSPoint(x: 0, y: max(0, top) + 1))
        return row >= 0 ? row : nil
    }

    private func scrollRowToTop(_ row: Int) {
        guard row < tableView.numberOfRows else { return }
        tableView.layoutSubtreeIfNeeded()
        let clip = scrollView.contentView
        let y = tableView.rect(ofRow: row).minY - clip.contentInsets.top
        let target = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: y), size: clip.bounds.size))
        clip.scroll(to: target.origin)
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: Copy

    /// The selected rows as tab-separated text, in file order, header and row numbers excluded.
    /// A field with a tab or line break, or one that starts with a quote, is quoted with `""` escapes.
    var selectedRowsText: String? {
        let selected = tableView.selectedRowIndexes.filter { $0 < table.rows.count }
        guard !selected.isEmpty else { return nil }
        return selected.map { table.rows[$0].map(Self.tsvField).joined(separator: "\t") }.joined(separator: "\n")
    }

    static func tsvField(_ value: String) -> String {
        let needsQuotes = value.hasPrefix("\"") || value.utf8.contains { $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }
        guard needsQuotes else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    @discardableResult
    func copySelection(to pasteboard: NSPasteboard = .general) -> Bool {
        guard let text = selectedRowsText else { return false }
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, .tabularText], owner: nil)
        pasteboard.setString(text, forType: .string)
        pasteboard.setString(text, forType: .tabularText)
        return true
    }

    // MARK: NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        table.rows.count
    }

    // MARK: NSTableViewDelegate

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn else { return nil }
        let identifier = tableColumn === rowNumberColumn ? Self.rowNumberCell : Self.valueCell
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? StructuredTextCellView
            ?? StructuredTextCellView(identifier: identifier)
        configure(cell, column: tableColumn, row: row)
        return cell
    }

    private func configure(_ cell: StructuredTextCellView, column: NSTableColumn, row: Int) {
        guard row < table.rows.count else { return }
        if let column = column as? CSVTableColumn {
            let value = column.index < table.rows[row].count ? table.rows[row][column.index] : ""
            cell.configure(text: StructuredText.singleLine(value), font: font, color: .labelColor,
                           toolTip: StructuredText.toolTip(value), accessibilityLabel: nil)
        } else {
            cell.configure(text: String(row + 1), font: rowNumberFont, color: .secondaryLabelColor, alignment: .right,
                           toolTip: nil, accessibilityLabel: String(localized: "Row \(row + 1)"))
        }
    }

    func tableView(_ tableView: NSTableView, shouldEdit tableColumn: NSTableColumn?, row: Int) -> Bool {
        false
    }
}
