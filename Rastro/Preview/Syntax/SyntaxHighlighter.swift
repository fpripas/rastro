import Foundation

enum SyntaxKind: Sendable, Equatable {
    case keyword, type, string, number, comment, attribute, tag, preprocessor, inserted, deleted
}

struct SyntaxToken: Sendable, Equatable {
    /// UTF-16 range into the string that was highlighted.
    let range: NSRange
    let kind: SyntaxKind
}

/// Hand-written scanners, one per language family, driven by `SyntaxGrammar` data.
/// They never throw or trap on malformed input: an unterminated string or comment runs to
/// the end of the line or file, as the language would read it.
enum SyntaxHighlighter {
    /// Text longer than this many UTF-16 units is not highlighted. It covers the whole 2 MiB
    /// text preview limit; `SyntaxHighlighterPerformanceTests` keeps a full-size scan fast.
    static let maximumLength = 2 * 1024 * 1024

    /// Tokens in ascending, non-overlapping order. Empty when the text is too long or the
    /// task is cancelled.
    static func tokens(in text: String, language: SyntaxLanguage) -> [SyntaxToken] {
        guard !text.isEmpty else { return [] }
        if text.utf8.count > maximumLength, text.utf16.count > maximumLength { return [] }
        let units = Array(text.utf16)
        return units.withUnsafeBufferPointer { buffer in
            var scanner = SyntaxScanner(buffer: buffer)
            scanner.scan(language)
            return scanner.cancelled ? [] : scanner.tokens
        }
    }
}

struct SyntaxScanner {
    let buffer: UnsafeBufferPointer<UInt16>
    /// End of the range being scanned; embedded code and interpolations narrow it.
    var limit: Int
    private(set) var tokens: [SyntaxToken] = []
    private(set) var cancelled = false
    private var nextCancellationCheck = 0
    private var tokenEnd = 0
    /// Embedded languages and string interpolations scan recursively; this bounds the depth.
    var nesting = 0
    static let maximumNesting = 12

    init(buffer: UnsafeBufferPointer<UInt16>) {
        self.buffer = buffer
        limit = buffer.count
        tokens.reserveCapacity(min(buffer.count / 8, 1 << 18))
    }

    mutating func scan(_ language: SyntaxLanguage) {
        let grammar = SyntaxGrammar.grammar(for: language)
        switch language {
        case .php where isPHPTemplate():
            scanMarkup(html: true, embeddedPHP: grammar, from: 0)
        case .html:
            scanMarkup(html: true, embeddedPHP: nil, from: 0)
        default:
            scan(grammar, from: 0)
        }
    }

    mutating func scan(_ grammar: SyntaxGrammar, from start: Int) {
        switch grammar.family {
        case .code: _ = scanCode(grammar, from: start, close: nil)
        case .markup: scanMarkup(html: false, embeddedPHP: nil, from: start)
        case .css: scanCSS(from: start)
        case .json: scanJSON(from: start)
        case .yaml: scanYAML(from: start)
        case .ini: scanConfig(toml: false, from: start)
        case .toml: scanConfig(toml: true, from: start)
        case .diff: scanDiff(from: start)
        }
    }

    /// Scans another grammar over `start..<end`, as for a `<script>` element.
    mutating func scanEmbedded(_ grammar: SyntaxGrammar, from start: Int, to end: Int) {
        guard nesting < Self.maximumNesting, start < end else { return }
        let saved = limit
        limit = min(end, saved)
        nesting += 1
        scan(grammar, from: start)
        nesting -= 1
        limit = saved
    }

    /// A PHP file is HTML with `<?php` islands unless it is a bare snippet, as in a Markdown fence.
    private func isPHPTemplate() -> Bool {
        var index = 0
        while index < limit, isSpace(buffer[index]) || isNewline(buffer[index]) { index += 1 }
        if unit(index) == ASCII.lt, unit(index + 1) == ASCII.question { return true }
        return find(ASCII.units("<?php"), from: index, foldingCase: true) != nil
    }

    // MARK: Primitives

    /// The unit at `index`, or 0 outside the scanned range, so lookahead never traps.
    @inline(__always) func unit(_ index: Int) -> UInt16 {
        UInt(bitPattern: index) < UInt(limit) ? buffer[index] : 0
    }

    @inline(__always) func isNewline(_ unit: UInt16) -> Bool { unit == ASCII.lf || unit == ASCII.cr }
    @inline(__always) func isSpace(_ unit: UInt16) -> Bool {
        unit == ASCII.space || unit == ASCII.tab || unit == ASCII.ff || unit == ASCII.vt
    }
    @inline(__always) func isDigit(_ unit: UInt16) -> Bool { unit >= ASCII.zero && unit <= ASCII.nine }
    @inline(__always) func isHexDigit(_ unit: UInt16) -> Bool {
        isDigit(unit) || (unit | 0x20 >= 0x61 && unit | 0x20 <= 0x66)
    }
    @inline(__always) func isLetter(_ unit: UInt16) -> Bool { unit | 0x20 >= 0x61 && unit | 0x20 <= 0x7A }
    @inline(__always) func isUppercase(_ unit: UInt16) -> Bool { unit >= 0x41 && unit <= 0x5A }
    @inline(__always) func isLowercase(_ unit: UInt16) -> Bool { unit >= 0x61 && unit <= 0x7A }
    /// ASCII letters, digits and underscore.
    @inline(__always) func isWordUnit(_ unit: UInt16) -> Bool { isLetter(unit) || isDigit(unit) || unit == ASCII.underscore }

