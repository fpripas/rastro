import Foundation

/// Scanners for markup, style sheets, data and configuration formats, and diffs.
extension SyntaxScanner {
    // MARK: XML and HTML

    private static let commentOpen = ASCII.units("<!--")
    private static let commentClose = ASCII.units("-->")
    private static let cdataOpen = ASCII.units("<![CDATA[")
    private static let cdataClose = ASCII.units("]]>")
    private static let phpOpen = ASCII.units("<?php")
    private static let processingClose = ASCII.units("?>")
    private static let script = ASCII.units("script")
    private static let style = ASCII.units("style")
    private static let json = ASCII.units("json")

    /// Tags, attributes and comments; in HTML, `<script>` and `<style>` contents are scanned as
    /// JavaScript and CSS, and with `embeddedPHP` `<?php … ?>` islands as PHP.
    mutating func scanMarkup(html: Bool, embeddedPHP: SyntaxGrammar?, from start: Int) {
        var index = start
        while index < limit {
            if shouldStop(at: index) { return }
            guard buffer[index] == ASCII.lt else {
                index += 1
                continue
            }
            let next = unit(index + 1)
            if next == ASCII.bang {
                if matches(Self.commentOpen, at: index) {
                    index = enclosed(from: index, open: Self.commentOpen.count, close: Self.commentClose, kind: .comment)
                } else if matches(Self.cdataOpen, at: index) {
                    index = enclosed(from: index, open: Self.cdataOpen.count, close: Self.cdataClose, kind: .string)
                } else {
                    index = enclosed(from: index, open: 2, close: [ASCII.gt], kind: .preprocessor)
                }
                continue
            }
            if next == ASCII.question {
                if let embeddedPHP, matchesFoldingCase(Self.phpOpen, at: index) || unit(index + 2) == ASCII.equal {
                    let codeStart = index + (unit(index + 2) == ASCII.equal ? 3 : Self.phpOpen.count)
                    emit(index, codeStart, .preprocessor)
                    let close = find(Self.processingClose, from: codeStart) ?? limit
                    scanEmbedded(embeddedPHP, from: codeStart, to: close)
                    emit(close, close + 2, .preprocessor)
                    index = min(close + 2, limit)
                } else {
                    index = enclosed(from: index, open: 2, close: Self.processingClose, kind: .preprocessor)
                }
                continue
            }
            let closing = next == ASCII.slash
            let nameStart = closing ? index + 2 : index + 1
            guard isLetter(unit(nameStart)) || unit(nameStart) == ASCII.underscore || unit(nameStart) >= 0x80 else {
                index += 1
                continue
            }
            var nameEnd = nameStart + 1
            while nameEnd < limit, isTagNameUnit(buffer[nameEnd]) { nameEnd += 1 }
            emit(nameStart, nameEnd, .tag)
            index = nameEnd
            var embedded: SyntaxGrammar?
            if html, !closing {
                if nameEnd - nameStart == Self.script.count, matchesFoldingCase(Self.script, at: nameStart) {
                    embedded = .javascript
                } else if nameEnd - nameStart == Self.style.count, matchesFoldingCase(Self.style, at: nameStart) {
                    embedded = .css
                }
            }
            var selfClosing = false
            while index < limit {
                let c = buffer[index]
                if c == ASCII.gt {
                    index += 1
                    break
                }
                if c == ASCII.slash, unit(index + 1) == ASCII.gt {
                    selfClosing = true
                    index += 2
                    break
                }
                if c == ASCII.lt { break }
                if c == ASCII.equal {
                    index += 1
                    while index < limit, isSpace(buffer[index]) || isNewline(buffer[index]) { index += 1 }
                    let quote = unit(index)
                    let valueStart = index
                    if quote == ASCII.quote || quote == ASCII.apostrophe {
                        index += 1
                        while index < limit, buffer[index] != quote { index += 1 }
                        index = min(index + 1, limit)
                    } else {
                        while index < limit, !isSpace(buffer[index]), !isNewline(buffer[index]), buffer[index] != ASCII.gt { index += 1 }
                    }
                    emit(valueStart, index, .string)
                    if embedded != nil, find(Self.json, from: valueStart, before: index, foldingCase: true) != nil {
                        embedded = .json
                    }
                    continue
                }
                if isSpace(c) || isNewline(c) || c == ASCII.quote || c == ASCII.apostrophe {
                    index += 1
                    continue
                }
                let attributeStart = index
                while index < limit, isAttributeNameUnit(buffer[index]) { index += 1 }
                if index == attributeStart {
                    index += 1
                    continue
                }
                emit(attributeStart, index, .attribute)
            }
            if let embedded, !selfClosing {
                let end = closingTag(nameStart..<nameEnd, from: index) ?? limit
                scanEmbedded(embedded, from: index, to: end)
                index = end
            }
        }
    }

