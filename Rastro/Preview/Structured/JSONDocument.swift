import Foundation

/// One JSON value, with its children in file order. Values are what the outline shows; the
/// original text of any node is `sourceRange` in the parsed string.
struct JSONNode: Sendable, Identifiable {
    enum Kind: Sendable, Equatable { case object, array, string, number, bool, null }

    /// Unique within the document: values are numbered in the order they start (the root is 0).
    let id: Int
    /// The member name for object members; nil for array elements and the root.
    let key: String?
    /// The element index for array members.
    let index: Int?
    let kind: Kind
    /// String contents (unescaped), number text exactly as written, `true`, `false` or `null`;
    /// empty for objects and arrays.
    let value: String
    /// nil for scalars; members in file order for objects, duplicate names included.
    let children: [JSONNode]?
    /// UTF-16 range of this value in the parsed text, from its first to its last character.
    let sourceRange: NSRange

    var summary: String {
        switch kind {
        case .object:
            let count = children?.count ?? 0
            return count == 1 ? String(localized: "{1 key}") : String(localized: "{\(count) keys}")
        case .array:
            let count = children?.count ?? 0
            return count == 1 ? String(localized: "[1 item]") : String(localized: "[\(count) items]")
        case .string:
            return "\"" + value + "\""
        case .number, .bool, .null:
            return value
        }
    }
}

/// Where and why parsing stopped. `line` and `column` are 1-based; the column counts characters.
struct JSONParseError: Error, Sendable, Equatable {
    let message: String
    let line: Int
    let column: Int
    /// The JSON may be valid but goes past a size or nesting limit.
    var isLimit = false

    /// Thrown when the surrounding task is cancelled mid-parse.
    static let cancelled = JSONParseError(message: String(localized: "Cancelled."), line: 0, column: 0)
}

enum JSONDocument {
    struct Limits: Sendable {
        var maximumDepth = 256
        var maximumNodes = 250_000
        static let standard = Limits()
    }

    /// Strict RFC 8259 (no comments, no trailing commas, no NaN), any top-level value, a leading
    /// UTF-8 BOM character is skipped. Order-preserving. Iterative, so hostile nesting can't
    /// overflow the stack. Over the node limit -> a "too large" error. Checks `Task.isCancelled`.
    ///
    /// Lone surrogate escapes (`\uD800` without its pair) are valid RFC 8259 syntax but not text;
    /// they become U+FFFD.
    static func parse(_ text: String, limits: Limits = .standard) throws(JSONParseError) -> JSONNode {
        var text = text
        let result: Result<JSONNode, JSONParseError> = text.withUTF8 { bytes in
            var parser = JSONByteParser(bytes: bytes, limits: limits)
            do throws(JSONParseError) {
                return .success(try parser.parseDocument())
            } catch {
                return .failure(error)
            }
        }
        return try result.get()
    }
}

/// Parses UTF-8 bytes with an explicit stack of open containers instead of recursion.
private struct JSONByteParser {
    private struct Frame {
        let isObject: Bool
        let id: Int
        let key: String?
        let index: Int?
        let startUTF16: Int
        var children: [JSONNode] = []
    }

    private let bytes: UnsafeBufferPointer<UInt8>
    private let limits: JSONDocument.Limits
    private var position = 0
    private var nodeCount = 0
    private var stack: [Frame] = []
    // UTF-16 offsets are needed in increasing byte order, so one cursor converts them in a single pass.
    private var cursorByte = 0
    private var cursorUTF16 = 0

    init(bytes: UnsafeBufferPointer<UInt8>, limits: JSONDocument.Limits) {
        self.bytes = bytes
        self.limits = limits
    }

    mutating func parseDocument() throws(JSONParseError) -> JSONNode {
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { position = 3 }
        skipWhitespace()
        guard position < bytes.count else {
            throw error(String(localized: "The file is empty."), at: position)
        }

        var completed = try beginValue(key: nil, index: nil)
        while true {
            if let node = completed {
                guard !stack.isEmpty else {
                    skipWhitespace()
                    if position < bytes.count {
                        throw unexpected(String(localized: "Unexpected text after the JSON value."))
                    }
                    return node
                }
                stack[stack.count - 1].children.append(node)
                completed = try continueContainer()
            } else {
                completed = try openContainer()
            }
        }
    }