    @inline(__always) func isIdentifierStart(_ unit: UInt16, _ g: SyntaxGrammar) -> Bool {
        unit >= 0x80 || g.classes[Int(unit)] & SyntaxGrammar.identifierStart != 0
    }

    @inline(__always) func isIdentifierContinue(_ unit: UInt16, _ g: SyntaxGrammar) -> Bool {
        unit >= 0x80 || g.classes[Int(unit)] & SyntaxGrammar.identifierContinue != 0
    }

    func matches(_ sequence: [UInt16], at index: Int) -> Bool {
        guard index >= 0, index + sequence.count <= limit else { return false }
        for offset in 0..<sequence.count where buffer[index + offset] != sequence[offset] { return false }
        return true
    }

    func matchesFoldingCase(_ sequence: [UInt16], at index: Int) -> Bool {
        guard index >= 0, index + sequence.count <= limit else { return false }
        for offset in 0..<sequence.count {
            var unit = buffer[index + offset]
            if isUppercase(unit) { unit |= 0x20 }
            if unit != sequence[offset] { return false }
        }
        return true
    }

    /// First index of `sequence` at or after `start` and before `end` (lowercase `sequence` when folding case).
    func find(_ sequence: [UInt16], from start: Int, before end: Int? = nil, foldingCase: Bool = false) -> Int? {
        guard let first = sequence.first else { return start }
        let end = min(end ?? limit, limit)
        var index = start
        while index < end {
            var unit = buffer[index]
            if foldingCase, isUppercase(unit) { unit |= 0x20 }
            if unit == first, foldingCase ? matchesFoldingCase(sequence, at: index) : matches(sequence, at: index) {
                return index
            }
            index += 1
        }
        return nil
    }

    /// Index of the line break that ends the line containing `index`, or `limit`.
    func endOfLine(from index: Int) -> Int {
        var index = index
        while index < limit, !isNewline(buffer[index]) { index += 1 }
        return index
    }

    /// Index after the line break at `index` (CRLF counts as one).
    func afterNewline(_ index: Int) -> Int {
        guard index < limit else { return limit }
        if buffer[index] == ASCII.cr, unit(index + 1) == ASCII.lf { return index + 2 }
        return index + 1
    }

    func nextNonSpace(from index: Int) -> Int {
        var index = index
        while index < limit, isSpace(buffer[index]) { index += 1 }
        return index
    }

    mutating func emit(_ start: Int, _ end: Int, _ kind: SyntaxKind) {
        // Clamping keeps the output sorted and non-overlapping whatever a scanner does.
        let start = max(start, tokenEnd)
        let end = min(end, limit)
        guard end > start else { return }
        if let last = tokens.last, last.kind == kind, NSMaxRange(last.range) == start {
            tokens[tokens.count - 1] = SyntaxToken(range: NSRange(location: last.range.location, length: end - last.range.location), kind: kind)
        } else {
            tokens.append(SyntaxToken(range: NSRange(location: start, length: end - start), kind: kind))
        }
        tokenEnd = end
    }

    /// True once the task is cancelled; checks `Task.isCancelled` every 4,096 units.
    @inline(__always) mutating func shouldStop(at index: Int) -> Bool {
        if index >= nextCancellationCheck {
            nextCancellationCheck = index + 4096
            if Task.isCancelled { cancelled = true }
        }
        return cancelled
    }

    // MARK: Code

    private struct Heredoc {
        let delimiter: [UInt16]
        let indented: Bool
    }

