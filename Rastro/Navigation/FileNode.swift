import Foundation

/// One row in the navigation outline. Reference type: NSOutlineView tracks rows by identity.
@MainActor
final class FileNode {
    enum Kind {
        case root
        case location(Location)
        case entry
        case message
    }

    let kind: Kind
    var item: FileItem
    weak var parent: FileNode?

    /// Every entry in the folder, hidden ones included. nil until first listed.
    var children: [FileNode]?
    /// What the outline currently shows for this node (children filtered, or a message row).
    var displayChildren: [FileNode] = []
    var errorMessage: String?
    var isLoading = false
    var showsLoadingRow = false
    var loadGeneration = 0
    var loadTask: Task<Void, Never>?
    /// Remembered so expansion survives hiding/showing and history navigation.
    var isExpanded = false

    let message: String
    private var messageNodes: [String: FileNode] = [:]

    deinit { loadTask?.cancel() }

    init(kind: Kind, item: FileItem, parent: FileNode? = nil) {
        self.kind = kind
        self.item = item
        self.parent = parent
        self.message = ""
    }

    private init(message: String, parent: FileNode) {
        kind = .message
        // In-memory only; identified by object, never resolved on disk.
        item = FileItem(url: parent.item.url, name: message, isDirectory: false)
        self.parent = parent
        self.message = message
    }

    var isExpandable: Bool {
        switch kind {
        case .root: true
        case .location: true
        case .entry: item.isExpandable
        case .message: false
        }
    }

    var isMessage: Bool {
        if case .message = kind { return true }
        return false
    }

    /// A stable placeholder row, reused so the outline doesn't flicker on refresh.
    func messageNode(_ text: String) -> FileNode {
        if let node = messageNodes[text] { return node }
        let node = FileNode(message: text, parent: self)
        messageNodes[text] = node
        return node
    }

    /// Ancestors from the parent up to the root.
    var ancestors: [FileNode] {
        var result: [FileNode] = []
        var current = parent
        while let node = current {
            result.append(node)
            current = node.parent
        }
        return result
    }
}
