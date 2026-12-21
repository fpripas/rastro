import Foundation

/// Documents opened by following links from a Markdown preview, in order. The first is the
/// document the trail started from; the last is the one shown. Following a link to a document
/// already in the trail goes back to it instead of adding it again, so the trail never repeats.
struct DocumentTrail: Equatable {
    private(set) var items: [URL]
    /// Documents Back moved away from, most recent last, for Forward.
    private(set) var forwardItems: [URL] = []

    init(root: URL) {
        items = [root.normalizedFileURL]
    }

    var current: URL { items[items.count - 1] }

    /// The trail is shown, and decides what the preview shows, once it holds more than its start.
    var isActive: Bool { items.count > 1 }
    var canGoBack: Bool { isActive }
    var canGoForward: Bool { !forwardItems.isEmpty }

    mutating func follow(_ url: URL) {
        let file = url.normalizedFileURL
        forwardItems = []
        if let index = items.firstIndex(where: { $0.pathKey == file.pathKey }) {
            items.removeSubrange((index + 1)...)
        } else {
            items.append(file)
        }
    }

    mutating func goBack() {
        guard isActive else { return }
        forwardItems.append(items.removeLast())
    }

    mutating func goForward() {
        guard let next = forwardItems.popLast() else { return }
        items.append(next)
    }

    /// Goes back to an earlier document, as if Back were chosen until it is shown.
    mutating func goBack(to index: Int) {
        guard items.indices.contains(index) else { return }
        while items.count - 1 > index { goBack() }
    }
}

/// A heading to scroll to once the document it belongs to is shown.
struct AnchorRequest: Equatable {
    let url: URL
    let fragment: String
    /// Distinguishes two requests for the same heading.
    let id: Int
}