    /// Scans code from `start`. With `close`, stops at an unbalanced `close` unit (the end of a
    /// string interpolation) and returns its index; otherwise returns `limit`.
    mutating func scanCode(_ g: SyntaxGrammar, from start: Int, close: UInt16?) -> Int {
        let open: UInt16 = switch close {
        case ASCII.rparen: ASCII.lparen
        case ASCII.rbrace: ASCII.lbrace
        case ASCII.rbracket: ASCII.lbracket
        default: 0
        }
        var depth = 0
        var i = start
        var lineStart = start == 0 || isNewline(buffer[start - 1])
        var lineContinues = false
        var valueBefore = false
        var afterNew = false
        var heredocs: [Heredoc] = []
        // After a `/` fails to close a regex, later ones on that line are division; this keeps
        // a long minified line linear.
        var regexBlockedUntil = 0

        while i < limit {
            if shouldStop(at: i) { return limit }
            let c = buffer[i]
            if isNewline(c) {
                if !heredocs.isEmpty {
                    i = scanHeredocBodies(heredocs, at: i)
                    heredocs.removeAll()
                    lineStart = true
                    continue
                }
                if !g.lineStartKeywords.isEmpty {
                    var back = i - 1
                    while back >= start, isSpace(buffer[back]) { back -= 1 }
                    lineContinues = back >= start && buffer[back] == ASCII.backslash
                }
                lineStart = true
                i += 1
                continue
            }
            if isSpace(c) {
                i += 1
                continue
            }
            if let close, c == close, depth == 0 { return i }
            let firstOnLine = lineStart
            lineStart = false

            if g.codeEscape != 0, c == g.codeEscape {
                i += i + 1 < limit && !isNewline(buffer[i + 1]) ? 2 : 1
                valueBefore = true
                continue
            }

            // Constructs that must win over the comment and string rules.
            if let end = scanBeforeRules(g, at: i, firstOnLine: firstOnLine) {
                i = end
                valueBefore = true
                continue
            }

            if c < 0x80, g.classes[Int(c)] & SyntaxGrammar.hasRules != 0, case let (end, isString)? = applyRules(g, at: i) {
                if isString { valueBefore = true }
                i = end
                continue
            }

            switch c {
            case ASCII.hash:
                if let end = scanHash(g, at: i, firstOnLine: firstOnLine) {
                    i = end
                    continue
                }
            case ASCII.at where g.atSign != nil && !g.sigils.contains(ASCII.at):
                if isIdentifierStart(unit(i + 1), g) {
                    var end = i + 1
                    while true {
                        while end < limit, isIdentifierContinue(buffer[end], g) { end += 1 }
                        guard unit(end) == ASCII.dot, isIdentifierStart(unit(end + 1), g) else { break }
                        end += 1
                    }
                    emit(i, end, g.atSign ?? .attribute)
                    i = end
                    valueBefore = false
                    continue
                }
            case ASCII.lt where g.heredocs != .none && unit(i + 1) == ASCII.lt:
                if case let (end, heredoc)? = heredocStart(g, at: i) {
                    emit(i, end, .string)
                    heredocs.append(heredoc)
                    i = end
                    continue
                }
            case ASCII.slash where g.regexLiterals && !valueBefore && i >= regexBlockedUntil:
                switch regexEnd(from: i) {
                case let .found(end):
                    emit(i, end, .string)
                    i = end
                    valueBefore = true
                    continue
                case let .unterminated(lineEnd):
                    regexBlockedUntil = lineEnd
                case .none:
                    break
                }
            case ASCII.backtick where g.backtickIdentifiers:
                let end = endOfLine(from: i)
                var closing = i + 1
                while closing < end, buffer[closing] != ASCII.backtick { closing += 1 }
                i = closing < end ? closing + 1 : i + 1
                valueBefore = true
                continue
            case ASCII.colon where g.rubySymbols:
                let next = unit(i + 1)
                let before = unit(i - 1)
                if next != ASCII.colon, before != ASCII.colon, !isIdentifierContinue(before, g), before != ASCII.rparen,
                   isLetter(next) || next == ASCII.underscore {
                    var end = i + 2
                    while end < limit, isWordUnit(buffer[end]) { end += 1 }
                    if unit(end) == ASCII.question || unit(end) == ASCII.bang || unit(end) == ASCII.equal, unit(end + 1) != ASCII.equal {
                        end += 1
                    }
                    emit(i, end, .attribute)
                    i = end
                    valueBefore = true
                    continue
                }
            default:
                break
            }

            if c < 0x80, g.sigils.contains(c) {
                let end = variableEnd(g, at: i)
                if end > i {
                    emit(i, end, .attribute)
                    i = end
                    valueBefore = true
                    continue
                }
            }

            if isIdentifierStart(c, g) {
                let wordStart = i
                i += 1
                while i < limit, isIdentifierContinue(buffer[i], g) { i += 1 }
                if g.trailingPunctuation, unit(i) == ASCII.question || unit(i) == ASCII.bang, unit(i + 1) != ASCII.equal {
                    i += 1
                }
                if g.perlQuoteLike, let end = perlQuoteLike(wordStart, i) {
                    i = end
                    valueBefore = true
                    continue
                }
                let kind = classifyWord(g, wordStart, &i, firstOnLine: firstOnLine, lineContinues: lineContinues, afterNew: afterNew)
                if let kind { emit(wordStart, i, kind) }
                afterNew = kind == .keyword && i - wordStart == 3 && matches(Self.new, at: wordStart)
                valueBefore = kind != .keyword || (g.regexLiterals && Self.valueKeywords.lookup(buffer, wordStart, i) != nil)
                continue
            }

            if isDigit(c) || (c == ASCII.dot && isDigit(unit(i + 1)) && !isIdentifierContinue(unit(i - 1), g)
                                && unit(i - 1) != ASCII.rparen && unit(i - 1) != ASCII.rbracket && unit(i - 1) != ASCII.dot) {
                let end = numberEnd(from: i)
                emit(i, end, .number)
                i = end
                valueBefore = true
                continue
            }

            if c == open { depth += 1 } else if let close, c == close { depth -= 1 }
            valueBefore = c == ASCII.rparen || c == ASCII.rbracket
            afterNew = false
            i += 1
        }
        return limit
    }