    private func isTagNameUnit(_ unit: UInt16) -> Bool {
        isWordUnit(unit) || unit == ASCII.minus || unit == ASCII.colon || unit == ASCII.dot || unit >= 0x80
    }

    private func isAttributeNameUnit(_ unit: UInt16) -> Bool {
        !(isSpace(unit) || isNewline(unit) || unit == ASCII.equal || unit == ASCII.gt || unit == ASCII.lt
          || unit == ASCII.slash || unit == ASCII.quote || unit == ASCII.apostrophe)
    }

    /// `<!-- … -->` and the like; unterminated runs to the end.
    private mutating func enclosed(from start: Int, open: Int, close: [UInt16], kind: SyntaxKind) -> Int {
        let end = find(close, from: start + open).map { $0 + close.count } ?? limit
        emit(start, end, kind)
        return end
    }

    /// Start of `</name` (any case) at or after `index`.
    private func closingTag(_ name: Range<Int>, from index: Int) -> Int? {
        var position = index
        let length = name.count
        while position < limit {
            if buffer[position] == ASCII.lt, unit(position + 1) == ASCII.slash {
                var same = true
                for offset in 0..<length {
                    let a = unit(position + 2 + offset) | 0x20, b = buffer[name.lowerBound + offset] | 0x20
                    if a != b {
                        same = false
                        break
                    }
                }
                if same, !isTagNameUnit(unit(position + 2 + length)) { return position }
            }
            position += 1
        }
        return nil
    }

    // MARK: CSS

