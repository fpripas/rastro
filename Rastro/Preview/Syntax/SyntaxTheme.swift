import AppKit

/// Token colors in the spirit of Xcode's default light and dark themes. Every color resolves
/// per appearance and keeps at least 4.5:1 contrast against `NSColor.textBackgroundColor`.
/// Syntax colors are decorative, so color is the only cue here.
enum SyntaxTheme {
    static func color(for kind: SyntaxKind) -> NSColor {
        switch kind {
        case .keyword: keyword
        case .type: type
        case .string: string
        case .number: number
        case .comment: comment
        case .attribute: attribute
        case .tag: tag
        case .preprocessor: preprocessor
        case .inserted: inserted
        case .deleted: deleted
        }
    }

    /// The code as an attributed string in `font`, with `NSColor.textColor` as the base color and
    /// token colors applied. The string is the code unchanged.
    static func attributedString(_ code: String, language: SyntaxLanguage?, font: NSFont) -> NSAttributedString {
        let result = NSMutableAttributedString(string: code, attributes: [.font: font, .foregroundColor: NSColor.textColor])
        if let language {
            applyColors(SyntaxHighlighter.tokens(in: code, language: language), to: result)
        }
        return result
    }

    /// Sets the foreground color of each token's range; wrap a text storage in
    /// `beginEditing()`/`endEditing()` so the colors land in one batch.
    static func applyColors(_ tokens: [SyntaxToken], to text: NSMutableAttributedString) {
        let length = text.length
        for token in tokens where NSMaxRange(token.range) <= length {
            text.addAttribute(.foregroundColor, value: color(for: token.kind), range: token.range)
        }
    }

    private static let keyword = dynamic(light: 0x9B2393, dark: 0xFC5FA3)
    private static let type = dynamic(light: 0x0B6E75, dark: 0x5DD8C8)
    private static let string = dynamic(light: 0xC41A16, dark: 0xFC6A5D)
    private static let number = dynamic(light: 0x1C00CF, dark: 0xD9C97C)
    private static let comment = dynamic(light: 0x5A6B5D, dark: 0x8C9C8F)
    private static let attribute = dynamic(light: 0x7A5A00, dark: 0xD9A55F)
    private static let tag = dynamic(light: 0x6C36B5, dark: 0xC29AF2)
    private static let preprocessor = dynamic(light: 0x7A4A1C, dark: 0xFD8F3F)
    private static let inserted = dynamic(light: 0x1A6B2A, dark: 0x6BD37E)
    private static let deleted = dynamic(light: 0xB31D28, dark: 0xFF7B72)

    private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        let lightColor = srgb(light), darkColor = srgb(dark)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkColor : lightColor
        }
    }

    private static func srgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