    private static let new = ASCII.units("new")

    private static let valueKeywords: KeywordTable = {
        var table = KeywordTable()
        table.add("this self super true false null nil undefined NaN Infinity", as: .keyword)
        return table
    }()

    /// The kind of the word at `start..<end`. May extend `end` (a Rust `macro!`).
    private func classifyWord(_ g: SyntaxGrammar, _ start: Int, _ end: inout Int, firstOnLine: Bool,
                              lineContinues: Bool, afterNew: Bool) -> SyntaxKind? {
        let next = unit(end)
        if g.rustLiterals, next == ASCII.bang, unit(end + 1) != ASCII.equal {
            end += 1
            return .preprocessor
        }
        if g.makeTargets, firstOnLine {
            let after = nextNonSpace(from: end)
            if unit(after) == ASCII.colon, unit(after + 1) != ASCII.equal, unit(after + 1) != ASCII.colon,
               g.keywords.lookup(buffer, start, end) == nil {
                return .tag
            }
        }
        switch g.assignments {
        case .none:
            break
        case .immediate:
            if next == ASCII.equal, unit(end + 1) != ASCII.equal { return .attribute }
            if next == ASCII.plus, unit(end + 1) == ASCII.equal { return .attribute }
        case .lineStart, .spaced:
            if g.assignments == .spaced || firstOnLine {
                var after = nextNonSpace(from: end)
                while unit(after) == ASCII.colon || unit(after) == ASCII.question || unit(after) == ASCII.plus
                        || (g.assignments == .lineStart && unit(after) == ASCII.bang) {
                    after += 1
                }
                if unit(after) == ASCII.equal, unit(after + 1) != ASCII.equal, unit(after + 1) != ASCII.gt,
                   after == nextNonSpace(from: end) || g.assignments == .lineStart {
                    return .attribute
                }
            }
        }
        if firstOnLine, !lineContinues, let kind = g.lineStartKeywords.lookup(buffer, start, end) {
            return kind
        }
        let member = unit(start - 1) == ASCII.dot && unit(start - 2) != ASCII.dot
        if let kind = (member ? g.memberKeywords : g.keywords).lookup(buffer, start, end) {
            return kind
        }
        guard isUppercase(buffer[start]) else { return nil }
        switch g.typeStyle {
        case .none:
            return nil
        case .capitalized:
            break
        case .capitalizedWords:
            if end - start > 1 {
                var hasLowercase = false
                for index in start + 1..<end where isLowercase(buffer[index]) {
                    hasLowercase = true
                    break
                }
                if !hasLowercase { return nil }
            }
        }
        if g.callsAreNotTypes, !afterNew, unit(nextNonSpace(from: end)) == ASCII.lparen { return nil }
        return .type
    }

    /// Comment and string rules for the unit at `index`. Returns the end of what matched.
    private mutating func applyRules(_ g: SyntaxGrammar, at index: Int) -> (Int, isString: Bool)? {
        for rule in g.dispatch[Int(buffer[index])] where matches(rule.open, at: index) {
            if rule.needsWordBoundary, index > 0 {
                let before = buffer[index - 1]
                if !(isSpace(before) || isNewline(before) || before == ASCII.semicolon || before == ASCII.pipe
                     || before == ASCII.amp || before == ASCII.lparen || before == ASCII.rparen) {
                    continue
                }
            }
            switch rule.kind {
            case .lineComment:
                let end = endOfLine(from: index)
                emit(index, end, .comment)
                return (end, false)
            case let .blockComment(close, nests):
                return (scanBlockComment(from: index, open: rule.open, close: close, nests: nests), false)
            case let .string(string):
                return (scanString(string, g, from: index, openCount: rule.open.count), true)
            }
        }
        return nil
    }

    mutating func scanBlockComment(from start: Int, open: [UInt16], close: [UInt16], nests: Bool) -> Int {
        var index = start + open.count
        var depth = 1
        while index < limit {
            if matches(close, at: index) {
                index += close.count
                depth -= 1
                if depth == 0 {
                    emit(start, index, .comment)
                    return index
                }
            } else if nests, matches(open, at: index) {
                index += open.count
                depth += 1
            } else {
                index += 1
            }
        }
        emit(start, limit, .comment)
        return limit
    }