    /// Selectors (`.tag`, classes and ids as `.type`), at-rules, properties (`.attribute`), values.
    /// Nested rules (CSS nesting, SCSS, Less) are told from declarations by looking ahead for `{`.
    mutating func scanCSS(from start: Int) {
        var index = start
        var depth = 0
        var statementStart = true
        var selector = true
        var inValue = false
        while index < limit {
            if shouldStop(at: index) { return }
            let c = buffer[index]
            if isSpace(c) || isNewline(c) {
                index += 1
                continue
            }
            if c == ASCII.slash, unit(index + 1) == ASCII.star {
                index = scanBlockComment(from: index, open: [ASCII.slash, ASCII.star], close: [ASCII.star, ASCII.slash], nests: false)
                continue
            }
            if c == ASCII.slash, unit(index + 1) == ASCII.slash,
               index == 0 || isSpace(buffer[index - 1]) || isNewline(buffer[index - 1]) || buffer[index - 1] == ASCII.semicolon
                || buffer[index - 1] == ASCII.lbrace || buffer[index - 1] == ASCII.rbrace {
                let end = endOfLine(from: index)
                emit(index, end, .comment)
                index = end
                continue
            }
            if c == ASCII.quote || c == ASCII.apostrophe {
                let end = quotedEnd(from: index, multiline: false)
                emit(index, end, .string)
                index = end
                continue
            }
            switch c {
            case ASCII.lbrace:
                depth += 1
                statementStart = true
                inValue = false
                index += 1
                continue
            case ASCII.rbrace:
                depth = max(0, depth - 1)
                statementStart = true
                inValue = false
                index += 1
                continue
            case ASCII.semicolon:
                statementStart = true
                inValue = false
                index += 1
                continue
            default:
                break
            }
            if statementStart {
                statementStart = false
                selector = depth == 0 || c == ASCII.at || opensBlock(from: index)
            }
            if c == ASCII.at, isCSSNameStart(unit(index + 1)) {
                let end = cssNameEnd(from: index + 1)
                emit(index, end, .keyword)
                index = end
                continue
            }
            if c == ASCII.dollar, isCSSNameStart(unit(index + 1)) {
                let end = cssNameEnd(from: index + 1)
                emit(index, end, .attribute)
                index = end
                continue
            }
            if let end = cssNumberEnd(from: index) {
                emit(index, end, .number)
                index = end
                continue
            }
            if selector {
                if c == ASCII.dot || c == ASCII.hash, isCSSNameStart(unit(index + 1)) {
                    let end = cssNameEnd(from: index + 1)
                    emit(index, end, .type)
                    index = end
                    continue
                }
                if c == ASCII.colon {
                    var nameStart = index + 1
                    if unit(nameStart) == ASCII.colon { nameStart += 1 }
                    if isCSSNameStart(unit(nameStart)) {
                        let end = cssNameEnd(from: nameStart)
                        emit(index, end, .keyword)
                        index = end
                        continue
                    }
                }
                if c == ASCII.lbracket, isCSSNameStart(unit(index + 1)) {
                    let end = cssNameEnd(from: index + 1)
                    emit(index + 1, end, .attribute)
                    index = end
                    continue
                }
                if isCSSNameStart(c) {
                    let end = cssNameEnd(from: index)
                    emit(index, end, .tag)
                    index = end
                    continue
                }
            } else if !inValue, isCSSNameStart(c) {
                let end = cssNameEnd(from: index)
                let colon = nextNonSpace(from: end)
                if unit(colon) == ASCII.colon {
                    emit(index, end, .attribute)
                    inValue = true
                    index = colon + 1
                } else {
                    index = end
                }
                continue
            } else if inValue {
                if c == ASCII.hash, isHexDigit(unit(index + 1)) {
                    var end = index + 1
                    while end < limit, isWordUnit(buffer[end]) { end += 1 }
                    emit(index, end, .number)
                    index = end
                    continue
                }
                if c == ASCII.bang, isLetter(unit(index + 1)) {
                    var end = index + 1
                    while end < limit, isLetter(buffer[end]) { end += 1 }
                    emit(index, end, .keyword)
                    index = end
                    continue
                }
                if isCSSNameStart(c) {
                    let end = cssNameEnd(from: index)
                    // url(unquoted) is a string; other words and functions stay plain.
                    if end - index == 3, matchesFoldingCase(ASCII.units("url"), at: index), unit(end) == ASCII.lparen {
                        let content = nextNonSpace(from: end + 1)
                        if unit(content) != ASCII.quote, unit(content) != ASCII.apostrophe {
                            var close = content
                            while close < limit, buffer[close] != ASCII.rparen, !isNewline(buffer[close]) { close += 1 }
                            emit(content, close, .string)
                            index = close
                            continue
                        }
                    }
                    index = end
                    continue
                }
            }
            index += 1
        }
    }

    /// End of a quoted run starting at `start` (backslash escapes); unterminated stops at the line end unless `multiline`.
    private func quotedEnd(from start: Int, multiline: Bool) -> Int {
        let quote = buffer[start]
        var index = start + 1
        while index < limit {
            let c = buffer[index]
            if c == quote { return index + 1 }
            if c == ASCII.backslash {
                index += 2
                continue
            }
            if !multiline, isNewline(c) { return index }
            index += 1
        }
        return limit
    }

    private func isCSSNameStart(_ unit: UInt16) -> Bool {
        isLetter(unit) || unit == ASCII.underscore || unit == ASCII.minus || unit >= 0x80 || unit == ASCII.backslash
    }

