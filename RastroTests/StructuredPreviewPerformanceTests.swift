import XCTest
@testable import Rastro

/// Baselines, not promises. Run in Release on documented hardware before quoting numbers.
final class StructuredPreviewPerformanceTests: XCTestCase {
    static let targetBytes = 2 * 1024 * 1024

    /// About 2 MB of JSON: an array of small records with strings, numbers, escapes and nesting.
    static let json: String = {
        var parts: [String] = []
        var size = 2
        var index = 0
        while size < targetBytes {
            let record = """
            {"id": \(index), "name": "Item \(index)", "price": \(index % 1000).25, "active": \(index % 2 == 0), \
            "tags": ["alpha", "beta", "\\u00e9t\\u00e9"], "owner": {"name": "Ann \\"A\\" Example", "email": null}, \
            "note": "Line one\\nLine two, with commas: 1, 2, 3"}
            """
            parts.append(record)
            size += record.utf8.count + 2
            index += 1
        }
        return "[" + parts.joined(separator: ",\n") + "]"
    }()

    /// About 2 MB of CSV: quoted fields, escaped quotes and embedded newlines in some rows.
    static let csv: String = {
        var lines = ["id,name,price,date,description,notes"]
        var size = lines[0].utf8.count
        var index = 0
        while size < targetBytes {
            let notes = index % 10 == 0 ? "\"multi\nline \"\"quoted\"\" note\"" : "plain note"
            let line = "\(index),\"Name, \(index)\",\(index % 1000).50,2024-01-\(index % 28 + 1),Some ordinary descriptive text,\(notes)"
            lines.append(line)
            size += line.utf8.count + 1
            index += 1
        }
        return lines.joined(separator: "\n") + "\n"
    }()

    func testParsingTwoMegabytesOfJSON() throws {
        let text = Self.json
        XCTAssertGreaterThanOrEqual(text.utf8.count, Self.targetBytes)
        measure(metrics: [XCTClockMetric()]) {
            let root = try? JSONDocument.parse(text)
            XCTAssertGreaterThan(root?.children?.count ?? 0, 5_000)
        }
    }

    func testParsingTwoMegabytesOfCSV() throws {
        let text = Self.csv
        XCTAssertGreaterThanOrEqual(text.utf8.count, Self.targetBytes)
        measure(metrics: [XCTClockMetric()]) {
            let table = CSVParser.parse(text, delimiter: ",")
            XCTAssertGreaterThan(table.rows.count, 20_000)
            XCTAssertFalse(table.isTruncated)
        }
    }
}