    private mutating func scanString(_ rule: SyntaxGrammar.StringRule, _ g: SyntaxGrammar, from start: Int, openCount: Int) -> Int {
        var index = start + openCount
        var segment = start
        let escapeUnit: UInt16 = switch rule.escape {
        case .backslash: ASCII.backslash
        case let .unit(unit): unit
        case .none, .doubled: 0
        }
        let firstClose = rule.close.first ?? 0
        let firstCode = rule.codeOpen.first ?? 0
        while index < limit {
            let c = buffer[index]
            if c == firstClose, matches(rule.close, at: index) {
                if rule.escape == .doubled, matches(rule.close, at: index + rule.close.count) {
                    index += 2 * rule.close.count
                    continue
                }
                index += rule.close.count
                emit(segment, index, .string)
                return index
            }
            if isNewline(c), !rule.multiline {
                emit(segment, index, .string)
                return index
            }
            if c == firstCode, !rule.codeOpen.isEmpty, matches(rule.codeOpen, at: index) {
                if rule.bracesDoubled, unit(index + 1) == ASCII.lbrace {
                    index += 2
                    continue
                }
                let codeStart = index + rule.codeOpen.count
                guard nesting < Self.maximumNesting else {
                    index = codeStart
                    continue
                }
                emit(segment, codeStart, .string)
                nesting += 1
                let stop = scanCode(g, from: codeStart, close: rule.codeClose)
                nesting -= 1
                segment = stop
                index = min(stop + 1, limit)
                continue
            }
            if c == escapeUnit, escapeUnit != 0 {
                index += 2
                if unit(index - 1) == ASCII.cr, unit(index) == ASCII.lf { index += 1 }
                continue
            }
            if rule.bracesDoubled, c == ASCII.rbrace, unit(index + 1) == ASCII.rbrace {
                index += 2
                continue
            }
            if rule.variables, c < 0x80, g.stringSigils.contains(c) {
                let end = variableEnd(g, at: index)
                if end > index {
                    emit(segment, index, .string)
                    emit(index, end, .attribute)
                    index = end
                    segment = end
                    continue
                }
            }
            index += 1
        }
        emit(segment, limit, .string)
        return limit
    }

    static let maximumVariableLength = 256

    /// End of a variable such as `$name`, `${name}`, `$(NAME)` (make), `$?` or `@@count`; `index` when there is none.
    private func variableEnd(_ g: SyntaxGrammar, at index: Int) -> Int {
        var next = index + 1
        if buffer[index] == ASCII.at, unit(next) == ASCII.at { next += 1 }
        let first = unit(next)
        if first == ASCII.lbrace || (first == ASCII.lparen && g.makeVariables) {
            let closing = first == ASCII.lbrace ? ASCII.rbrace : ASCII.rparen
            var depth = 0
            var end = next
            // Bounded so a line full of unclosed `${` stays linear.
            let stop = min(limit, next + Self.maximumVariableLength)
            while end < stop, !isNewline(buffer[end]) {
                if buffer[end] == first {
                    depth += 1
                } else if buffer[end] == closing {
                    depth -= 1
                    if depth == 0 { return end + 1 }
                }
                end += 1
            }
            return index
        }
        if isLetter(first) || first == ASCII.underscore || first >= 0x80 {
            var end = next + 1
            while end < limit, isWordUnit(buffer[end]) || buffer[end] >= 0x80 { end += 1 }
            return end
        }
        if first != 0, buffer[index] == ASCII.dollar, g.sigilSpecials.contains(first) { return next + 1 }
        return index
    }

    /// Lua long brackets, Rust and C++ raw strings, Rust chars and lifetimes, `#[attributes]`,
    /// Perl POD and Ruby `=begin` blocks. Returns the end of what matched.
    private mutating func scanBeforeRules(_ g: SyntaxGrammar, at index: Int, firstOnLine: Bool) -> Int? {
        let c = buffer[index]
        if g.luaLongBrackets {
            if c == ASCII.minus, unit(index + 1) == ASCII.minus, let level = longBracketLevel(at: index + 2) {
                return scanLongBracket(from: index, bracket: index + 2, level: level, kind: .comment)
            }
            if c == ASCII.lbracket, let level = longBracketLevel(at: index) {
                return scanLongBracket(from: index, bracket: index, level: level, kind: .string)
            }
        }
        if g.hashStyle == .bracketAttribute, c == ASCII.hash,
           unit(index + 1) == ASCII.lbracket || (unit(index + 1) == ASCII.bang && unit(index + 2) == ASCII.lbracket) {
            let end = bracketEnd(from: index + (unit(index + 1) == ASCII.bang ? 2 : 1))
            emit(index, end, .attribute)
            return end
        }
        if g.lineBlocks != .none, firstOnLine, c == ASCII.equal, isLetter(unit(index + 1)) {
            let terminator = ASCII.units(g.lineBlocks == .perlPod ? "=cut" : "=end")
            if g.lineBlocks == .rubyBegin, !matches(ASCII.units("=begin"), at: index) { return nil }
            var line = afterNewline(endOfLine(from: index))
            while line < limit, !(matches(terminator, at: line) && !isWordUnit(unit(line + terminator.count))) {
                line = afterNewline(endOfLine(from: line))
            }
            let end = endOfLine(from: line)
            emit(index, end, .comment)
            return end
        }
        if g.cppRawStrings, c == ASCII.upperR || c == ASCII.upperL || c == ASCII.lowerU || c == ASCII.upperU {
            return cppRawString(at: index)
        }
        if g.rustLiterals {
            if c == ASCII.apostrophe { return rustQuote(g, at: index) }
            if c == ASCII.lowerR { return rawHashString(at: index, prefix: 1, swift: false) }
            if c == ASCII.lowerB || c == ASCII.lowerC, unit(index + 1) == ASCII.lowerR {
                return rawHashString(at: index, prefix: 2, swift: false)
            }
        }
        if g.hashStyle == .swift, c == ASCII.hash {
            return rawHashString(at: index, prefix: 0, swift: true)
        }
        return nil
    }