    private func cssNameEnd(from start: Int) -> Int {
        var index = start
        while index < limit {
            let c = buffer[index]
            if c == ASCII.backslash {
                index += 2
            } else if isWordUnit(c) || c == ASCII.minus || c >= 0x80 {
                index += 1
            } else {
                break
            }
        }
        return min(index, limit)
    }

    /// Numbers with units (`12px`, `1.5em`, `50%`, `-2rem`); nil when `start` is not a number.
    private func cssNumberEnd(from start: Int) -> Int? {
        var index = start
        let c = buffer[index]
        if c == ASCII.minus || c == ASCII.plus {
            let before = unit(index - 1)
            guard !isWordUnit(before), before != ASCII.minus else { return nil }
            index += 1
        }
        guard isDigit(unit(index)) || (unit(index) == ASCII.dot && isDigit(unit(index + 1))) else { return nil }
        if c != ASCII.minus, c != ASCII.plus, isWordUnit(unit(start - 1)) || unit(start - 1) == ASCII.minus { return nil }
        while index < limit, isDigit(buffer[index]) || buffer[index] == ASCII.dot { index += 1 }
        if unit(index) | 0x20 == 0x65, isDigit(unit(index + 1)) {
            index += 1
            while index < limit, isDigit(buffer[index]) { index += 1 }
        }
        while index < limit, isLetter(buffer[index]) { index += 1 }
        if unit(index) == ASCII.percent { index += 1 }
        return index
    }

    /// Whether the statement at `start` is a nested rule: a `{` comes before `;` or `}`.
    private func opensBlock(from start: Int) -> Bool {
        var index = start
        while index < limit {
            let c = buffer[index]
            if c == ASCII.lbrace { return true }
            if c == ASCII.semicolon || c == ASCII.rbrace { return false }
            if c == ASCII.quote || c == ASCII.apostrophe {
                index = quotedEnd(from: index, multiline: false)
                continue
            }
            index += 1
        }
        return false
    }

    // MARK: JSON

    /// Keys are `.attribute`, other strings `.string`; numbers, `true`/`false`/`null`;
    /// also accepts JSONC and JSON5 comments, single quotes and bare keys.
    mutating func scanJSON(from start: Int) {
        var index = start
        while index < limit {
            if shouldStop(at: index) { return }
            let c = buffer[index]
            switch c {
            case ASCII.quote, ASCII.apostrophe:
                let end = quotedEnd(from: index, multiline: false)
                var after = end
                while after < limit, isSpace(buffer[after]) || isNewline(buffer[after]) { after += 1 }
                emit(index, end, unit(after) == ASCII.colon ? .attribute : .string)
                index = end
            case ASCII.slash where unit(index + 1) == ASCII.slash:
                let end = endOfLine(from: index)
                emit(index, end, .comment)
                index = end
            case ASCII.slash where unit(index + 1) == ASCII.star:
                index = scanBlockComment(from: index, open: [ASCII.slash, ASCII.star], close: [ASCII.star, ASCII.slash], nests: false)
            case ASCII.minus, ASCII.plus, ASCII.dot, ASCII.zero...ASCII.nine:
                var digits = index
                if c == ASCII.minus || c == ASCII.plus { digits += 1 }
                if isDigit(unit(digits)) || (unit(digits) == ASCII.dot && isDigit(unit(digits + 1))) {
                    let end = numberEnd(from: digits)
                    emit(index, end, .number)
                    index = end
                } else {
                    index += 1
                }
            default:
                guard isLetter(c) || c == ASCII.underscore || c == ASCII.dollar else {
                    index += 1
                    continue
                }
                var end = index + 1
                while end < limit, isWordUnit(buffer[end]) || buffer[end] == ASCII.dollar { end += 1 }
                if let kind = Self.jsonWords.lookup(buffer, index, end) {
                    emit(index, end, kind)
                } else if unit(nextNonSpace(from: end)) == ASCII.colon {
                    emit(index, end, .attribute)
                }
                index = end
            }
        }
    }

