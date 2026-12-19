import Foundation

/// A bounded back/forward stack, like a browser's.
struct NavigationHistory<Entry> {
    private(set) var entries: [Entry] = []
    private(set) var index = -1
    let limit: Int

    init(limit: Int = 100) {
        precondition(limit > 0)
        self.limit = limit
    }

    var current: Entry? { entries.indices.contains(index) ? entries[index] : nil }
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index >= 0 && index < entries.count - 1 }

    /// Records a new entry after the current one, discarding any forward entries.
    mutating func visit(_ entry: Entry) {
        if index < entries.count - 1 {
            entries.removeSubrange((index + 1)...)
        }
        entries.append(entry)
        if entries.count > limit {
            entries.removeFirst(entries.count - limit)
        }
        index = entries.count - 1
    }

    /// Updates the current entry in place, for example with its latest selection.
    mutating func replaceCurrent(_ entry: Entry) {
        guard entries.indices.contains(index) else { return visit(entry) }
        entries[index] = entry
    }

    mutating func goBack() -> Entry? {
        guard canGoBack else { return nil }
        index -= 1
        return entries[index]
    }

    mutating func goForward() -> Entry? {
        guard canGoForward else { return nil }
        index += 1
        return entries[index]
    }
}
