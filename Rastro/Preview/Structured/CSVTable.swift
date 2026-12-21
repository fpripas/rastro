import Foundation

/// A parsed CSV or TSV file. The first record is the header; every record is padded to `columnCount`.
struct CSVTable: Sendable, Equatable {
    /// The first record, padded to `columnCount`.
    let header: [String]
    /// The remaining records, each padded to `columnCount`.
    let rows: [[String]]
    let columnCount: Int
    /// Parsing stopped at a row, column or cell limit (or was cancelled).
    let isTruncated: Bool
}

enum CSVParser {
    struct Limits: Sendable {
        var maximumRows = 200_000
        var maximumColumns = 1_000
        /// Header and rows times `columnCount`, after padding, so one wide row can't turn a long
        /// file of short rows into millions of empty cells.
        var maximumCells = 4_000_000
        static let standard = Limits()
    }

    /// RFC 4180: quoted fields, `""` escapes, delimiters and CR, LF or CRLF newlines inside quotes.
    /// Ragged rows are padded, a trailing newline doesn't add an empty row, a quote in the middle
    /// of an unquoted field is kept literally, and text after a closing quote is kept as part of
    /// the field. A leading byte order mark is skipped. Checks `Task.isCancelled`.
    static func parse(_ text: String, delimiter: Character, limits: Limits = .standard) -> CSVTable {
        var text = text
        let delimiterBytes = Array(String(delimiter).utf8)
        return text.withUTF8 { bytes in
            var reader = CSVByteReader(bytes: bytes, delimiter: delimiterBytes, limits: limits)
            return reader.read()
        }
    }

    /// Tab for .tsv and .tab. For .csv, a comma unless the first lines (outside quotes) clearly use
    /// semicolons (European CSV) or tabs consistently. nil for other extensions.
    static func delimiter(for url: URL, sample: Substring) -> Character? {
        switch url.pathExtension.lowercased() {
        case "tsv", "tab": "\t"
        case "csv": sniffDelimiter(sample)
        default: nil
        }
    }

    private struct LineCounts {
        var commas = 0
        var semicolons = 0
        var tabs = 0
    }

    static let sniffedLineLimit = 20
    static let sniffedByteLimit = 64 * 1024

    private static func sniffDelimiter(_ sample: Substring) -> Character {
        var lines: [LineCounts] = []
        var current = LineCounts()
        var hasContent = false
        var inQuotes = false
        var atFieldStart = true
        for byte in sample.utf8.prefix(sniffedByteLimit) {
            if inQuotes {
                if byte == UInt8(ascii: "\"") { inQuotes = false }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""):
                // A quote opens a quoted field only at the start of a field; elsewhere it is literal.
                // A doubled quote inside a quoted field closes and reopens it, which nets out.
                if atFieldStart { inQuotes = true }
                hasContent = true
                atFieldStart = false
            case UInt8(ascii: ","), UInt8(ascii: ";"), UInt8(ascii: "\t"):
                if byte == UInt8(ascii: ",") { current.commas += 1 }
                if byte == UInt8(ascii: ";") { current.semicolons += 1 }
                if byte == UInt8(ascii: "\t") { current.tabs += 1 }
                hasContent = true
                atFieldStart = true
            case 0x0A, 0x0D:
                if hasContent { lines.append(current) }
                current = LineCounts()
                hasContent = false
                atFieldStart = true
            default:
                hasContent = true
                atFieldStart = false
            }
            if lines.count == sniffedLineLimit { break }
        }
        // The last line may be cut off by the sample; use it only when it is the only one.
        if lines.isEmpty, hasContent { lines.append(current) }

        func consistent(_ counts: [Int]) -> Bool {
            guard let first = counts.first, first > 0 else { return false }
            return counts.allSatisfy { $0 == first }
        }
        func dominant(_ counts: [Int]) -> Bool {
            !counts.isEmpty && counts.allSatisfy { $0 > 0 } && counts.reduce(0, +) > lines.reduce(0) { $0 + $1.commas }
        }
        let commas = lines.map(\.commas), semicolons = lines.map(\.semicolons), tabs = lines.map(\.tabs)
        if consistent(commas) { return "," }
        if consistent(semicolons) { return ";" }
        if consistent(tabs) { return "\t" }
        if dominant(semicolons) { return ";" }
        if dominant(tabs) { return "\t" }
        return ","
    }
}