    private static let jsonWords: KeywordTable = {
        var table = KeywordTable()
        table.add("true false null", as: .keyword)
        table.add("NaN Infinity", as: .number)
        return table
    }()

    // MARK: YAML

    /// Keys, comments, quoted and plain scalars, anchors and tags, and block scalars (`|`, `>`)
    /// whose indented lines are strings.
    mutating func scanYAML(from start: Int) {
        var index = start
        var lineStart = start
        var atLineStart = true
        var blockParent = -1
        var flowDepth = 0
        var nodeColumn = 0
        while index < limit {
            if shouldStop(at: index) { return }
            if atLineStart {
                atLineStart = false
                lineStart = index
                var content = index
                while content < limit, buffer[content] == ASCII.space || buffer[content] == ASCII.tab { content += 1 }
                let lineEnd = endOfLine(from: content)
                if blockParent >= 0 {
                    if content == lineEnd {
                        index = lineEnd
                        continue
                    }
                    if content - lineStart > blockParent {
                        emit(content, lineEnd, .string)
                        index = lineEnd
                        continue
                    }
                    blockParent = -1
                }
                if content == lineStart, flowDepth == 0 {
                    if matches(Self.documentStart, at: index) || matches(Self.documentEnd, at: index),
                       index + 3 >= limit || isSpace(buffer[index + 3]) || isNewline(buffer[index + 3]) {
                        emit(index, index + 3, .preprocessor)
                        index += 3
                        continue
                    }
                    if buffer[index] == ASCII.percent {
                        emit(index, lineEnd, .preprocessor)
                        index = lineEnd
                        continue
                    }
                }
                nodeColumn = content - lineStart
                index = content
                continue
            }
            let c = buffer[index]
            let next = unit(index + 1)
            let separated = next == 0 || isSpace(next) || isNewline(next)
            switch c {
            case ASCII.lf, ASCII.cr:
                index = afterNewline(index)
                atLineStart = true
                continue
            case ASCII.space, ASCII.tab:
                index += 1
                continue
            case ASCII.hash where index == lineStart || isSpace(buffer[index - 1]):
                let end = endOfLine(from: index)
                emit(index, end, .comment)
                index = end
                continue
            case ASCII.minus where separated && flowDepth == 0, ASCII.question where separated && flowDepth == 0:
                nodeColumn = index - lineStart
                index += 1
                continue
            case ASCII.colon where separated || flowDepth > 0:
                index += 1
                continue
            case ASCII.lbracket, ASCII.lbrace:
                flowDepth += 1
                index += 1
                continue
            case ASCII.rbracket, ASCII.rbrace:
                flowDepth = max(0, flowDepth - 1)
                index += 1
                continue
            case ASCII.comma where flowDepth > 0:
                index += 1
                continue
            case ASCII.amp, ASCII.star, ASCII.bang:
                var end = index + 1
                while end < limit, !isSpace(buffer[end]), !isNewline(buffer[end]), !isFlowIndicator(buffer[end]) { end += 1 }
                emit(index, end, .type)
                index = end
                continue
            case ASCII.pipe where flowDepth == 0, ASCII.gt where flowDepth == 0:
                var end = index + 1
                while end < limit, buffer[end] == ASCII.plus || buffer[end] == ASCII.minus || isDigit(buffer[end]) { end += 1 }
                if end >= limit || isSpace(buffer[end]) || isNewline(buffer[end]) {
                    blockParent = nodeColumn
                    index = end
                    continue
                }
            case ASCII.quote, ASCII.apostrophe:
                let end = yamlQuotedEnd(from: index)
                var after = end
                while after < limit, isSpace(buffer[after]) { after += 1 }
                let isKey = unit(after) == ASCII.colon
                    && (flowDepth > 0 || after + 1 >= limit || isSpace(buffer[after + 1]) || isNewline(buffer[after + 1]))
                emit(index, end, isKey ? .attribute : .string)
                if isKey { nodeColumn = index - lineStart }
                index = end
                continue
            default:
                break
            }
            // A plain scalar: a key when followed by `: `, else maybe a number or a boolean.
            var end = index
            var isKey = false
            while end < limit {
                let u = buffer[end]
                if isNewline(u) { break }
                if u == ASCII.colon {
                    let after = unit(end + 1)
                    if after == 0 || isSpace(after) || isNewline(after) || (flowDepth > 0 && isFlowIndicator(after)) {
                        isKey = true
                        break
                    }
                }
                if u == ASCII.hash, end > index, isSpace(buffer[end - 1]) { break }
                if flowDepth > 0, isFlowIndicator(u) { break }
                end += 1
            }
            var trimmed = end
            while trimmed > index, isSpace(buffer[trimmed - 1]) { trimmed -= 1 }
            if isKey {
                emit(index, trimmed, .attribute)
                nodeColumn = index - lineStart
                index = end + 1
            } else {
                if let kind = scalarKind(index, trimmed) { emit(index, trimmed, kind) }
                index = max(end, index + 1)
            }
        }
    }

