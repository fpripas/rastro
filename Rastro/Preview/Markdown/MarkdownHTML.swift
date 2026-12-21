import Foundation

/// The small part of HTML that Markdown files use for layout, read as data: images, links, line
/// breaks, emphasis, code, headings and centering. Nothing is executed or fetched. Elements that
/// carry code or embedded content (script, style, iframe, object…) are dropped with everything
/// inside them; any other tag is dropped and its text kept. Comments are dropped.
enum MarkdownHTML {
    struct Tag: Equatable {
        let name: String
        let isClosing: Bool
        let isSelfClosing: Bool
        let attributes: [String: String]
    }

    /// Elements whose contents are never shown.
    static let droppedElements: Set<String> = ["script", "style", "iframe", "object", "embed", "template", "noscript", "svg", "math", "canvas", "video", "audio", "head", "title", "frame", "frameset"]
    static let blockElements: Set<String> = ["p", "div", "section", "article", "header", "footer", "center", "details", "summary", "li", "ul", "ol", "table", "tr", "blockquote", "figure", "figcaption", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "dd", "dt", "dl", "pre"]

    /// Parses one tag such as `<img src="a.png" alt='A' width=200 />`. nil for comments,
    /// declarations and anything that isn't a well-formed tag.
    static func tag(_ text: Substring) -> Tag? {
        var chars = Substring(text)
        guard chars.hasPrefix("<"), chars.hasSuffix(">"), !chars.hasPrefix("<!"), !chars.hasPrefix("<?") else { return nil }
        chars = chars.dropFirst().dropLast()
        var isClosing = false
        if chars.hasPrefix("/") { isClosing = true; chars = chars.dropFirst() }
        var isSelfClosing = false
        if chars.hasSuffix("/") { isSelfClosing = true; chars = chars.dropLast() }
        let name = chars.prefix { $0.isLetter || $0.isNumber || $0 == "-" }
        guard !name.isEmpty, name.first!.isLetter else { return nil }
        var rest = chars.dropFirst(name.count)
        var attributes: [String: String] = [:]
        while true {
            rest = rest.drop { $0.isWhitespace }
            guard !rest.isEmpty else { break }
            let key = rest.prefix { !$0.isWhitespace && $0 != "=" && $0 != ">" && $0 != "/" }
            guard !key.isEmpty else { rest = rest.dropFirst(); continue }
            rest = rest.dropFirst(key.count).drop { $0.isWhitespace }
            var value = ""
            if rest.first == "=" {
                rest = rest.dropFirst().drop { $0.isWhitespace }
                if let quote = rest.first, quote == "\"" || quote == "'" {
                    let body = rest.dropFirst().prefix { $0 != quote }
                    value = String(body)
                    rest = rest.dropFirst(body.count + 1)
                    if rest.first == quote { rest = rest.dropFirst() }
                } else {
                    let body = rest.prefix { !$0.isWhitespace }
                    value = String(body)
                    rest = rest.dropFirst(body.count)
                }
            }
            let lowered = key.lowercased()
            if attributes[lowered] == nil { attributes[lowered] = decodeEntities(value) }
        }
        let lowered = name.lowercased()
        let voids: Set<String> = ["img", "br", "hr", "source", "wbr", "meta", "link", "input"]
        return Tag(name: lowered, isClosing: isClosing, isSelfClosing: isSelfClosing || voids.contains(lowered), attributes: attributes)
    }

    /// An image from an `<img>` tag, resolved against the document.
    static func image(_ tag: Tag, baseURL: URL, link: URL?) -> MarkdownImage? {
        guard tag.name == "img", let source = tag.attributes["src"], !source.isEmpty else { return nil }
        return MarkdownImage(url: resolve(source, baseURL: baseURL), alt: tag.attributes["alt"] ?? "",
                             width: dimension(tag.attributes["width"]), height: dimension(tag.attributes["height"]), link: link)
    }