/// Reads records from UTF-8 bytes. Fields without quotes are decoded straight from the input.
private struct CSVByteReader {
    private let bytes: UnsafeBufferPointer<UInt8>
    private let delimiter: [UInt8]
    private let limits: CSVParser.Limits
    private var position = 0
    private var scratch: [UInt8] = []

    init(bytes: UnsafeBufferPointer<UInt8>, delimiter: [UInt8], limits: CSVParser.Limits) {
        self.bytes = bytes
        self.delimiter = delimiter.isEmpty ? [UInt8(ascii: ",")] : delimiter
        self.limits = limits
    }

    mutating func read() -> CSVTable {
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { position = 3 }
        let maximumColumns = max(1, limits.maximumColumns)
        var records: [[String]] = []
        var isTruncated = false
        var columnCount = 0
        while position < bytes.count {
            // records holds the header too, so this allows maximumRows data rows.
            if records.count > max(0, limits.maximumRows) {
                isTruncated = true
                break
            }
            if records.count & 0x3FF == 0x3FF, Task.isCancelled {
                isTruncated = true
                break
            }
            let (record, wasCut) = readRecord(maximumColumns: maximumColumns)
            if wasCut { isTruncated = true }
            columnCount = max(columnCount, record.count)
            records.append(record)
        }

        if columnCount > 0 {
            let allowedRecords = max(1, limits.maximumCells / columnCount)
            if records.count > allowedRecords {
                records.removeLast(records.count - allowedRecords)
                isTruncated = true
            }
        }
        for index in records.indices where records[index].count < columnCount {
            records[index].append(contentsOf: repeatElement("", count: columnCount - records[index].count))
        }
        let header = records.first ?? []
        let rows = records.isEmpty ? [] : Array(records.dropFirst())
        return CSVTable(header: header, rows: rows, columnCount: columnCount, isTruncated: isTruncated)
    }

    /// Reads one record and the newline that ends it. Fields past the column limit are skipped.
    private mutating func readRecord(maximumColumns: Int) -> (record: [String], wasCut: Bool) {
        var record: [String] = []
        var wasCut = false
        while true {
            let isQuoted = position < bytes.count && bytes[position] == UInt8(ascii: "\"")
            if record.count < maximumColumns {
                record.append(isQuoted ? readQuotedField() : readUnquotedField())
            } else {
                wasCut = true
                _ = isQuoted ? readQuotedField() : readUnquotedField()
            }
            guard position < bytes.count else { break }
            if isDelimiter(at: position) {
                position += delimiter.count
                continue
            }
            // A newline: CR, LF or CRLF.
            if bytes[position] == 0x0D { position += 1 }
            if position < bytes.count, bytes[position] == 0x0A { position += 1 }
            break
        }
        return (record, wasCut)
    }

    /// Up to the next delimiter or newline. Quotes are literal here.
    private mutating func readUnquotedField() -> String {
        let start = position
        skipToFieldEnd()
        return String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<position]), as: UTF8.self)
    }

    /// From an opening quote to its closing quote; `""` is one quote. Anything between the closing
    /// quote and the next delimiter is kept. An unterminated field runs to the end of the text.
    private mutating func readQuotedField() -> String {
        position += 1
        var start = position
        scratch.removeAll(keepingCapacity: true)
        var usesScratch = false
        while position < bytes.count {
            guard bytes[position] == UInt8(ascii: "\"") else {
                position += 1
                continue
            }
            if position + 1 < bytes.count, bytes[position + 1] == UInt8(ascii: "\"") {
                scratch.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[start...position]))
                usesScratch = true
                position += 2
                start = position
                continue
            }
            let end = position
            position += 1
            let trailingStart = position
            skipToFieldEnd()
            if !usesScratch, trailingStart == position {
                return String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<end]), as: UTF8.self)
            }
            scratch.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[start..<end]))
            scratch.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[trailingStart..<position]))
            return String(decoding: scratch, as: UTF8.self)
        }
        scratch.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[start..<position]))
        return String(decoding: scratch, as: UTF8.self)
    }

    private mutating func skipToFieldEnd() {
        let first = delimiter[0]
        while position < bytes.count {
            let byte = bytes[position]
            if byte == 0x0A || byte == 0x0D { return }
            if byte == first, isDelimiter(at: position) { return }
            position += 1
        }
    }

    private func isDelimiter(at offset: Int) -> Bool {
        guard bytes.count - offset >= delimiter.count else { return false }
        for index in delimiter.indices where bytes[offset + index] != delimiter[index] { return false }
        return true
    }
}