    private static let documentStart = ASCII.units("---")
    private static let documentEnd = ASCII.units("...")

    private func isFlowIndicator(_ unit: UInt16) -> Bool {
        unit == ASCII.comma || unit == ASCII.lbracket || unit == ASCII.rbracket || unit == ASCII.lbrace || unit == ASCII.rbrace
    }

    /// A YAML quoted scalar: `''` escapes in single quotes, backslashes in double; may span lines.
    private func yamlQuotedEnd(from start: Int) -> Int {
        let quote = buffer[start]
        var index = start + 1
        while index < limit {
            let c = buffer[index]
            if c == quote {
                if quote == ASCII.apostrophe, unit(index + 1) == ASCII.apostrophe {
                    index += 2
                    continue
                }
                return index + 1
            }
            if c == ASCII.backslash, quote == ASCII.quote {
                index += 2
                continue
            }
            index += 1
        }
        return limit
    }

    private static let scalarWords: KeywordTable = {
        var table = KeywordTable(foldsCase: true)
        table.add("true false yes no on off null ~", as: .keyword)
        table.add(".inf -.inf +.inf .nan", as: .number)
        return table
    }()

    /// `.number` for a whole-number, float or hex scalar, `.keyword` for booleans and null.
    private func scalarKind(_ start: Int, _ end: Int) -> SyntaxKind? {
        guard end > start else { return nil }
        if let kind = Self.scalarWords.lookup(buffer, start, end) { return kind }
        var digits = start
        if buffer[digits] == ASCII.minus || buffer[digits] == ASCII.plus { digits += 1 }
        guard digits < end, isDigit(buffer[digits]) || (buffer[digits] == ASCII.dot && isDigit(unit(digits + 1))) else { return nil }
        return numberEnd(from: digits) == end ? .number : nil
    }

    // MARK: INI and TOML

