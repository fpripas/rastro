import Foundation

/// YAML front matter at the top of a Markdown file, between `---` lines, as used by static site
/// generators and agent skills. It is shown as a key and value table instead of being read as
/// Markdown, where its closing `---` would turn the lines above it into a heading.
///
/// Only what a reader needs is understood: top-level keys with plain, quoted, block (`|`, `>`)
/// or list values. Anything nested is shown as written. Nothing in it is run or loaded.
struct MarkdownFrontMatter: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        let key: String
        /// Line breaks are "\n".
        let value: String
    }

    let entries: [Entry]

    /// Longer blocks are left to Markdown, so a stray `---` can't hide a large part of a document.
    static let maximumLines = 500

    /// The front matter at the start of `source`, if any, and the Markdown after it.
    ///
    /// Front matter starts on the first line with `---` and ends at the next `---` or `...` line.
    /// Lines that don't read as top-level `key: value` pairs mean it isn't front matter, and the
    /// whole source is returned as Markdown.
    static func split(_ source: String) -> (frontMatter: MarkdownFrontMatter?, body: Substring) {
        var text = source[...]
        if text.first == "\u{FEFF}" { text = text.dropFirst() }
        guard let opening = line(in: text, from: text.startIndex), isDelimiter(opening.text, closing: false) else {
            return (nil, source[...])
        }
        var lines: [Substring] = []
        var position = opening.next
        while position < text.endIndex, lines.count <= maximumLines, let current = line(in: text, from: position) {
            if isDelimiter(current.text, closing: true) {
                guard let entries = entries(lines) else { break }
                return (MarkdownFrontMatter(entries: entries), text[current.next...])
            }
            lines.append(current.text)
            position = current.next
        }
        return (nil, source[...])
    }

    private static func line(in text: Substring, from start: Substring.Index) -> (text: Substring, next: Substring.Index)? {
        guard start < text.endIndex else { return nil }
        // "\r\n" is a single Character, so this finds either line ending.
        guard let end = text[start...].firstIndex(where: \.isNewline) else { return (text[start...], text.endIndex) }
        return (text[start..<end], text.index(after: end))
    }

    private static func isDelimiter(_ line: Substring, closing: Bool) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed == "---" || (closing && trimmed == "...")
    }

    /// Top-level keys with their values, or nil when a line doesn't fit.
    static func entries(_ lines: [Substring]) -> [Entry]? {
        var pending: [(key: String, head: String, rest: [Substring])] = []
        for line in lines {
            let isIndented = line.first == " " || line.first == "\t"
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || isIndented || trimmed == "-" || trimmed.hasPrefix("- ") {
                // A value continued from the key above: indented lines, list items, or a blank
                // line inside a block value.
                guard !pending.isEmpty else {
                    if trimmed.isEmpty { continue }
                    return nil
                }
                pending[pending.count - 1].rest.append(line)
                continue
            }
            if trimmed.hasPrefix("#") { continue }
            guard let colon = keyColon(in: line) else { return nil }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { return nil }
            let head = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            pending.append((unquote(key), head, []))
        }
        guard !pending.isEmpty else { return nil }
        return pending.map { Entry(key: $0.key, value: value(head: $0.head, rest: $0.rest)) }
    }

    /// The colon that ends a key: followed by a space or the end of the line.
    private static func keyColon(in line: Substring) -> Substring.Index? {
        var index = line.startIndex
        var quote: Character?
        while index < line.endIndex {
            let character = line[index]
            if let open = quote {
                if character == open { quote = nil }
            } else if index == line.startIndex, character == "\"" || character == "'" {
                quote = character
            } else if character == ":" {
                let next = line.index(after: index)
                if next == line.endIndex || line[next] == " " || line[next] == "\t" { return index }
            }
            index = line.index(after: index)
        }
        return nil
    }

    private static func value(head: String, rest: [Substring]) -> String {
        var lines = rest
        while let last = lines.last, last.allSatisfy(\.isWhitespace) { lines.removeLast() }

        // `|` keeps line breaks and `>` folds them; both may carry chomping or indent indicators.
        if let indicator = head.first, indicator == "|" || indicator == ">",
           head.dropFirst().allSatisfy({ $0 == "-" || $0 == "+" || $0.isNumber }) {
            let body = outdented(lines)
            return indicator == "|" ? body.joined(separator: "\n") : folded(body)
        }
        if lines.isEmpty { return scalar(head) }

        let items = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if head.isEmpty, items.allSatisfy({ $0 == "-" || $0.hasPrefix("- ") }) {
            return items.map { scalar(String($0.dropFirst()).trimmingCharacters(in: .whitespaces)) }.joined(separator: ", ")
        }
        if head.isEmpty {
            // A nested mapping or list: shown as written, without the shared indentation.
            return outdented(lines).joined(separator: "\n")
        }
        // A plain value carried over several lines reads as one line.
        return scalar(([head] + items).joined(separator: " "))
    }

    /// A single value: quotes removed, and a `[a, b]` list written out.
    private static func scalar(_ text: String) -> String {
        if text.count >= 2, text.first == "[", text.last == "]" {
            return text.dropFirst().dropLast()
                .split(separator: ",")
                .map { unquote($0.trimmingCharacters(in: .whitespaces)) }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
        }
        return unquote(text)
    }

    private static func unquote(_ text: String) -> String {
        guard text.count >= 2, let first = text.first, first == "\"" || first == "'", text.last == first else { return text }
        let inner = String(text.dropFirst().dropLast())
        if first == "'" { return inner.replacingOccurrences(of: "''", with: "'") }
        return inner.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\n", with: "\n")
    }

    private static func outdented(_ lines: [Substring]) -> [String] {
        let indents = lines.filter { !$0.allSatisfy(\.isWhitespace) }.map { $0.prefix { $0 == " " || $0 == "\t" }.count }
        let shared = indents.min() ?? 0
        return lines.map { String($0.dropFirst(min(shared, $0.prefix { $0 == " " || $0 == "\t" }.count))) }
    }

    /// `>` values: lines joined with spaces, blank lines kept as breaks.
    private static func folded(_ lines: [String]) -> String {
        var paragraphs: [[String]] = [[]]
        for line in lines {
            if line.allSatisfy(\.isWhitespace) {
                paragraphs.append([])
            } else {
                paragraphs[paragraphs.count - 1].append(line.trimmingCharacters(in: .whitespaces))
            }
        }
        return paragraphs.map { $0.joined(separator: " ") }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