    // MARK: Containers

    /// Right after `{` or `[`: an empty container or its first member.
    private mutating func openContainer() throws(JSONParseError) -> JSONNode? {
        skipWhitespace()
        let isObject = stack[stack.count - 1].isObject
        let close: UInt8 = isObject ? UInt8(ascii: "}") : UInt8(ascii: "]")
        guard let byte = peek() else { throw endOfFile() }
        if byte == close {
            position += 1
            return finishContainer()
        }
        return isObject ? try beginMember() : try beginValue(key: nil, index: 0)
    }

    /// After a member: a comma and the next member, or the end of the container.
    private mutating func continueContainer() throws(JSONParseError) -> JSONNode? {
        skipWhitespace()
        let isObject = stack[stack.count - 1].isObject
        let close: UInt8 = isObject ? UInt8(ascii: "}") : UInt8(ascii: "]")
        guard let byte = peek() else { throw endOfFile() }
        if byte == close {
            position += 1
            return finishContainer()
        }
        guard byte == UInt8(ascii: ",") else {
            throw unexpected(isObject ? String(localized: "Expected “,” or “}”.") : String(localized: "Expected “,” or “]”."))
        }
        let comma = position
        position += 1
        skipWhitespace()
        if peek() == close {
            throw error(String(localized: "Trailing commas aren’t allowed in JSON."), at: comma)
        }
        if isObject { return try beginMember() }
        return try beginValue(key: nil, index: stack[stack.count - 1].children.count)
    }

    private mutating func beginMember() throws(JSONParseError) -> JSONNode? {
        guard let byte = peek() else { throw endOfFile() }
        guard byte == UInt8(ascii: "\"") else { throw unexpected(String(localized: "Expected a member name in double quotes.")) }
        let key = try parseString()
        skipWhitespace()
        guard peek() == UInt8(ascii: ":") else { throw unexpected(String(localized: "Expected “:” after the member name.")) }
        position += 1
        skipWhitespace()
        return try beginValue(key: key, index: nil)
    }

    private mutating func finishContainer() -> JSONNode {
        let frame = stack.removeLast()
        let end = utf16Offset(at: position)
        return JSONNode(id: frame.id, key: frame.key, index: frame.index, kind: frame.isObject ? .object : .array, value: "",
                        children: frame.children, sourceRange: NSRange(location: frame.startUTF16, length: end - frame.startUTF16))
    }

    // MARK: Values