    /// `[section]` headers are `.tag`, keys `.attribute`; values are strings, numbers, dates and
    /// booleans. TOML arrays and inline tables may span lines.
    mutating func scanConfig(toml: Bool, from start: Int) {
        var index = start
        var lineStart = true
        var inValue = false
        var brackets: [UInt16] = []
        while index < limit {
            if shouldStop(at: index) { return }
            let c = buffer[index]
            if isNewline(c) {
                index += 1
                lineStart = true
                if brackets.isEmpty { inValue = false }
                continue
            }
            if isSpace(c) {
                index += 1
                continue
            }
            let first = lineStart
            lineStart = false
            let commentStart = c == ASCII.hash || (!toml && c == ASCII.semicolon)
                || (!toml && c == ASCII.bang && first)
            if commentStart, first || toml || isSpace(buffer[index - 1]) {
                let end = endOfLine(from: index)
                emit(index, end, .comment)
                index = end
                continue
            }
            if first, brackets.isEmpty, c == ASCII.lbracket {
                let lineEnd = endOfLine(from: index)
                var end = index + 1
                while end < lineEnd, buffer[end] != ASCII.rbracket { end += 1 }
                if end < lineEnd { end += 1 }
                if toml, unit(index + 1) == ASCII.lbracket, unit(end) == ASCII.rbracket { end += 1 }
                emit(index, end, .tag)
                index = end
                inValue = true
                continue
            }
            if !inValue {
                let lineEnd = endOfLine(from: index)
                var end = index
                while end < lineEnd {
                    let u = buffer[end]
                    if u == ASCII.equal || (!toml && u == ASCII.colon) { break }
                    if toml, u == ASCII.quote || u == ASCII.apostrophe {
                        end = min(quotedEnd(from: end, multiline: false), lineEnd)
                        continue
                    }
                    if toml, u == ASCII.hash || u == ASCII.comma || u == ASCII.rbrace { break }
                    end += 1
                }
                guard end < lineEnd, buffer[end] == ASCII.equal || buffer[end] == ASCII.colon else {
                    index = toml ? max(end, index + 1) : lineEnd
                    continue
                }
                var trimmed = end
                while trimmed > index, isSpace(buffer[trimmed - 1]) { trimmed -= 1 }
                emit(index, trimmed, .attribute)
                index = end + 1
                inValue = true
                continue
            }
            if !toml {
                index = iniValue(from: index)
                continue
            }
            switch c {
            case ASCII.quote, ASCII.apostrophe:
                let triple = unit(index + 1) == c && unit(index + 2) == c
                let end: Int
                if triple {
                    let close = [c, c, c]
                    var search = index + 3
                    while true {
                        guard let found = find(close, from: search) else {
                            end = limit
                            break
                        }
                        if c == ASCII.quote, found > 0, buffer[found - 1] == ASCII.backslash, !(found > 1 && buffer[found - 2] == ASCII.backslash) {
                            search = found + 1
                            continue
                        }
                        var stop = found + 3
                        while stop < limit, buffer[stop] == c, stop - found < 5 { stop += 1 }
                        end = stop
                        break
                    }
                } else if c == ASCII.apostrophe {
                    var close = index + 1
                    while close < limit, buffer[close] != c, !isNewline(buffer[close]) { close += 1 }
                    end = close < limit && buffer[close] == c ? close + 1 : close
                } else {
                    end = quotedEnd(from: index, multiline: false)
                }
                emit(index, end, .string)
                index = end
            case ASCII.lbracket, ASCII.lbrace:
                brackets.append(c)
                inValue = c == ASCII.lbracket
                index += 1
            case ASCII.rbracket, ASCII.rbrace:
                if !brackets.isEmpty { brackets.removeLast() }
                inValue = true
                index += 1
            case ASCII.comma:
                inValue = brackets.last != ASCII.lbrace
                index += 1
            default:
                var end = index
                while end < limit, isWordUnit(buffer[end]) || buffer[end] == ASCII.minus || buffer[end] == ASCII.plus
                        || buffer[end] == ASCII.dot || buffer[end] == ASCII.colon {
                    end += 1
                }
                if end == index {
                    index += 1
                    continue
                }
                if let kind = Self.tomlWords.lookup(buffer, index, end) {
                    emit(index, end, kind)
                } else if isDigit(c) || ((c == ASCII.minus || c == ASCII.plus) && isDigit(unit(index + 1))) {
                    emit(index, end, .number)
                }
                index = end
            }
        }
    }

    private static let tomlWords: KeywordTable = {
        var table = KeywordTable()
        table.add("true false", as: .keyword)
        table.add("inf +inf -inf nan +nan -nan", as: .number)
        return table
    }()

