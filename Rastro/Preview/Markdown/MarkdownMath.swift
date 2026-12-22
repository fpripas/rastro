import Foundation

/// Math found in Markdown source before it is parsed.
///
/// Markdown would otherwise read `_` and `*` inside formulas as emphasis and drop backslashes, so
/// every formula is swapped for a code span holding a marker. Code spans are atomic for the parser,
/// and the block builder turns the marker back into the formula.
struct MarkdownMathExtraction: Sendable {
    struct Formula: Sendable, Equatable {
        let source: String
        /// `$$…$$`: shown on its own line when it is alone in its paragraph.
        let isDisplay: Bool
    }

    /// The Markdown to parse, with each formula replaced by a marker code span.
    let source: String
    let formulas: [Formula]
    /// Unique to this document, so a marker can't be confused with the document's own text.
    let token: String

    /// The formula a code span stands for, if it is one of this extraction's markers.
    func formula(forCode code: String) -> Formula? {
        guard code.hasPrefix(token), let index = Int(code.dropFirst(token.count)), formulas.indices.contains(index) else { return nil }
        return formulas[index]
    }

    /// Finds `$$…$$`, `` $`…`$ `` and `$…$` outside code. A single `$` opens only when followed by a
    /// non-space and closes only after a non-space and before a non-digit, so prices like "$5 and
    /// $10" stay text. `\$` is a literal dollar sign.
    static func extract(_ markdown: String) -> MarkdownMathExtraction {
        var token = "RASTROMATH" + String(UInt32.random(in: .min ... .max), radix: 36) + "X"
        while markdown.contains(token) { token += "X" }

        guard markdown.contains("$") else {
            return MarkdownMathExtraction(source: markdown, formulas: [], token: token)
        }
        let chars = Array(markdown.unicodeScalars)
        var output = String.UnicodeScalarView()
        output.reserveCapacity(chars.count)
        var formulas: [Formula] = []
        var index = 0
        var atLineStart = true
        var fence: (marker: Unicode.Scalar, length: Int)?

        func marker(for formula: Formula) -> String {
            formulas.append(formula)
            return "`" + token + String(formulas.count - 1) + "`"
        }

        func append(_ text: String) { output.append(contentsOf: text.unicodeScalars) }

        while index < chars.count {
            let c = chars[index]

            if atLineStart {
                // Fenced code blocks are copied as they are.
                var probe = index
                var spaces = 0
                while probe < chars.count, chars[probe] == " ", spaces < 4 { probe += 1; spaces += 1 }
                if spaces < 4, probe < chars.count, chars[probe] == "`" || chars[probe] == "~" {
                    let fenceChar = chars[probe]
                    var run = 0
                    while probe + run < chars.count, chars[probe + run] == fenceChar { run += 1 }
                    if run >= 3 {
                        if let open = fence {
                            if open.marker == fenceChar, run >= open.length {
                                var end = probe + run
                                while end < chars.count, chars[end] == " " || chars[end] == "\t" || chars[end] == "\r" {
                                    end += 1
                                }
                                if end == chars.count || chars[end] == "\n" {
                                    // Copy the entire closing line before resuming inline scanning.
                                    if end < chars.count { end += 1 }
                                    output.append(contentsOf: chars[index..<end])
                                    index = end
                                    fence = nil
                                    continue
                                }
                            }
                        } else {
                            fence = (fenceChar, run)
                        }
                    }
                }
            }

            if fence != nil {
                output.append(c)
                atLineStart = c == "\n"
                index += 1
                continue
            }
            atLineStart = c == "\n"

            switch c {
            case "\\":
                output.append(c)
                if index + 1 < chars.count {
                    output.append(chars[index + 1])
                    atLineStart = chars[index + 1] == "\n"
                    index += 2
                } else {
                    index += 1
                }
            case "`":
                // A code span: copy through the closing run of the same length.
                var run = 0
                while index + run < chars.count, chars[index + run] == "`" { run += 1 }
                if let close = closingBackticks(chars, from: index + run, length: run) {
                    output.append(contentsOf: chars[index..<(close + run)])
                    index = close + run
                } else {
                    output.append(contentsOf: chars[index..<(index + run)])
                    index += run
                }
            case "$":
                if index + 1 < chars.count, chars[index + 1] == "$" {
                    if let close = find("$$", in: chars, from: index + 2, sameParagraph: true) {
                        let body = String(String.UnicodeScalarView(chars[(index + 2)..<close])).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !body.isEmpty {
                            append(marker(for: Formula(source: body, isDisplay: true)))
                            index = close + 2
                            continue
                        }
                    }
                    append("$$")
                    index += 2
                } else if index + 1 < chars.count, chars[index + 1] == "`",
                          let close = find("`$", in: chars, from: index + 2, sameParagraph: true), close > index + 2 {
                    let body = String(String.UnicodeScalarView(chars[(index + 2)..<close]))
                    append(marker(for: Formula(source: body, isDisplay: false)))
                    index = close + 2
                } else if let close = inlineClose(chars, open: index) {
                    let body = String(String.UnicodeScalarView(chars[(index + 1)..<close]))
                    append(marker(for: Formula(source: body, isDisplay: false)))
                    index = close + 1
                } else {
                    output.append(c)
                    index += 1
                }
            default:
                output.append(c)
                index += 1
            }
        }
        return MarkdownMathExtraction(source: String(output), formulas: formulas, token: token)
    }

    private static func closingBackticks(_ chars: [Unicode.Scalar], from start: Int, length: Int) -> Int? {
        var index = start
        while index < chars.count {
            if chars[index] == "`" {
                var run = 0
                while index + run < chars.count, chars[index + run] == "`" { run += 1 }
                if run == length { return index }
                index += run
            } else {
                // Code spans don't cross a blank line.
                if chars[index] == "\n", index + 1 < chars.count, chars[index + 1] == "\n" { return nil }
                index += 1
            }
        }
        return nil
    }

    private static func find(_ needle: String, in chars: [Unicode.Scalar], from start: Int, sameParagraph: Bool = false) -> Int? {
        let pattern = Array(needle.unicodeScalars)
        var index = start
        while index + pattern.count <= chars.count {
            if sameParagraph, chars[index] == "\n", index + 1 < chars.count, chars[index + 1] == "\n" { return nil }
            if chars[index] == "\\" { index += 2; continue }
            if Array(chars[index..<(index + pattern.count)]) == pattern { return index }
            index += 1
        }
        return nil
    }

    private static func inlineClose(_ chars: [Unicode.Scalar], open: Int) -> Int? {
        guard open + 1 < chars.count, !chars[open + 1].properties.isWhitespace else { return nil }
        var index = open + 1
        while index < chars.count {
            let c = chars[index]
            if c == "\n" { return nil } // inline math stays on one line
            if c == "\\" { index += 2; continue }
            if c == "$" {
                let before = chars[index - 1]
                let after = index + 1 < chars.count ? chars[index + 1] : " "
                if index > open + 1, !before.properties.isWhitespace, !("0"..."9").contains(after) { return index }
                return nil
            }
            index += 1
        }
        return nil
    }
}