    /// `#include`, `#if` (C family, first on a line) and `#available`, `#Preview` (Swift).
    private mutating func scanHash(_ g: SyntaxGrammar, at index: Int, firstOnLine: Bool) -> Int? {
        switch g.hashStyle {
        case .preprocessor where firstOnLine:
            var end = nextNonSpace(from: index + 1)
            let word = end
            while end < limit, isWordUnit(buffer[end]) { end += 1 }
            emit(index, end, .preprocessor)
            let directive = Array(buffer[word..<end])
            if directive == ASCII.units("include") || directive == ASCII.units("import") || directive == ASCII.units("include_next") {
                let open = nextNonSpace(from: end)
                if unit(open) == ASCII.lt {
                    let lineEnd = endOfLine(from: open)
                    var close = open + 1
                    while close < lineEnd, buffer[close] != ASCII.gt { close += 1 }
                    if close < lineEnd {
                        emit(open, close + 1, .string)
                        return close + 1
                    }
                }
            }
            return end
        case .swift where isIdentifierStart(unit(index + 1), g):
            var end = index + 2
            while end < limit, isIdentifierContinue(buffer[end], g) { end += 1 }
            emit(index, end, .preprocessor)
            return end
        default:
            return nil
        }
    }

    /// End of a `[...]` group starting at `index`, skipping quoted strings; an unclosed group ends with its first line.
    private func bracketEnd(from index: Int) -> Int {
        var depth = 0
        var end = index
        while end < limit {
            let c = buffer[end]
            if c == ASCII.lbracket {
                depth += 1
            } else if c == ASCII.rbracket {
                depth -= 1
                if depth == 0 { return end + 1 }
            } else if c == ASCII.quote {
                end += 1
                while end < limit, buffer[end] != ASCII.quote {
                    end += buffer[end] == ASCII.backslash ? 2 : 1
                }
            }
            end += 1
        }
        return endOfLine(from: index)
    }

    private func longBracketLevel(at index: Int) -> Int? {
        guard unit(index) == ASCII.lbracket else { return nil }
        var end = index + 1
        while unit(end) == ASCII.equal { end += 1 }
        return unit(end) == ASCII.lbracket ? end - index - 1 : nil
    }

    private mutating func scanLongBracket(from start: Int, bracket: Int, level: Int, kind: SyntaxKind) -> Int {
        var index = bracket + level + 2
        while index < limit {
            if buffer[index] == ASCII.rbracket {
                var end = index + 1
                while end - index - 1 < level, unit(end) == ASCII.equal { end += 1 }
                if end - index - 1 == level, unit(end) == ASCII.rbracket {
                    emit(start, end + 1, kind)
                    return end + 1
                }
            }
            index += 1
        }
        emit(start, limit, kind)
        return limit
    }

    /// Swift `#"raw"#` and `#"""…"""#`, Rust `r"…"`, `r#"…"#`, `br"…"`.
    private mutating func rawHashString(at start: Int, prefix: Int, swift: Bool) -> Int? {
        var index = start + prefix
        var hashes = 0
        while unit(index) == ASCII.hash {
            hashes += 1
            index += 1
        }
        guard unit(index) == ASCII.quote, !(swift && hashes == 0) else { return nil }
        let quotes = swift && unit(index + 1) == ASCII.quote && unit(index + 2) == ASCII.quote ? 3 : 1
        let multiline = !swift || quotes == 3
        index += quotes
        while index < limit {
            let c = buffer[index]
            if c == ASCII.quote {
                var end = index
                while end - index < quotes, unit(end) == ASCII.quote { end += 1 }
                if end - index == quotes {
                    let quoteEnd = end
                    while end - quoteEnd < hashes, unit(end) == ASCII.hash { end += 1 }
                    if end - quoteEnd == hashes {
                        emit(start, end, .string)
                        return end
                    }
                }
            } else if !multiline, isNewline(c) {
                emit(start, index, .string)
                return index
            }
            index += 1
        }
        emit(start, limit, .string)
        return limit
    }