    /// An INI value runs to the end of the line or an inline `;`/`#` comment after a space.
    private mutating func iniValue(from start: Int) -> Int {
        let lineEnd = endOfLine(from: start)
        var end = start
        while end < lineEnd {
            let c = buffer[end]
            if c == ASCII.quote || c == ASCII.apostrophe {
                end = min(quotedEnd(from: end, multiline: false), lineEnd)
                continue
            }
            if c == ASCII.semicolon || c == ASCII.hash, end > start, isSpace(buffer[end - 1]) { break }
            end += 1
        }
        var trimmed = end
        while trimmed > start, isSpace(buffer[trimmed - 1]) { trimmed -= 1 }
        let first = buffer[start]
        if (first == ASCII.quote || first == ASCII.apostrophe), trimmed - start >= 2, buffer[trimmed - 1] == first {
            emit(start, trimmed, .string)
        } else if let kind = scalarKind(start, trimmed) {
            emit(start, trimmed, kind)
        }
        return end
    }

    // MARK: Diff

    private static let oldHeader = ASCII.units("---")
    private static let newHeader = ASCII.units("+++")
    private static let metadataPrefixes: [[UInt16]] = [
        "diff ", "index ", "similarity index", "dissimilarity index", "rename from", "rename to", "copy from",
        "copy to", "new file mode", "deleted file mode", "old mode", "new mode", "Binary files", "\\ ", "Only in ",
        "commit ", "Author:", "Date:", "Index: ", "====",
    ].map(ASCII.units)

    /// Added lines `.inserted`, removed lines `.deleted`, hunk headers `.preprocessor`, file
    /// headers and metadata `.comment`. Hunk line counts tell `--- x` content from a header.
    mutating func scanDiff(from start: Int) {
        var index = start
        var oldLeft = 0, newLeft = 0
        while index < limit {
            if shouldStop(at: index) { return }
            let lineEnd = endOfLine(from: index)
            let c = buffer[index]
            var kind: SyntaxKind?
            let inHunk = oldLeft > 0 || newLeft > 0
            if inHunk {
                switch c {
                case ASCII.plus:
                    kind = .inserted
                    newLeft -= 1
                case ASCII.minus:
                    kind = .deleted
                    oldLeft -= 1
                case ASCII.space, ASCII.lf, ASCII.cr:
                    oldLeft -= 1
                    newLeft -= 1
                case ASCII.backslash:
                    kind = .comment
                default:
                    oldLeft = 0
                    newLeft = 0
                }
            }
            if !inHunk || (oldLeft == 0 && newLeft == 0 && kind == nil && c != ASCII.space && !isNewline(c)) {
                if c == ASCII.at, unit(index + 1) == ASCII.at {
                    kind = .preprocessor
                    (oldLeft, newLeft) = hunkCounts(from: index, to: lineEnd)
                } else if matches(Self.oldHeader, at: index) || matches(Self.newHeader, at: index) {
                    kind = .comment
                } else if c == ASCII.plus {
                    kind = .inserted
                } else if c == ASCII.minus {
                    kind = .deleted
                } else if Self.metadataPrefixes.contains(where: { matches($0, at: index) }) {
                    kind = .comment
                }
            }
            if let kind { emit(index, lineEnd, kind) }
            index = afterNewline(lineEnd)
        }
    }

    /// Line counts from `@@ -12,7 +12,8 @@`; a missing count means 1.
    private func hunkCounts(from start: Int, to end: Int) -> (Int, Int) {
        guard !matches(ASCII.units("@@@"), at: start) else { return (0, 0) }
        func count(after sign: UInt16) -> Int {
            var index = start
            while index < end, buffer[index] != sign { index += 1 }
            index += 1
            while index < end, isDigit(buffer[index]) { index += 1 }
            guard index < end, buffer[index] == ASCII.comma else { return 1 }
            index += 1
            var value = 0
            while index < end, isDigit(buffer[index]), value < 100_000_000 {
                value = value * 10 + Int(buffer[index] - ASCII.zero)
                index += 1
            }
            return value
        }
        return (count(after: ASCII.minus), count(after: ASCII.plus))
    }
}