    /// A URL from an attribute, relative to the document. Spaces and other unescaped characters are allowed.
    static func resolve(_ value: String, baseURL: URL) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed, relativeTo: baseURL) { return url.absoluteURL }
        let allowed = CharacterSet.urlFragmentAllowed.union(.urlPathAllowed).union(CharacterSet(charactersIn: "#?"))
        guard let escaped = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: escaped, relativeTo: baseURL)?.absoluteURL
    }

    /// `200`, `200px` or `50%` (percentages are ignored: the view decides).
    static func dimension(_ value: String?) -> Double? {
        guard let value = value?.trimmingCharacters(in: .whitespaces).lowercased(), !value.hasSuffix("%") else { return nil }
        let number = value.hasSuffix("px") ? String(value.dropLast(2)) : value
        guard let result = Double(number), result > 0, result < 20_000 else { return nil }
        return result
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "&", let semicolon = text[index...].prefix(12).firstIndex(of: ";") {
                let name = text[text.index(after: index)..<semicolon]
                if let scalar = entity(name) {
                    result.unicodeScalars.append(scalar)
                    index = text.index(after: semicolon)
                    continue
                }
            }
            result.append(text[index])
            index = text.index(after: index)
        }
        return result
    }

    private static func entity(_ name: Substring) -> Unicode.Scalar? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return "\u{00A0}"
        case "copy": return "©"
        case "reg": return "®"
        case "mdash": return "—"
        case "ndash": return "–"
        case "hellip": return "…"
        default:
            if name.hasPrefix("#x") || name.hasPrefix("#X"), let value = UInt32(name.dropFirst(2), radix: 16) { return Unicode.Scalar(value) }
            if name.hasPrefix("#"), let value = UInt32(name.dropFirst()) { return Unicode.Scalar(value) }
            return nil
        }
    }

    /// Splits HTML into text and tag tokens. Comments are removed.
    static func tokens(_ html: String) -> [Substring] {
        var result: [Substring] = []
        var index = html.startIndex
        var textStart = index
        while index < html.endIndex {
            if html[index] == "<" {
                if html[index...].hasPrefix("<!--") {
                    if textStart < index { result.append(html[textStart..<index]) }
                    let end = html[index...].range(of: "-->")?.upperBound ?? html.endIndex
                    index = end
                    textStart = index
                    continue
                }
                if let close = html[index...].firstIndex(of: ">") {
                    let candidate = html[index...close]
                    if tag(candidate) != nil || candidate.hasPrefix("<!") || candidate.hasPrefix("<?") {
                        if textStart < index { result.append(html[textStart..<index]) }
                        result.append(candidate)
                        index = html.index(after: close)
                        textStart = index
                        continue
                    }
                }
            }
            index = html.index(after: index)
        }
        if textStart < html.endIndex { result.append(html[textStart...]) }
        return result
    }

    /// An HTML block as inline content: text with emphasis and links, images, and line breaks for
    /// block boundaries. nil when nothing visible remains (only comments or empty tags).
    static func block(_ html: String, baseURL: URL) -> MarkdownHTMLBlock? {
        var builder = InlineHTMLState(baseURL: baseURL)
        var isCentered = false
        var headingLevel: Int?
        for token in tokens(html) {
            if token.hasPrefix("<"), let tag = tag(token) {
                if !tag.isClosing {
                    if tag.attributes["align"]?.lowercased() == "center" || tag.name == "center" { isCentered = true }
                    if headingLevel == nil, tag.name.count == 2, tag.name.hasPrefix("h"), let level = Int(tag.name.dropFirst()), (1...6).contains(level) {
                        headingLevel = level
                    }
                }
                builder.apply(tag)
            } else if !token.hasPrefix("<!"), !token.hasPrefix("<?") {
                builder.appendText(String(token), collapsingWhitespace: true)
            }
        }
        let inline = builder.finish()
        guard !inline.isVisuallyEmpty || !inline.anchors.isEmpty else { return nil }
        return MarkdownHTMLBlock(inline: inline, isCentered: isCentered, headingLevel: headingLevel, anchors: inline.anchors)
    }
}

/// An HTML block reduced to what Rastro shows.
struct MarkdownHTMLBlock: Sendable {
    var inline: MarkdownInline
    var isCentered: Bool
    var headingLevel: Int?
    /// `<a name>` and `id` targets, so `#links` to them work.
    var anchors: [String]
}

/// Applies HTML tags to a run of inline content. Used for HTML blocks and for inline HTML inside
/// Markdown paragraphs, which the parser reports as separate runs.
struct InlineHTMLState {
    let baseURL: URL
    private(set) var segments: [MarkdownInline.Segment] = []
    /// `<a name>` and `id` targets met along the way.
    private(set) var anchors: [String] = []
    private var bold = 0
    private var italic = 0
    private var code = 0
    private var strike = 0
    private var links: [URL?] = []
    private var dropDepth = 0
    private var pendingBreak = false

    init(baseURL: URL) { self.baseURL = baseURL }

    var currentLink: URL? { links.last ?? nil }
    var isDropping: Bool { dropDepth > 0 }