    /// C++ `R"delimiter(…)delimiter"`, with an optional `L`, `u`, `U` or `u8` prefix.
    private mutating func cppRawString(at start: Int) -> Int? {
        var index = start
        if unit(index) == ASCII.lowerU, unit(index + 1) == ASCII.eight {
            index += 2
        } else if unit(index) != ASCII.upperR {
            index += 1
        }
        guard unit(index) == ASCII.upperR, unit(index + 1) == ASCII.quote else { return nil }
        let delimiterStart = index + 2
        var paren = delimiterStart
        while paren < limit, paren - delimiterStart <= 16, buffer[paren] != ASCII.lparen,
              !isSpace(buffer[paren]), !isNewline(buffer[paren]), buffer[paren] != ASCII.backslash, buffer[paren] != ASCII.rparen {
            paren += 1
        }
        guard unit(paren) == ASCII.lparen else { return nil }
        let delimiter = Array(buffer[delimiterStart..<paren])
        var index2 = paren + 1
        while index2 < limit {
            if buffer[index2] == ASCII.rparen, matches(delimiter, at: index2 + 1), unit(index2 + 1 + delimiter.count) == ASCII.quote {
                let end = index2 + delimiter.count + 2
                emit(start, end, .string)
                return end
            }
            index2 += 1
        }
        emit(start, limit, .string)
        return limit
    }

    /// Rust `'a'`, `'\n'`, `'\u{1F600}'` are chars; `'a` is a lifetime.
    private mutating func rustQuote(_ g: SyntaxGrammar, at start: Int) -> Int? {
        let next = unit(start + 1)
        if next == ASCII.backslash {
            let lineEnd = endOfLine(from: start)
            var end = start + 3
            while end < lineEnd, end - start < 14, buffer[end] != ASCII.apostrophe { end += 1 }
            guard end < lineEnd, buffer[end] == ASCII.apostrophe else { return nil }
            emit(start, end + 1, .string)
            return end + 1
        }
        let width = next >= 0xD800 && next <= 0xDBFF ? 2 : 1
        if next != 0, !isNewline(next), next != ASCII.apostrophe, unit(start + 1 + width) == ASCII.apostrophe {
            emit(start, start + 2 + width, .string)
            return start + 2 + width
        }
        if isIdentifierStart(next, g) {
            var end = start + 2
            while end < limit, isIdentifierContinue(buffer[end], g) { end += 1 }
            emit(start, end, .attribute)
            return end
        }
        return nil
    }

    private enum RegexScan {
        case none
        case found(Int)
        /// No closing `/` before the line ends at this index.
        case unterminated(Int)
    }

    private static let perlQuoteWords: KeywordTable = {
        var table = KeywordTable()
        table.add("q qq qw qr qx m s tr y", as: .string)
        return table
    }()

    /// Perl quote-like operators: `q(…)`, `qq{…}`, `qw[…]`, `qr/…/`, `m!…!`, `s/…/…/g`, `tr{…}{…}`.
    /// Returns the end, or nil when the word at `start..<end` is not one.
    private mutating func perlQuoteLike(_ start: Int, _ end: Int) -> Int? {
        guard Self.perlQuoteWords.lookup(buffer, start, end) != nil else { return nil }
        let before = unit(start - 1)
        guard before != ASCII.dollar, before != ASCII.at, before != ASCII.percent, before != ASCII.amp, before != ASCII.gt,
              before != ASCII.colon, before != ASCII.minus, before != ASCII.backslash else { return nil }
        let open = unit(end)
        guard open > ASCII.space, open < 0x7F, !isWordUnit(open), !Self.perlNonDelimiters.contains(open) else { return nil }
        var index = delimitedEnd(from: end)
        let word = Array(buffer[start..<end])
        if word == Self.perlSubstitute || word == Self.perlTransliterate || word == Self.perlY, index < limit {
            if open == ASCII.lparen || open == ASCII.lbracket || open == ASCII.lbrace || open == ASCII.lt {
                var second = index
                while second < limit, isSpace(buffer[second]) || isNewline(buffer[second]) { second += 1 }
                let next = unit(second)
                if next == ASCII.lparen || next == ASCII.lbracket || next == ASCII.lbrace || next == ASCII.lt || next == ASCII.slash {
                    index = delimitedEnd(from: second)
                }
            } else {
                index = delimitedEnd(from: index - 1)
            }
        }
        while index < limit, isLetter(buffer[index]) { index += 1 }
        emit(start, index, .string)
        return index
    }

    private static let perlNonDelimiters = ASCII.units("=,;)]}>-$:")
    private static let perlSubstitute = ASCII.units("s")
    private static let perlTransliterate = ASCII.units("tr")
    private static let perlY = ASCII.units("y")

    /// From an opening delimiter at `index`: the index after its closing delimiter, or `limit`.
    /// Bracket pairs nest; a backslash escapes the next unit.
    private func delimitedEnd(from index: Int) -> Int {
        let open = buffer[index]
        let close: UInt16 = switch open {
        case ASCII.lparen: ASCII.rparen
        case ASCII.lbracket: ASCII.rbracket
        case ASCII.lbrace: ASCII.rbrace
        case ASCII.lt: ASCII.gt
        default: open
        }
        var depth = 1
        var position = index + 1
        while position < limit {
            let c = buffer[position]
            if c == ASCII.backslash {
                position += 2
                continue
            }
            if c == close {
                depth -= 1
                if depth == 0 { return position + 1 }
            } else if c == open, open != close {
                depth += 1
            }
            position += 1
        }
        return limit
    }

