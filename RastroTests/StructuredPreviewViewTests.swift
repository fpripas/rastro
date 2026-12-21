import AppKit
import SwiftUI
import Testing
@testable import Rastro

@MainActor
struct StructuredPreviewViewTests {
    private func withPasteboard(_ body: (NSPasteboard) throws -> Void) rethrows {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("RastroTests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        try body(pasteboard)
    }

    private func row(_ outline: NSOutlineView, key: String) -> Int? {
        (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? JSONOutlineItem)?.node.key == key }
    }

    private func findSubview<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
        if let match = view as? View { return match }
        for subview in view.subviews {
            if let match = findSubview(type, in: subview) { return match }
        }
        return nil
    }

    // MARK: JSON

    @Test func jsonOutlineStartsCollapsedAndExpandsOnDemand() throws {
        let text = #"{"a": 1, "b": {"c": [1, 2]}, "s": "x\ny"}"#
        let controller = JSONOutlineController()
        controller.update(id: UUID(), root: try JSONDocument.parse(text), text: text, zoom: 1)
        let outline = controller.outlineView
        #expect(outline.numberOfRows == 3)
        let b = try #require(row(outline, key: "b"))
        outline.expandItem(outline.item(atRow: b))
        #expect(outline.numberOfRows == 4)
        outline.expandItem(outline.item(atRow: b + 1))
        #expect(outline.numberOfRows == 6)
        let element = try #require(outline.item(atRow: b + 2) as? JSONOutlineItem)
        #expect(element.keyText == "0")
        #expect(element.accessibilityLabel == "item 0, 1")
    }

    @Test func jsonCellsAndAccessibility() throws {
        let text = #"{"name": "Rastro\tapp", "tags": ["a"], "meta": {"x": 1, "y": 2}, "": null}"#
        let controller = JSONOutlineController()
        controller.update(id: UUID(), root: try JSONDocument.parse(text), text: text, zoom: 1)
        let items = controller.items
        #expect(items.map(\.keyText) == ["name", "tags", "meta", "\"\""])
        #expect(items.map(\.valueText) == ["\"Rastro⇥app\"", "[1 item]", "{2 keys}", "null"])
        #expect(items.map(\.accessibilityLabel) == ["name, Rastro\tapp", "tags, array, 1 item", "meta, object, 2 keys", "empty key, null"])
        #expect(items[0].valueToolTip == "Rastro\tapp")
    }

    @Test func scalarAndEmptyRootsShowOneRow() throws {
        let controller = JSONOutlineController()
        controller.update(id: UUID(), root: try JSONDocument.parse("42"), text: "42", zoom: 1)
        #expect(controller.outlineView.numberOfRows == 1)
        controller.update(id: UUID(), root: try JSONDocument.parse("{}"), text: "{}", zoom: 1)
        #expect(controller.outlineView.numberOfRows == 1)
        #expect(controller.items.first?.valueText == "{0 keys}")
    }

    @Test func copyUsesTheOriginalSourceText() throws {
        let text = "{\"emoji 😀\": 1, \"b\": {\"c\" : [1,  \"\\u00e9\"]}}"
        let controller = JSONOutlineController()
        controller.update(id: UUID(), root: try JSONDocument.parse(text), text: text, zoom: 1)
        let outline = controller.outlineView
        try withPasteboard { pasteboard in
            #expect(!controller.copySelection(to: pasteboard), "nothing selected")
            let b = try #require(row(outline, key: "b"))
            outline.selectRowIndexes(IndexSet(integer: b), byExtendingSelection: false)
            #expect(controller.copySelection(to: pasteboard))
            #expect(pasteboard.string(forType: .string) == "{\"c\" : [1,  \"\\u00e9\"]}")
        }
    }

    @Test func zoomKeepsExpansionAndSelection() throws {
        let text = #"{"a": {"b": {"c": 1}}, "d": 2}"#
        let controller = JSONOutlineController()
        let id = UUID()
        let root = try JSONDocument.parse(text)
        controller.update(id: id, root: root, text: text, zoom: 1)
        let outline = controller.outlineView
        outline.expandItem(outline.item(atRow: 0))
        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        let height = outline.rowHeight
        controller.update(id: id, root: root, text: text, zoom: 2)
        #expect(outline.rowHeight > height)
        #expect(outline.numberOfRows == 3)
        #expect(outline.selectedRow == 1)
        // A new document starts collapsed again.
        controller.update(id: UUID(), root: root, text: text, zoom: 2)
        #expect(outline.numberOfRows == 2)
        #expect(outline.selectedRow == -1)
    }

    @Test func zoomKeepsTheTopRow() throws {
        let text = "[" + (0..<300).map(String.init).joined(separator: ",") + "]"
        let root = try JSONDocument.parse(text)
        let controller = JSONOutlineController()
        let id = UUID()
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        controller.update(id: id, root: root, text: text, zoom: 1)
        controller.scrollView.layoutSubtreeIfNeeded()
        let outline = controller.outlineView
        let clip = controller.scrollView.contentView
        func topRow() -> Int { outline.row(at: NSPoint(x: 1, y: clip.bounds.minY + clip.contentInsets.top + 1)) }
        #expect(topRow() == 0)
        clip.scroll(to: NSPoint(x: 0, y: outline.rect(ofRow: 120).minY - clip.contentInsets.top))
        #expect(topRow() == 120)
        controller.update(id: id, root: root, text: text, zoom: 2)
        #expect(topRow() == 120)
        controller.update(id: id, root: root, text: text, zoom: 0.5)
        #expect(topRow() == 120)
    }

    @Test func jsonOutlineInAHostingView() throws {
        let text = #"[1, 2, 3]"#
        let view = NSHostingView(rootView: JSONOutlineView(id: UUID(), root: try JSONDocument.parse(text), zoom: 1, text: text))
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        view.layoutSubtreeIfNeeded()
        let outline = try #require(findSubview(NSOutlineView.self, in: view))
        #expect(outline.numberOfRows == 3)
    }

    // MARK: CSV

    @Test func csvTableColumnsRowsAndTitles() throws {
        let table = CSVParser.parse("id,,name\n1,x,Ann\n2,y,Bob\n3,z,\"Line\nbreak\"\n", delimiter: ",")
        let controller = CSVTableController()
        controller.update(id: UUID(), table: table, zoom: 1)
        let tableView = controller.tableView
        #expect(tableView.numberOfRows == 3)
        #expect(tableView.tableColumns.count == 4, "row numbers plus three CSV columns")
        #expect(tableView.tableColumns.dropFirst().map(\.title) == ["id", "Column 2", "name"])
        for column in tableView.tableColumns.dropFirst() {
            #expect((40...360).contains(column.width))
        }
    }

    @Test func csvCopyIsTabSeparatedWithoutHeaderOrRowNumbers() {
        let table = CSVParser.parse("a,b\n1,2\n3,\"x\ty\"\n5,\"q\"\"\"\n", delimiter: ",")
        let controller = CSVTableController()
        controller.update(id: UUID(), table: table, zoom: 1)
        withPasteboard { pasteboard in
            #expect(!controller.copySelection(to: pasteboard))
            controller.tableView.selectRowIndexes(IndexSet([0, 1, 2]), byExtendingSelection: false)
            #expect(controller.copySelection(to: pasteboard))
            #expect(pasteboard.string(forType: .string) == "1\t2\n3\t\"x\ty\"\n5\tq\"")
            #expect(pasteboard.string(forType: .tabularText) == pasteboard.string(forType: .string))
        }
        #expect(CSVTableController.tsvField("\"quoted\"") == "\"\"\"quoted\"\"\"")
        #expect(CSVTableController.tsvField("two\nlines") == "\"two\nlines\"")
    }

    @Test func csvZoomScalesColumnsAndKeepsSelection() {
        let table = CSVParser.parse("a,b\n1,2\n3,4\n", delimiter: ",")
        let controller = CSVTableController()
        let id = UUID()
        controller.update(id: id, table: table, zoom: 1)
        let tableView = controller.tableView
        tableView.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        let width = tableView.tableColumns[1].width
        let height = tableView.rowHeight
        controller.update(id: id, table: table, zoom: 2)
        #expect(tableView.tableColumns[1].width > width)
        #expect(tableView.rowHeight > height)
        #expect(tableView.selectedRow == 1)
    }

    @Test func csvTableInAHostingView() throws {
        let table = CSVParser.parse("a,b\n1,2\n3,4\n", delimiter: ",")
        let view = NSHostingView(rootView: CSVTableView(id: UUID(), table: table, zoom: 1))
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        view.layoutSubtreeIfNeeded()
        let tableView = try #require(findSubview(NSTableView.self, in: view))
        #expect(tableView.numberOfRows == 2)
        #expect(tableView.tableColumns.count == 3)
    }

    @Test func firstRowStartsBelowTheHeader() throws {
        let table = CSVParser.parse("n\n" + (1...200).map(String.init).joined(separator: "\n"), delimiter: ",")
        let view = NSHostingView(rootView: CSVTableView(id: UUID(), table: table, zoom: 1))
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        view.layoutSubtreeIfNeeded()
        let tableView = try #require(findSubview(NSTableView.self, in: view))
        let clip = try #require(tableView.enclosingScrollView?.contentView)
        #expect(clip.contentInsets.top > 0, "the header is inset over the rows")
        #expect(tableView.row(at: NSPoint(x: 1, y: clip.bounds.minY + clip.contentInsets.top + 1)) == 0)
    }

    @Test func singleLineDisplay() {
        #expect(StructuredText.singleLine("a\r\nb\nc\rd") == "a⏎b⏎c⏎d")
        #expect(StructuredText.singleLine("t\tx\u{0}\u{7F}") == "t⇥x␀␡")
        #expect(StructuredText.singleLine(String(repeating: "é", count: 600)) == String(repeating: "é", count: 512) + "…")
        #expect(StructuredText.toolTip("") == nil)
    }
}