    mutating func apply(_ tag: MarkdownHTML.Tag) {
        if MarkdownHTML.droppedElements.contains(tag.name) {
            if tag.isSelfClosing { return }
            dropDepth = max(0, dropDepth + (tag.isClosing ? -1 : 1))
            return
        }
        guard dropDepth == 0 else { return }
        if !tag.isClosing {
            for key in tag.name == "a" ? ["name", "id"] : ["id"] {
                if let anchor = tag.attributes[key], !anchor.isEmpty, !anchors.contains(anchor) { anchors.append(anchor) }
            }
        }
        let delta = tag.isClosing ? -1 : (tag.isSelfClosing ? 0 : 1)
        switch tag.name {
        case "b", "strong", "summary", "th": bold = max(0, bold + delta)
        case "i", "em", "cite", "var": italic = max(0, italic + delta)
        case "code", "kbd", "samp", "tt": code = max(0, code + delta)
        case "s", "del", "strike": strike = max(0, strike + delta)
        case "a":
            if tag.isClosing {
                if !links.isEmpty { links.removeLast() }
            } else if !tag.isSelfClosing {
                links.append(tag.attributes["href"].flatMap { MarkdownHTML.resolve($0, baseURL: baseURL) })
            }
        case "br":
            appendBreak()
        case "img":
            if let image = MarkdownHTML.image(tag, baseURL: baseURL, link: currentLink) {
                flushBreak()
                segments.append(.image(image))
            }
        default:
            if MarkdownHTML.blockElements.contains(tag.name) { pendingBreak = hasContent }
        }
    }

    mutating func appendText(_ raw: String, collapsingWhitespace: Bool) {
        guard dropDepth == 0 else { return }
        var text = MarkdownHTML.decodeEntities(raw)
        if collapsingWhitespace {
            text = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" })
                .filter { !$0.isEmpty }.joined(separator: " ")
                .prefixingSpace(raw.first.map(\.isWhitespace) == true)
                .suffixingSpace(raw.last.map(\.isWhitespace) == true && raw.contains { !$0.isWhitespace })
            if !hasContent || pendingBreak { text = String(text.drop { $0 == " " }) }
            guard !text.isEmpty else { return }
        }
        flushBreak()
        var attributed = AttributedString(text)
        var intent: InlinePresentationIntent = []
        if bold > 0 { intent.insert(.stronglyEmphasized) }
        if italic > 0 { intent.insert(.emphasized) }
        if code > 0 { intent.insert(.code) }
        if strike > 0 { intent.insert(.strikethrough) }
        if !intent.isEmpty { attributed.inlinePresentationIntent = intent }
        if let link = currentLink { attributed.link = link }
        segments.append(.text(attributed))
    }

    /// Adds Markdown-formatted text that follows inline HTML tags (bold, links) inside a paragraph.
    mutating func appendMarkdown(_ text: AttributedString) {
        guard dropDepth == 0 else { return }
        flushBreak()
        var text = text
        if bold > 0 || italic > 0 || code > 0 || strike > 0 || currentLink != nil {
            for run in text.runs {
                var intent = run.inlinePresentationIntent ?? []
                if bold > 0 { intent.insert(.stronglyEmphasized) }
                if italic > 0 { intent.insert(.emphasized) }
                if code > 0 { intent.insert(.code) }
                if strike > 0 { intent.insert(.strikethrough) }
                text[run.range].inlinePresentationIntent = intent.isEmpty ? nil : intent
                if run.link == nil, let link = currentLink { text[run.range].link = link }
            }
        }
        segments.append(.text(text))
    }

    mutating func appendSegment(_ segment: MarkdownInline.Segment) {
        guard dropDepth == 0 else { return }
        flushBreak()
        segments.append(segment)
    }

    mutating func appendBreak() {
        guard dropDepth == 0 else { return }
        segments.append(.text(AttributedString("\u{2028}")))
    }

    private var hasContent: Bool { !segments.isEmpty }

    private mutating func flushBreak() {
        if pendingBreak, hasContent { segments.append(.text(AttributedString("\u{2028}"))) }
        pendingBreak = false
    }

    func finish() -> MarkdownInline {
        // Drop trailing breaks.
        var result = segments
        while case .text(let text)? = result.last, String(text.characters).allSatisfy({ $0.isWhitespace || $0 == "\u{2028}" }) {
            result.removeLast()
        }
        return MarkdownInline(segments: result, anchors: anchors)
    }
}

private extension String {
    func prefixingSpace(_ flag: Bool) -> String { flag && !isEmpty ? " " + self : (flag ? " " : self) }
    func suffixingSpace(_ flag: Bool) -> String { flag && !hasSuffix(" ") ? self + " " : self }
}