    /// A JavaScript, Ruby or Perl `/regex/flags`, where a value cannot precede it.
    private func regexEnd(from start: Int) -> RegexScan {
        let next = unit(start + 1)
        guard next != ASCII.slash, next != ASCII.star, next != ASCII.space, next != 0, !isNewline(next) else { return .none }
        var index = start + 1
        var inClass = false
        while index < limit {
            let c = buffer[index]
            if isNewline(c) { return .unterminated(index) }
            if c == ASCII.backslash {
                index += 2
                continue
            }
            if c == ASCII.lbracket {
                inClass = true
            } else if c == ASCII.rbracket {
                inClass = false
            } else if c == ASCII.slash, !inClass {
                index += 1
                while index < limit, isLetter(buffer[index]) { index += 1 }
                return .found(index)
            }
            index += 1
        }
        return .unterminated(limit)
    }

    private func heredocStart(_ g: SyntaxGrammar, at start: Int) -> (Int, Heredoc)? {
        var index = start + 2
        // `<<<` is a here-string.
        if unit(index) == ASCII.lt || unit(start - 1) == ASCII.lt { return nil }
        var indented = false
        if unit(index) == ASCII.minus || (g.heredocs == .script && unit(index) == ASCII.tilde) {
            indented = true
            index += 1
        }
        if g.heredocs == .shell { index = nextNonSpace(from: index) }
        var quote: UInt16 = 0
        if unit(index) == ASCII.apostrophe || unit(index) == ASCII.quote {
            quote = buffer[index]
            index += 1
        }
        let wordStart = index
        while index < limit, isWordUnit(buffer[index]) || (g.heredocs == .shell && buffer[index] == ASCII.minus) { index += 1 }
        guard index > wordStart, index - wordStart <= 64 else { return nil }
        if quote != 0 {
            guard unit(index) == quote else { return nil }
        } else if g.heredocs == .script, !(isUppercase(buffer[wordStart]) || buffer[wordStart] == ASCII.underscore) {
            return nil
        }
        let heredoc = Heredoc(delimiter: Array(buffer[wordStart..<index]), indented: indented)
        return (quote != 0 ? index + 1 : index, heredoc)
    }

    /// Emits heredoc bodies that start after the line break at `index`; returns the line break after the last terminator.
    private mutating func scanHeredocBodies(_ heredocs: [Heredoc], at index: Int) -> Int {
        var position = index
        for heredoc in heredocs {
            guard position < limit else { break }
            let bodyStart = afterNewline(position)
            var line = bodyStart
            var found = false
            while line < limit {
                let lineEnd = endOfLine(from: line)
                var text = line
                if heredoc.indented {
                    while text < lineEnd, isSpace(buffer[text]) { text += 1 }
                }
                if lineEnd - text == heredoc.delimiter.count, matches(heredoc.delimiter, at: text) {
                    emit(bodyStart, lineEnd, .string)
                    position = lineEnd
                    found = true
                    break
                }
                line = afterNewline(lineEnd)
            }
            if !found {
                emit(bodyStart, limit, .string)
                return limit
            }
        }
        return position
    }

    /// Integers, floats, hex/binary/octal, digit separators, exponents and type suffixes.
    func numberEnd(from start: Int) -> Int {
        var index = start
        let radix = unit(index + 1) | 0x20
        if buffer[index] == ASCII.zero, radix == 0x78 || radix == 0x62 || radix == 0x6F,
           isHexDigit(unit(index + 2)) || unit(index + 2) == ASCII.underscore {
            index += 2
            while index < limit, isHexDigit(buffer[index]) || buffer[index] == ASCII.underscore { index += 1 }
            if radix == 0x78 {
                if unit(index) == ASCII.dot, isHexDigit(unit(index + 1)) {
                    index += 1
                    while index < limit, isHexDigit(buffer[index]) || buffer[index] == ASCII.underscore { index += 1 }
                }
                if unit(index) | 0x20 == 0x70 { index = exponentEnd(index) }
            }
        } else {
            while index < limit, isDigit(buffer[index]) || buffer[index] == ASCII.underscore { index += 1 }
            if unit(index) == ASCII.dot, isDigit(unit(index + 1)) {
                index += 1
                while index < limit, isDigit(buffer[index]) || buffer[index] == ASCII.underscore { index += 1 }
            }
            if unit(index) | 0x20 == 0x65 { index = exponentEnd(index) }
        }
        while index < limit, isWordUnit(buffer[index]) { index += 1 }
        return index
    }

    /// After an `e` or `p` at `index`: the end of its signed digits, or `index` when there are none.
    private func exponentEnd(_ index: Int) -> Int {
        var end = index + 1
        if unit(end) == ASCII.plus || unit(end) == ASCII.minus { end += 1 }
        guard isDigit(unit(end)) else { return index }
        while end < limit, isDigit(buffer[end]) || buffer[end] == ASCII.underscore { end += 1 }
        return end
    }
}
