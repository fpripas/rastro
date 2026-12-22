import Foundation

/// Decodes bytes for display without changing the file. Detects binary content.
enum TextDecoder {
    struct Decoded: Equatable, Sendable {
        let text: String
        let encodingName: String
    }

    /// Bytes inspected to decide whether a file is binary.
    static let sniffLength = 8 * 1024

    // UTF-32 LE starts with the same two bytes as UTF-16 LE, so match it first.
    private static let wideEncodings: [(mark: [UInt8], encoding: String.Encoding, name: String)] = [
        ([0xFF, 0xFE, 0x00, 0x00], .utf32LittleEndian, "UTF-32 LE"),
        ([0x00, 0x00, 0xFE, 0xFF], .utf32BigEndian, "UTF-32 BE"),
        ([0xFF, 0xFE], .utf16LittleEndian, "UTF-16 LE"),
        ([0xFE, 0xFF], .utf16BigEndian, "UTF-16 BE"),
    ]

    static func looksBinary(_ data: Data) -> Bool {
        let sample = data.prefix(sniffLength)
        guard !sample.isEmpty else { return false }
        var control = 0
        for byte in sample {
            if byte == 0 { return true }
            if byte < 0x09 || (byte > 0x0D && byte < 0x20 && byte != 0x1B) || byte == 0x7F { control += 1 }
        }
        return control * 10 > sample.count
    }

    /// A bounded sample can contain NULs because it is wide Unicode text. The full read
    /// still has to decode successfully.
    static func sniffIsBinary(_ data: Data) -> Bool {
        looksBinary(data) && !wideEncodings.contains { data.starts(with: $0.mark) }
    }

    /// Returns nil for binary data. `isTruncated` allows an incomplete trailing character.
    static func decode(_ data: Data, isTruncated: Bool = false) -> Decoded? {
        let head = [UInt8](data.prefix(4))
        if head.starts(with: [0xEF, 0xBB, 0xBF]), let text = utf8(data.dropFirst(3), isTruncated: isTruncated) {
            return Decoded(text: text, encodingName: "UTF-8 (BOM)")
        }
        for format in wideEncodings where head.starts(with: format.mark) {
            let unit = format.mark.count
            let payload = data.dropFirst(unit)
            let usable = payload.prefix(payload.count - payload.count % unit)
            if let text = String(data: usable, encoding: format.encoding) {
                return Decoded(text: text, encodingName: format.name)
            }
        }
        if looksBinary(data) { return nil }
        if let text = utf8(data, isTruncated: isTruncated) {
            return Decoded(text: text, encodingName: "UTF-8")
        }
        if let text = String(data: data, encoding: .windowsCP1252) {
            return Decoded(text: text, encodingName: "Western (Windows Latin 1)")
        }
        if let text = String(data: data, encoding: .isoLatin1) {
            return Decoded(text: text, encodingName: "Western (ISO Latin 1)")
        }
        return nil
    }

    private static func utf8(_ data: Data, isTruncated: Bool) -> String? {
        if let text = String(data: data, encoding: .utf8) { return text }
        guard isTruncated else { return nil }
        // A read limit can split a multi-byte character; drop at most 3 trailing bytes.
        for drop in 1...3 where data.count > drop {
            if let text = String(data: data.dropLast(drop), encoding: .utf8) { return text }
        }
        return nil
    }

    /// UTF-16 offsets where each line starts. CRLF, LF and lone CR each end a line,
    /// matching how the text view lays out paragraphs.
    static func lineStarts(of text: String) -> [Int] {
        var starts = [0]
        let units = Array(text.utf16)
        var index = 0
        while index < units.count {
            let unit = units[index]
            if unit == 0x0A {
                starts.append(index + 1)
            } else if unit == 0x0D {
                if index + 1 < units.count, units[index + 1] == 0x0A {
                    index += 1
                }
                starts.append(index + 1)
            }
            index += 1
        }
        return starts
    }
}
