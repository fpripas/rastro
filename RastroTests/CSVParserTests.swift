import Foundation
import Testing
@testable import Rastro

struct CSVParserTests {
    private func parse(_ text: String, _ delimiter: Character = ",", limits: CSVParser.Limits = .standard) -> CSVTable {
        CSVParser.parse(text, delimiter: delimiter, limits: limits)
    }

    @Test func headerAndRows() {
        let table = parse("a,b,c\n1,2,3\n4,5,6\n")
        #expect(table == CSVTable(header: ["a", "b", "c"], rows: [["1", "2", "3"], ["4", "5", "6"]], columnCount: 3, isTruncated: false))
    }

    @Test func quotedFieldsAndEscapedQuotes() {
        let table = parse("\"a,1\",\"b \"\"quoted\"\"\",c,\"\"\n")
        #expect(table.header == ["a,1", "b \"quoted\"", "c", ""])
        #expect(table.rows.isEmpty)
    }

    @Test func newlinesInsideQuotesAreKept() {
        let table = parse("name,note\nx,\"line1\nline2\"\ny,\"cr\rline\"\nz,\"crlf\r\nline\",\n")
        #expect(table.rows.map { $0[1] } == ["line1\nline2", "cr\rline", "crlf\r\nline"])
        #expect(table.rows.map { $0[0] } == ["x", "y", "z"])
        #expect(table.columnCount == 3)
    }

    @Test func crlfAndCRRecordSeparators() {
        #expect(parse("a,b\r\n1,2\r\n3,4").rows == [["1", "2"], ["3", "4"]])
        #expect(parse("a,b\r1,2\r").rows == [["1", "2"]])
        #expect(parse("a,b\n1,2\r\n3,4\r5,6\n").rows.count == 3)
    }

    @Test func raggedRowsArePadded() {
        let table = parse("a,b,c\n1\n1,2,3,4\n")
        #expect(table.columnCount == 4)
        #expect(table.header == ["a", "b", "c", ""])
        #expect(table.rows == [["1", "", "", ""], ["1", "2", "3", "4"]])
        #expect(!table.isTruncated)
    }

    @Test func trailingNewlineAddsNoRow() {
        #expect(parse("a\n1\n").rows == [["1"]])
        #expect(parse("a\n1").rows == [["1"]])
        #expect(parse("a\r\n1\r\n").rows == [["1"]])
        // A blank line is a record of one empty field; only the final newline is dropped.
        #expect(parse("a\n1\n\n").rows == [["1"], [""]])
        #expect(parse("a\n\n1\n").rows == [[""], ["1"]])
    }

    @Test func emptyFields() {
        let table = parse(",,\n,x,\n")
        #expect(table.header == ["", "", ""])
        #expect(table.rows == [["", "x", ""]])
    }

    @Test func emptyText() {
        #expect(parse("") == CSVTable(header: [], rows: [], columnCount: 0, isTruncated: false))
        #expect(parse("\u{FEFF}") == CSVTable(header: [], rows: [], columnCount: 0, isTruncated: false))
    }

    @Test func strayQuotes() {
        // A quote in the middle of an unquoted field is literal.
        #expect(parse("ab\"c,d\"\n").header == ["ab\"c", "d\""])
        // Text after a closing quote stays part of the field.
        #expect(parse("\"ab\"c,d\n").header == ["abc", "d"])
        // An unterminated quoted field runs to the end.
        #expect(parse("a,\"bc\nde").header == ["a", "bc\nde"])
        // Spaces before a quote make the field unquoted.
        #expect(parse("a, \"b\"\n").header == ["a", " \"b\""])
    }

    @Test func unicodeAndByteOrderMark() {
        let table = parse("\u{FEFF}名前,値\n😀,é\n👨‍👩‍👧,\"中,文\"\n")
        #expect(table.header == ["名前", "値"])
        #expect(table.rows == [["😀", "é"], ["👨‍👩‍👧", "中,文"]])
    }

    @Test func otherDelimiters() {
        #expect(parse("a\tb\n1\t\"2\t3\"\n", "\t").rows == [["1", "2\t3"]])
        #expect(parse("a;b\n1,5;2,25\n", ";").rows == [["1,5", "2,25"]])
        #expect(parse("a¦b\n1¦2\n", "¦").rows == [["1", "2"]])
    }

    @Test func delimiterFromExtension() {
        #expect(CSVParser.delimiter(for: URL(filePath: "/t/data.tsv"), sample: "a,b,c") == "\t")
        #expect(CSVParser.delimiter(for: URL(filePath: "/t/data.TAB"), sample: "") == "\t")
        #expect(CSVParser.delimiter(for: URL(filePath: "/t/data.txt"), sample: "a,b") == nil)
        #expect(CSVParser.delimiter(for: URL(filePath: "/t/data.json"), sample: "a;b") == nil)
        #expect(CSVParser.delimiter(for: URL(filePath: "/t/data"), sample: "a;b") == nil)
    }

    @Test(arguments: [
        ("a,b,c\n1,2,3\n", ","),
        ("name;price\nfoo;1,5\nbar;2,25\n", ";"),
        ("a;b;c\n1;2\n3;4;5\n", ";"),
        ("a\tb\n1\t2\n", "\t"),
        ("\"x;y\";2\n\"z;w\";3\n", ";"),
        ("\"a;b;c\",d\n\"e;f\",g\n", ","),
        ("\"a\nb;c\",d\n", ","),
        ("a,b;c\n1,2;3\n", ","),
        ("single\nvalue\n", ","),
        ("", ","),
        ("a;b;c", ";"),
        ("a;b\n1;2\n3;4,5,6,7", ";"),
    ] as [(String, Character)])
    func sniffingCSV(sample: String, expected: Character) {
        #expect(CSVParser.delimiter(for: URL(filePath: "/t/data.csv"), sample: Substring(sample)) == expected)
    }

    @Test func rowLimit() {
        let text = "h\n" + (1...10).map(String.init).joined(separator: "\n")
        let limited = parse(text, limits: .init(maximumRows: 3))
        #expect(limited.rows == [["1"], ["2"], ["3"]])
        #expect(limited.isTruncated)
        let exact = parse("h\n1\n2\n3\n", limits: .init(maximumRows: 3))
        #expect(exact.rows.count == 3)
        #expect(!exact.isTruncated)
    }

    @Test func columnLimit() {
        let table = parse("a,b,c,d\n1,2,3,4\n5\n", limits: .init(maximumColumns: 2))
        #expect(table.columnCount == 2)
        #expect(table.header == ["a", "b"])
        #expect(table.rows == [["1", "2"], ["5", ""]])
        #expect(table.isTruncated)
    }

    @Test func cellLimitBoundsPadding() {
        let table = parse("a,b,c\n1\n2\n3\n4\n", limits: .init(maximumCells: 9))
        #expect(table.rows == [["1", "", ""], ["2", "", ""]])
        #expect(table.isTruncated)
    }

    @Test func cancellationStopsEarly() async {
        let text = "h\n" + String(repeating: "1,2,3\n", count: 50_000)
        let task = Task.detached { () -> CSVTable in
            while !Task.isCancelled { await Task.yield() }
            return CSVParser.parse(text, delimiter: ",")
        }
        task.cancel()
        let table = await task.value
        #expect(table.isTruncated)
        #expect(table.rows.count < 50_000)
    }
}
