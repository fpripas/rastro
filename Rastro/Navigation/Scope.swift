import Foundation

/// What the navigation pane is rooted at: the list of Locations or one filesystem folder.
enum Scope: Hashable, Sendable {
    case locations
    case folder(URL)

    var folderURL: URL? {
        if case .folder(let url) = self { return url }
        return nil
    }

    static func == (lhs: Scope, rhs: Scope) -> Bool {
        switch (lhs, rhs) {
        case (.locations, .locations): true
        case (.folder(let a), .folder(let b)): a.pathKey == b.pathKey
        default: false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .locations: hasher.combine(0)
        case .folder(let url): hasher.combine(url.pathKey)
        }
    }
}
