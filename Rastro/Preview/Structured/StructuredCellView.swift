import AppKit

/// A single-line, truncating text cell shared by the JSON outline and the CSV table.
final class StructuredTextCellView: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.usesSingleLineMode = true
        label.cell?.truncatesLastVisibleLine = true
        label.allowsExpansionToolTips = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(text: String, font: NSFont, color: NSColor, alignment: NSTextAlignment = .natural,
                   toolTip: String?, accessibilityLabel: String?) {
        label.stringValue = text
        label.font = font
        label.textColor = color
        label.alignment = alignment
        self.toolTip = toolTip
        setAccessibilityLabel(accessibilityLabel)
    }
}

/// The outline used by the JSON view: Edit ▸ Copy copies the selected value's source text.
final class StructuredOutlineView: NSOutlineView {
    var onCopy: (() -> Void)?

    @objc func copy(_ sender: Any?) {
        onCopy?()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return onCopy != nil && selectedRow >= 0 }
        return super.validateUserInterfaceItem(item)
    }
}

/// The table used by the CSV view: Edit ▸ Copy copies the selected rows as tab-separated text.
final class StructuredTableView: NSTableView {
    var onCopy: (() -> Void)?

    @objc func copy(_ sender: Any?) {
        onCopy?()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return onCopy != nil && !selectedRowIndexes.isEmpty }
        return super.validateUserInterfaceItem(item)
    }
}

/// Display helpers shared by the structured views.
enum StructuredText {
    /// Characters shown in a cell; the cell truncates long values anyway.
    static let cellLimit = 512
    /// Characters shown in a tooltip.
    static let toolTipLimit = 2_000

    /// One line for a cell: line breaks become ⏎, tabs ⇥, other control characters their control
    /// pictures (␀…␟), so a value never wraps or hides characters. Long text is cut at `limit`.
    static func singleLine(_ text: String, limit: Int = cellLimit) -> String {
        let text = truncated(text, limit: limit)
        guard text.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }) else { return text }
        var result = String.UnicodeScalarView()
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            defer { previousWasCR = scalar == "\r" }
            switch scalar.value {
            case 0x0A where previousWasCR:
                continue
            case 0x0A, 0x0D:
                result.append("⏎")
            case 0x09:
                result.append("⇥")
            case 0x00..<0x20:
                result.append(Unicode.Scalar(0x2400 + scalar.value) ?? "\u{FFFD}")
            case 0x7F:
                result.append("␡")
            default:
                result.append(scalar)
            }
        }
        return String(result)
    }

    /// The full value for a tooltip, cut at `toolTipLimit`; nil when empty.
    static func toolTip(_ text: String) -> String? {
        text.isEmpty ? nil : truncated(text, limit: toolTipLimit)
    }

    /// The first `limit` characters and an ellipsis, without walking the rest of a long string.
    static func truncated(_ text: String, limit: Int) -> String {
        guard let end = text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex), end < text.endIndex else {
            return text
        }
        return String(text[..<end]) + "…"
    }

    /// Row height for a font: its line height plus a little air, scaled with the font.
    @MainActor
    static func rowHeight(for font: NSFont) -> CGFloat {
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        return (lineHeight + max(3, font.pointSize * 0.3)).rounded(.up)
    }

    /// Width of the widest of `texts` in `font`. Only the longest few strings are measured.
    @MainActor
    static func widestWidth(of texts: some Sequence<String>, font: NSFont, sampleCount: Int = 8) -> CGFloat {
        var longest: [(length: Int, text: String)] = []
        for text in texts {
            let length = text.utf16.count
            if longest.count < sampleCount {
                longest.append((length, text))
                if longest.count == sampleCount { longest.sort { $0.length > $1.length } }
            } else if length > longest[sampleCount - 1].length {
                longest[sampleCount - 1] = (length, text)
                longest.sort { $0.length > $1.length }
            }
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        return longest.reduce(0) { widest, entry in
            max(widest, (entry.text as NSString).size(withAttributes: attributes).width.rounded(.up))
        }
    }
}