    /// Returns a finished scalar, or nil after opening a container.
    private mutating func beginValue(key: String?, index: Int?) throws(JSONParseError) -> JSONNode? {
        guard let byte = peek() else { throw endOfFile() }
        let id = nodeCount
        nodeCount += 1
        if nodeCount > limits.maximumNodes {
            var tooLarge = error(String(localized: "Too large for the structured view: more than \(limits.maximumNodes) values."), at: position)
            tooLarge.isLimit = true
            throw tooLarge
        }
        if nodeCount & 0xFFF == 0, Task.isCancelled { throw .cancelled }

        let start = position
        let startUTF16 = utf16Offset(at: start)
        let kind: JSONNode.Kind
        let value: String
        switch byte {
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            guard stack.count < limits.maximumDepth else {
                var tooDeep = error(String(localized: "Nested deeper than \(limits.maximumDepth) levels."), at: start)
                tooDeep.isLimit = true
                throw tooDeep
            }
            position += 1
            stack.append(Frame(isObject: byte == UInt8(ascii: "{"), id: id, key: key, index: index, startUTF16: startUTF16))
            return nil
        case UInt8(ascii: "\""):
            kind = .string
            value = try parseString()
        case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"):
            try scanNumber()
            kind = .number
            value = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<position]), as: UTF8.self)
        case UInt8(ascii: "t"):
            try expectLiteral("true")
            (kind, value) = (.bool, "true")
        case UInt8(ascii: "f"):
            try expectLiteral("false")
            (kind, value) = (.bool, "false")
        case UInt8(ascii: "n"):
            try expectLiteral("null")
            (kind, value) = (.null, "null")
        default:
            throw unexpected(String(localized: "Expected a value."))
        }
        let end = utf16Offset(at: position)
        return JSONNode(id: id, key: key, index: index, kind: kind, value: value, children: nil,
                        sourceRange: NSRange(location: startUTF16, length: end - startUTF16))
    }

    private mutating func expectLiteral(_ literal: StaticString) throws(JSONParseError) {
        let start = position
        let count = literal.utf8CodeUnitCount
        guard bytes.count - position >= count else { throw error(String(localized: "Expected a value."), at: start) }
        let expected = UnsafeBufferPointer(start: literal.utf8Start, count: count)
        for offset in 0..<count where bytes[position + offset] != expected[offset] {
            throw error(String(localized: "Expected a value."), at: start)
        }
        position += count
    }

    /// `-? (0 | [1-9][0-9]*) (. [0-9]+)? ([eE] [+-]? [0-9]+)?`
    private mutating func scanNumber() throws(JSONParseError) {
        let start = position
        if peek() == UInt8(ascii: "-") { position += 1 }
        guard let first = peek(), isDigit(first) else { throw error(String(localized: "Invalid number."), at: start) }
        position += 1
        if first == UInt8(ascii: "0") {
            if let next = peek(), isDigit(next) { throw error(String(localized: "Invalid number: leading zeros aren’t allowed."), at: start) }
        } else {
            skipDigits()
        }
        if peek() == UInt8(ascii: ".") {
            position += 1
            guard let digit = peek(), isDigit(digit) else { throw error(String(localized: "Invalid number."), at: start) }
            skipDigits()
        }
        if let byte = peek(), byte == UInt8(ascii: "e") || byte == UInt8(ascii: "E") {
            position += 1
            if let sign = peek(), sign == UInt8(ascii: "+") || sign == UInt8(ascii: "-") { position += 1 }
            guard let digit = peek(), isDigit(digit) else { throw error(String(localized: "Invalid number."), at: start) }
            skipDigits()
        }
    }

    private mutating func skipDigits() {
        while position < bytes.count, isDigit(bytes[position]) { position += 1 }
    }

    private func isDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }

    /// Reads a string starting at its opening quote. Strings without escapes are decoded in one step.
    private mutating func parseString() throws(JSONParseError) -> String {
        let quote = position
        position += 1
        let contentStart = position
        while position < bytes.count {
            let byte = bytes[position]
            if byte == UInt8(ascii: "\"") {
                let text = String(decoding: UnsafeBufferPointer(rebasing: bytes[contentStart..<position]), as: UTF8.self)
                position += 1
                return text
            }
            if byte == UInt8(ascii: "\\") { break }
            if byte < 0x20 { throw controlCharacter() }
            position += 1
        }
        guard position < bytes.count else { throw error(String(localized: "Unterminated string."), at: quote) }

        var buffer = Array(UnsafeBufferPointer(rebasing: bytes[contentStart..<position]))
        while position < bytes.count {
            let byte = bytes[position]
            switch byte {
            case UInt8(ascii: "\""):
                position += 1
                return String(decoding: buffer, as: UTF8.self)
            case UInt8(ascii: "\\"):
                try appendEscape(to: &buffer)
            case 0..<0x20:
                throw controlCharacter()
            default:
                buffer.append(byte)
                position += 1
            }
        }
        throw error(String(localized: "Unterminated string."), at: quote)
    }

    private mutating func appendEscape(to buffer: inout [UInt8]) throws(JSONParseError) {
        let backslash = position
        guard position + 1 < bytes.count else { throw error(String(localized: "Unterminated string."), at: backslash) }
        let escaped = bytes[position + 1]
        position += 2
        switch escaped {
        case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): buffer.append(escaped)
        case UInt8(ascii: "b"): buffer.append(0x08)
        case UInt8(ascii: "f"): buffer.append(0x0C)
        case UInt8(ascii: "n"): buffer.append(0x0A)
        case UInt8(ascii: "r"): buffer.append(0x0D)
        case UInt8(ascii: "t"): buffer.append(0x09)
        case UInt8(ascii: "u"):
            guard let unit = readHex4(at: position) else {
                throw error(String(localized: "Invalid \\u escape: expected four hexadecimal digits."), at: backslash)
            }
            position += 4
            var scalar = Unicode.Scalar(unit)
            if (0xD800...0xDBFF).contains(unit), bytes.count - position >= 6,
               bytes[position] == UInt8(ascii: "\\"), bytes[position + 1] == UInt8(ascii: "u"),
               let low = readHex4(at: position + 2), (0xDC00...0xDFFF).contains(low) {
                scalar = Unicode.Scalar(0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(low) - 0xDC00))
                position += 6
            }
            UTF8.encode(scalar ?? "\u{FFFD}") { buffer.append($0) }
        default:
            throw error(String(localized: "Invalid escape sequence."), at: backslash)
        }
    }

    private func readHex4(at offset: Int) -> UInt16? {
        guard bytes.count - offset >= 4 else { return nil }
        var value: UInt16 = 0
        for index in offset..<offset + 4 {
            let byte = bytes[index]
            let digit: UInt8
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = byte - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = byte - UInt8(ascii: "a") + 10
            case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = byte - UInt8(ascii: "A") + 10
            default: return nil
            }
            value = value << 4 | UInt16(digit)
        }
        return value
    }

    // MARK: Scanning

    private func peek() -> UInt8? {
        position < bytes.count ? bytes[position] : nil
    }

    private mutating func skipWhitespace() {
        while position < bytes.count {
            switch bytes[position] {
            case 0x20, 0x09, 0x0A, 0x0D: position += 1
            default: return
            }
        }
    }

    /// UTF-16 length of the text before `byte`: every byte that starts a character counts one
    /// unit, and four-byte sequences (outside the BMP) count one more.
    private mutating func utf16Offset(at byte: Int) -> Int {
        if byte < cursorByte {
            cursorByte = 0
            cursorUTF16 = 0
        }
        while cursorByte < byte {
            let value = bytes[cursorByte]
            if value & 0xC0 != 0x80 { cursorUTF16 += 1 }
            if value >= 0xF0 { cursorUTF16 += 1 }
            cursorByte += 1
        }
        return cursorUTF16
    }

    // MARK: Errors

    private func endOfFile() -> JSONParseError {
        error(String(localized: "Unexpected end of file."), at: bytes.count)
    }

    private func controlCharacter() -> JSONParseError {
        error(String(localized: "Control characters must be escaped in strings."), at: position)
    }

    /// `message`, unless the unexpected text is a comment, which gets a message of its own.
    private func unexpected(_ message: String) -> JSONParseError {
        if bytes.count - position >= 2, bytes[position] == UInt8(ascii: "/"),
           bytes[position + 1] == UInt8(ascii: "/") || bytes[position + 1] == UInt8(ascii: "*") {
            return error(String(localized: "Comments aren’t allowed in JSON."), at: position)
        }
        return error(message, at: position)
    }

    private func error(_ message: String, at offset: Int) -> JSONParseError {
        let offset = min(offset, bytes.count)
        var line = 1
        var lineStart = bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF && offset >= 3 ? 3 : 0
        var index = lineStart
        while index < offset {
            let byte = bytes[index]
            if byte == 0x0A || (byte == 0x0D && (index + 1 >= bytes.count || bytes[index + 1] != 0x0A)) {
                line += 1
                lineStart = index + 1
            }
            index += 1
        }
        let column = String(decoding: UnsafeBufferPointer(rebasing: bytes[lineStart..<offset]), as: UTF8.self).count + 1
        return JSONParseError(message: message, line: line, column: column)
    }
}
