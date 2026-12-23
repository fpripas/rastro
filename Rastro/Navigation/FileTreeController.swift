import AppKit

@MainActor
protocol FileTreeControllerDelegate: AnyObject {
    func fileTree(_ tree: FileTreeController, didSelect url: URL?)
    /// A single click on a row, after any selection change it made; also sent when the row was
    /// already selected.
    func fileTree(_ tree: FileTreeController, didClick url: URL)
    func fileTree(_ tree: FileTreeController, didTogglePinOf url: URL)
    func fileTree(_ tree: FileTreeController, didOpenFolder url: URL)
    func fileTreeDidRequestPreviewFocus(_ tree: FileTreeController)
    func fileTreeDidRequestParent(_ tree: FileTreeController)
    func fileTreeDidRequestBack(_ tree: FileTreeController)
    func fileTreeDidRequestForward(_ tree: FileTreeController)
}

/// Owns the navigation outline: lazy, asynchronous folder loading, live updates for visible
/// folders, the hidden-file filter, and restoring expansion/selection across navigation.
@MainActor
final class FileTreeController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    weak var delegate: FileTreeControllerDelegate?

    let outlineView = FileOutlineView()
    let scrollView = NSScrollView()

    private(set) var scope: Scope = .locations
    private(set) var root: FileNode
    private var locations: [Location] = []
    private var pinnedFolders: [URL] = []
    private var pinned: [FileItem] = []
    private var pinnedKeys: Set<String> = []
    /// Pinned folders known to be repository roots, for their icon.
    private var pinnedRepositories: Set<String> = []
    private var pinnedChecks: [Task<Void, Never>] = []
    private(set) var showsHiddenFiles = false

    /// Trees of the scopes left behind, most recent last, so going back to one shows it at once as
    /// it was. Nothing in them is watched; they are refreshed when shown again.
    private var keptTrees: [(scope: Scope, root: FileNode)] = []
    /// Scopes whose tree is kept however many others are visited.
    var alwaysKeptScopes: Set<Scope> = []
    static let maximumOtherKeptTrees = 5

    private var pendingExpansion: Set<String> = []
    private var pendingSelection: String?
    private var suppressSelectionCallbacks = 0
    private var isRestoringExpansion = false

    private var watchers: [String: FileSystemWatcher] = [:]
    private var refreshTasks: [String: Task<Void, Never>] = [:]
    private var openWithTask: Task<Void, Never>?
    private var openWithGeneration = 0
    private let readDirectory: @Sendable (URL) throws(DirectoryReadError) -> [FileItem]
    private let loadApplications: @Sendable (URL) -> OpenWithApplications
    static let maximumWatchers = 512
    static let refreshDelay: Duration = .milliseconds(150)
    static let loadingRowDelay: Duration = .milliseconds(250)

    init(readDirectory: @escaping @Sendable (URL) throws(DirectoryReadError) -> [FileItem] = DirectoryReader.contents,
         loadApplications: @escaping @Sendable (URL) -> OpenWithApplications = OpenWithApplications.load) {
        self.readDirectory = readDirectory
        self.loadApplications = loadApplications
        root = FileNode(kind: .root, item: FileItem(url: URL(filePath: "/"), name: "", isDirectory: true))
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.isEditable = false
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.rowSizeStyle = .default
        outlineView.allowsMultipleSelection = false
        outlineView.allowsEmptySelection = true
        outlineView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outlineView.autoresizesOutlineColumn = false
        outlineView.backgroundColor = .clear
        outlineView.setAccessibilityLabel(String(localized: "Files"))
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(clicked(_:))
        outlineView.doubleAction = #selector(doubleClicked(_:))
        outlineView.onReturn = { [weak self] row in self?.activate(row: row) }
        outlineView.onParent = { [weak self] in self.map { $0.delegate?.fileTreeDidRequestParent($0) } }
        outlineView.onBack = { [weak self] in self.map { $0.delegate?.fileTreeDidRequestBack($0) } }
        outlineView.onForward = { [weak self] in self.map { $0.delegate?.fileTreeDidRequestForward($0) } }
        let contextMenu = NSMenu()
        contextMenu.delegate = self
        outlineView.menu = contextMenu

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(didScroll(_:)), name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)
    }

    deinit {
        openWithTask?.cancel()
        pinnedChecks.forEach { $0.cancel() }
    }

    @objc private func didScroll(_ notification: Notification) { outlineView.refreshHover() }

    // MARK: Public API

    var selectedURL: URL? {
        guard let node = outlineView.item(atRow: outlineView.selectedRow) as? FileNode, !node.isMessage else { return nil }
        return node.item.url
    }

    /// URLs of expanded folders in the visible tree, outermost first.
    func expandedURLs() -> [URL] {
        var result: [URL] = []
        func visit(_ node: FileNode) {
            for child in node.displayChildren where !child.isMessage && outlineView.isItemExpanded(child) {
                result.append(child.item.url)
                visit(child)
            }
        }
        visit(root)
        return result
    }

    /// Collapses the outline within the current scope and keeps selection on a visible ancestor.
    func collapseAllFolders() {
        pendingExpansion.removeAll()
        let selected = outlineView.item(atRow: outlineView.selectedRow) as? FileNode
        let visibleSelection = selected?.ancestors.last { $0.parent === root } ?? selected
        let topLevel = root.children ?? []
        withSuppressedSelectionCallbacks {
            for child in topLevel where child.isExpandable {
                outlineView.collapseItem(child, collapseChildren: true)
            }
            if let visibleSelection { select(visibleSelection, notify: false) }
        }
        // AppKit may remember expansion for descendants that are currently hidden.
        var folders = topLevel.filter(\.isExpandable)
        while let folder = folders.popLast() {
            folder.isExpanded = false
            folders.append(contentsOf: (folder.children ?? []).filter(\.isExpandable))
        }
        if selected !== visibleSelection { delegate?.fileTree(self, didSelect: selectedURL) }
    }

    func setLocations(_ newLocations: [Location]) {
        locations = newLocations
        if case .locations = scope { replaceTopLevel() }
    }

    /// Updates the pin on every row shown and, in Pinned, the list itself.
    func setPinned(_ folders: [URL]) {
        pinnedFolders = folders
        // A folder pinned from the list already has its icon there; the rest are checked below.
        for folder in folders where visibleNode(for: folder.pathKey)?.item.isGitRepository == true {
            pinnedRepositories.insert(folder.pathKey)
        }
        showPinned()
        checkPinnedRepositories()
    }

    /// Looks for each pinned folder's `.git` off the main actor, one task each so that a slow
    /// volume holds up only its own icon.
    private func checkPinnedRepositories() {
        pinnedChecks.forEach { $0.cancel() }
        pinnedChecks = pinnedFolders.map { folder in
            let key = folder.pathKey
            return Task.detached(priority: .utility) { [weak self] in
                let isRepository = GitRootMarker.isRepositoryRoot(folderPath: key)
                guard !Task.isCancelled else { return }
                await self?.setPinnedRepository(key, isRepository)
            }
        }
    }

    private func setPinnedRepository(_ key: String, _ isRepository: Bool) {
        guard pinnedRepositories.contains(key) != isRepository else { return }
        if isRepository { pinnedRepositories.insert(key) } else { pinnedRepositories.remove(key) }
        showPinned()
    }

    private func showPinned() {
        // Folders that share a name also show the folder they are in.
        pinned = zip(pinnedFolders, DocumentTrailBar.names(for: pinnedFolders)).map { url, name in
            var item = FileItem(url: url, name: name, isDirectory: true)
            item.isGitRepository = pinnedRepositories.contains(url.pathKey)
            return item
        }
        pinnedKeys = Set(pinned.map(\.id))
        if case .pinned = scope { replaceTopLevel() }
        for row in 0..<outlineView.numberOfRows {
            guard let node = outlineView.item(atRow: row) as? FileNode,
                  let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileCellView else { continue }
            configure(cell, for: node)
        }
    }

    private func replaceTopLevel() {
        let old = root.children ?? []
        root.children = topLevelNodes()
        let retained = Set((root.children ?? []).map(ObjectIdentifier.init))
        for node in old where !retained.contains(ObjectIdentifier(node)) { stopAllWork(in: node) }
        updateDisplay(of: root)
    }

    /// The rows of Locations or Pinned, keeping the root's current nodes for those still listed.
    private func topLevelNodes() -> [FileNode] {
        let existing = Dictionary(root.children?.map { ($0.item.id, $0) } ?? [], uniquingKeysWith: { first, _ in first })
        switch scope {
        case .locations:
            return locations.map { location in
                if let node = existing[location.id], case .location(let old) = node.kind, old == location { return node }
                return FileNode(kind: .location(location), item: location.item, parent: root)
            }
        case .pinned:
            return pinned.map { item in
                guard let node = existing[item.id], node.item.name == item.name else {
                    return FileNode(kind: .entry, item: item, parent: root)
                }
                node.item = item
                return node
            }
        case .folder:
            return root.children ?? []
        }
    }

    /// How far down the outline is scrolled.
    var scrollOffset: CGFloat { scrollView.contentView.bounds.minY }

    private func keepTree() {
        keptTrees.removeAll { $0.scope == scope }
        guard root.children != nil else { return }
        keptTrees.append((scope, root))
        let others = keptTrees.indices.filter { !alwaysKeptScopes.contains(keptTrees[$0].scope) }
        if others.count > Self.maximumOtherKeptTrees { keptTrees.remove(at: others[0]) }
    }

    private func takeKeptTree(of scope: Scope) -> FileNode? {
        guard let index = keptTrees.firstIndex(where: { $0.scope == scope }) else { return nil }
        return keptTrees.remove(at: index).root
    }

    /// Re-roots the outline. A scope whose tree was kept shows at once with its folders open, at
    /// `scroll` when given; otherwise expansion and selection are restored as folders finish loading.
    func setScope(_ newScope: Scope, selecting selection: URL?, expanded: [URL], scroll: CGFloat? = nil) {
        stopAllWork(in: root)
        keepTree()
        let kept = takeKeptTree(of: newScope)
        scope = newScope
        pendingExpansion = Set(expanded.map(\.pathKey))
        pendingSelection = selection?.pathKey

        withSuppressedSelectionCallbacks {
            outlineView.deselectAll(nil)
            switch newScope {
            case .locations:
                root = kept ?? FileNode(kind: .root, item: FileItem(url: URL(filePath: "/"), name: String(localized: "Locations"), isDirectory: true))
                root.children = topLevelNodes()
            case .pinned:
                root = kept ?? FileNode(kind: .root, item: FileItem(url: URL(filePath: "/"), name: String(localized: "Pinned"), isDirectory: true))
                root.children = topLevelNodes()
                checkPinnedRepositories()
            case .folder(let url):
                root = kept ?? FileNode(kind: .root, item: FileItem(url: url, name: url.lastPathComponent, isDirectory: true))
            }
            // Hidden files may have been shown or hidden since the tree was kept.
            var nodes = [root]
            while let node = nodes.popLast() {
                node.displayChildren = displayChildren(for: node)
                nodes.append(contentsOf: node.children ?? [])
            }
            outlineView.reloadData()
            if kept != nil {
                markPendingExpansion(in: root)
                restoreExpansion(in: root)
            }
        }
        outlineView.scroll(.zero)

        if kept != nil {
            if let key = pendingSelection, let node = visibleNode(for: key) {
                pendingSelection = nil
                select(node, notify: false)
            }
            if let scroll {
                outlineView.tile()
                let clipView = scrollView.contentView
                let bounds = NSRect(origin: NSPoint(x: clipView.bounds.minX, y: scroll), size: clipView.bounds.size)
                clipView.scroll(to: clipView.constrainBoundsRect(bounds).origin)
                scrollView.reflectScrolledClipView(clipView)
            }
            refreshExpanded(in: root)
        }
        if case .folder = newScope {
            load(root, isRefresh: root.children != nil)
        } else {
            processPending(in: root)
        }
    }

    /// Sets which listed folders are to be open; what is inside a closed one stays as it was.
    private func markPendingExpansion(in node: FileNode) {
        for child in node.displayChildren where child.isExpandable {
            child.isExpanded = pendingExpansion.remove(child.item.id) != nil
            if child.isExpanded { markPendingExpansion(in: child) }
        }
    }

    /// Reads again the open folders of a tree that wasn't being watched.
    private func refreshExpanded(in node: FileNode) {
        for child in node.displayChildren where outlineView.isItemExpanded(child) && child.children != nil {
            load(child, isRefresh: true)
            refreshExpanded(in: child)
        }
    }

    func setShowsHiddenFiles(_ show: Bool) {
        guard show != showsHiddenFiles else { return }
        showsHiddenFiles = show
        let selected = selectedURL
        var nodes: [FileNode] = [root]
        while let node = nodes.popLast() {
            guard node.children != nil else { continue }
            updateDisplay(of: node)
            nodes.append(contentsOf: node.displayChildren.filter { outlineView.isItemExpanded($0) })
        }
        if let selected, selectedURL?.pathKey != selected.pathKey {
            delegate?.fileTree(self, didSelect: selectedURL)
        }
    }

    /// Selects the row for `url` when it is visible; otherwise selects it once it loads.
    func select(_ url: URL?) {
        guard let url else {
            pendingSelection = nil
            withSuppressedSelectionCallbacks { outlineView.deselectAll(nil) }
            return
        }
        if let node = visibleNode(for: url.pathKey) {
            select(node, notify: false)
        } else {
            pendingSelection = url.pathKey
        }
    }

    /// Whether `url` is inside what the outline shows (its folder, or one of the locations or pinned folders) and not
    /// hidden by the hidden-file filter, so `reveal` can show it without changing the outline's root.
    func canReveal(_ url: URL) -> Bool {
        revealChain(for: url) != nil
    }

    /// Expands the folders down to `url` and selects its row, loading folders as needed; the
    /// outline's root never changes. The row is selected without telling the delegate when it is
    /// already listed; once it appears after loading, the delegate is told like any restored
    /// selection.
    func reveal(_ url: URL) {
        guard let chain = revealChain(for: url) else { return }
        let key = url.pathKey
        if let node = visibleNode(for: key) {
            pendingSelection = nil
            select(node, notify: false)
            return
        }
        pendingSelection = key
        pendingExpansion.formUnion(chain)
        withSuppressedSelectionCallbacks { outlineView.deselectAll(nil) }
        // Open what is already listed; folders that still have to load carry on in `apply`.
        var parent = root
        for folder in chain {
            guard let node = parent.displayChildren.first(where: { !$0.isMessage && $0.item.id == folder }) else { return }
            pendingExpansion.remove(folder)
            if !outlineView.isItemExpanded(node) { outlineView.expandItem(node) }
            guard node.children != nil else { return }
            parent = node
        }
        if let node = visibleNode(for: key) {
            pendingSelection = nil
            select(node, notify: false)
        }
    }

    /// The folders to expand, outermost first, to show `url`: below the outline's folder, or from
    /// the location or pinned folder that holds it most closely. nil when the outline can't show it.
    private func revealChain(for url: URL) -> [String]? {
        let key = url.pathKey
        let base: String
        let includesBase: Bool
        switch scope {
        case .folder(let folder):
            base = folder.pathKey
            includesBase = false
        case .locations, .pinned:
            let holders = (root.children ?? []).map(\.item.id).filter { Self.isInside(key, $0) }
            guard let closest = holders.max(by: { $0.count < $1.count }) else { return nil }
            base = closest
            includesBase = true
        }
        guard let chain = Self.folders(from: base, to: key, including: includesBase) else { return nil }
        // Dot files are hidden; one below the base can't be shown until hidden files are.
        if !showsHiddenFiles {
            let names = (key as NSString).pathComponents.dropFirst((base as NSString).pathComponents.count)
            if names.contains(where: { $0.hasPrefix(".") }) { return nil }
        }
        return chain
    }

    /// The folders between `base` and the item at `key`, outermost first: `base` itself when
    /// `including`, never the item. nil when the item isn't inside `base`.
    nonisolated static func folders(from base: String, to key: String, including: Bool) -> [String]? {
        guard isInside(key, base) else { return nil }
        var result: [String] = []
        var folder = (key as NSString).deletingLastPathComponent
        while folder != base, isInside(folder, base) {
            result.append(folder)
            folder = (folder as NSString).deletingLastPathComponent
        }
        if including { result.append(base) }
        return result.reversed()
    }

    nonisolated static func isInside(_ key: String, _ folder: String) -> Bool {
        folder == "/" ? key != "/" && key.hasPrefix("/") : key.hasPrefix(folder + "/")
    }

    func focus() {
        outlineView.window?.makeFirstResponder(outlineView)
    }

    var isFocused: Bool {
        outlineView.window?.firstResponder === outlineView
    }

    // MARK: Loading

    private func load(_ node: FileNode, isRefresh: Bool) {
        guard node.isExpandable, !node.isMessage else { return }
        node.loadTask?.cancel()
        node.loadGeneration += 1
        let generation = node.loadGeneration
        node.isLoading = true
        let url = node.item.url
        let checksLoop = node.item.isSymbolicLink
        let ancestorURLs = checksLoop ? node.ancestors.filter { $0.kind.isListable }.map(\.item.url) : []

        if !isRefresh && node.children == nil {
            Task { [weak self, weak node] in
                try? await Task.sleep(for: Self.loadingRowDelay)
                guard let self, let node, node.isLoading, node.loadGeneration == generation, node.children == nil else { return }
                node.showsLoadingRow = true
                self.updateDisplay(of: node)
            }
        }

        let readDirectory = readDirectory
        node.loadTask = Task.detached(priority: .userInitiated) { [weak self, weak node] in
            guard !Task.isCancelled else { return }
            let result: Result<[FileItem], DirectoryReadError>
            do throws(DirectoryReadError) {
                if checksLoop {
                    // A link that resolves to one of its own ancestors would expand forever.
                    let target = url.resolvingSymlinksInPath().pathKey
                    if ancestorURLs.contains(where: { $0.resolvingSymlinksInPath().pathKey == target }) {
                        throw .other(String(localized: "Link to an enclosing folder; not expanded."))
                    }
                }
                result = .success(try readDirectory(url))
            } catch { result = .failure(error) }
            guard !Task.isCancelled else { return }
            await self?.finishLoad(result, for: node, generation: generation)
        }
    }

    private func finishLoad(_ result: Result<[FileItem], DirectoryReadError>, for node: FileNode?, generation: Int) {
        guard let node, node.loadGeneration == generation else { return }
        node.loadTask = nil
        apply(result, to: node)
    }

    private func apply(_ result: Result<[FileItem], DirectoryReadError>, to node: FileNode) {
        node.isLoading = false
        node.showsLoadingRow = false
        var changed: [FileNode] = []
        switch result {
        case .success(let items):
            node.errorMessage = nil
            let existing = Dictionary(node.children?.map { ($0.item.id, $0) } ?? [], uniquingKeysWith: { first, _ in first })
            let newChildren = items.map { item -> FileNode in
                if let old = existing[item.id] {
                    if !old.item.hasSameMetadata(as: item) {
                        old.item = item
                        changed.append(old)
                    }
                    return old
                }
                return FileNode(kind: .entry, item: item, parent: node)
            }
            let kept = Set(newChildren.map(ObjectIdentifier.init))
            for old in node.children ?? [] where !kept.contains(ObjectIdentifier(old)) {
                stopAllWork(in: old)
            }
            node.children = newChildren
        case .failure(let error):
            if error == .cancelled { return }
            for old in node.children ?? [] { stopAllWork(in: old) }
            node.children = []
            node.errorMessage = error.message
        }
        updateDisplay(of: node, changed: changed)
        if node === root || outlineView.isItemExpanded(node) {
            watch(node)
        }
        processPending(in: node)
    }

    private func displayChildren(for node: FileNode) -> [FileNode] {
        if let message = node.errorMessage { return [node.messageNode(message)] }
        guard let children = node.children else {
            return node.showsLoadingRow ? [node.messageNode(String(localized: "Loading…"))] : []
        }
        if node === root, scope.folderURL == nil {
            return children.isEmpty && scope == .pinned ? [node.messageNode(String(localized: "No pinned folders"))] : children
        }
        return showsHiddenFiles ? children : children.filter { !$0.item.isHidden }
    }

    /// Applies a node's new children to the outline with minimal row changes, so expansion,
    /// selection and scroll position survive refreshes.
    private func updateDisplay(of node: FileNode, changed: [FileNode] = []) {
        let old = node.displayChildren
        let new = displayChildren(for: node)
        node.displayChildren = new
        let parentItem: Any? = node === root ? nil : node

        if node !== root && !outlineView.isItemExpanded(node) {
            outlineView.reloadItem(node, reloadChildren: true)
            return
        }

        let oldIDs = old.map(ObjectIdentifier.init)
        let newIDs = new.map(ObjectIdentifier.init)
        let newSet = Set(newIDs)
        let oldSet = Set(oldIDs)
        let selectedBefore = selectedURL

        if oldIDs != newIDs {
            if oldIDs.filter(newSet.contains) != newIDs.filter(oldSet.contains) {
                // Relative order changed (rare: an item became a folder). Reload this level.
                withSuppressedSelectionCallbacks {
                    outlineView.reloadItem(parentItem, reloadChildren: true)
                    restoreExpansion(in: node)
                    if let selectedBefore, let row = visibleNode(for: selectedBefore.pathKey).map(outlineView.row(forItem:)), row >= 0 {
                        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    }
                }
            } else {
                let removed = IndexSet(old.indices.filter { !newSet.contains(oldIDs[$0]) })
                let inserted = IndexSet(new.indices.filter { !oldSet.contains(newIDs[$0]) })
                withSuppressedSelectionCallbacks {
                    outlineView.beginUpdates()
                    if !removed.isEmpty { outlineView.removeItems(at: removed, inParent: parentItem, withAnimation: []) }
                    if !inserted.isEmpty { outlineView.insertItems(at: inserted, inParent: parentItem, withAnimation: []) }
                    outlineView.endUpdates()
                }
                for index in inserted where new[index].isExpanded && new[index].isExpandable {
                    expandRestoring(new[index])
                }
            }
        }
        for node in changed where newSet.contains(ObjectIdentifier(node)) {
            outlineView.reloadItem(node, reloadChildren: false)
        }
        if selectedURL?.pathKey != selectedBefore?.pathKey {
            delegate?.fileTree(self, didSelect: selectedURL)
        }
    }

    private func restoreExpansion(in node: FileNode) {
        for child in node.displayChildren where child.isExpanded && child.isExpandable {
            expandRestoring(child)
            restoreExpansion(in: child)
        }
    }

    private func expandRestoring(_ node: FileNode) {
        let wasRestoring = isRestoringExpansion
        isRestoringExpansion = true
        outlineView.expandItem(node)
        isRestoringExpansion = wasRestoring
    }

    private func processPending(in node: FileNode) {
        for child in node.displayChildren where !child.isMessage {
            let key = child.item.id
            if child.isExpandable, pendingExpansion.remove(key) != nil {
                outlineView.expandItem(child)
            }
            if pendingSelection == key {
                pendingSelection = nil
                select(child, notify: true)
            }
        }
    }

    private func select(_ node: FileNode, notify: Bool) {
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }
        withSuppressedSelectionCallbacks {
            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        outlineView.scrollRowToVisible(row)
        if notify { delegate?.fileTree(self, didSelect: node.item.url) }
    }

    private func visibleNode(for key: String) -> FileNode? {
        for row in 0..<outlineView.numberOfRows {
            if let node = outlineView.item(atRow: row) as? FileNode, !node.isMessage, node.item.id == key { return node }
        }
        return nil
    }

    // MARK: Watching

    private func watch(_ node: FileNode) {
        let key = node.item.id
        guard watchers[key] == nil, watchers.count < Self.maximumWatchers, node.errorMessage == nil else { return }
        watchers[key] = FileSystemWatcher(url: node.item.url) { [weak self, weak node] in
            guard let self, let node else { return }
            self.scheduleRefresh(of: node)
        }
    }

    private func scheduleRefresh(of node: FileNode) {
        let key = node.item.id
        refreshTasks[key]?.cancel()
        refreshTasks[key] = Task { [weak self, weak node] in
            try? await Task.sleep(for: Self.refreshDelay)
            guard !Task.isCancelled, let self, let node else { return }
            self.refreshTasks[key] = nil
            // Re-arm: the folder may have been replaced, and events are coalesced.
            self.watchers.removeValue(forKey: key)?.cancel()
            self.load(node, isRefresh: true)
        }
    }

    private func stopAllWork(in node: FileNode) {
        var nodes = [node]
        while let current = nodes.popLast() {
            let key = current.item.id
            watchers.removeValue(forKey: key)?.cancel()
            refreshTasks.removeValue(forKey: key)?.cancel()
            current.loadTask?.cancel()
            current.loadTask = nil
            current.loadGeneration += 1
            current.isLoading = false
            current.showsLoadingRow = false
            nodes.append(contentsOf: current.children ?? [])
        }
    }

    // MARK: Actions

    private func activate(row: Int) {
        guard row >= 0, let node = outlineView.item(atRow: row) as? FileNode, !node.isMessage else { return }
        if node.isExpandable {
            delegate?.fileTree(self, didOpenFolder: node.item.url)
        } else {
            delegate?.fileTreeDidRequestPreviewFocus(self)
        }
    }

    @objc private func clicked(_ sender: Any?) {
        guard let clickedURL else { return }
        delegate?.fileTree(self, didClick: clickedURL)
    }

    @objc private func doubleClicked(_ sender: Any?) {
        activate(row: outlineView.clickedRow)
    }

    private func withSuppressedSelectionCallbacks(_ body: () -> Void) {
        suppressSelectionCallbacks += 1
        body()
        suppressSelectionCallbacks -= 1
    }

    // MARK: NSOutlineViewDataSource

    private func node(_ item: Any?) -> FileNode {
        (item as? FileNode) ?? root
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        node(item).displayChildren.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        node(item).displayChildren[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        node(item).isExpandable
    }

    // MARK: NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let cell = outlineView.makeView(withIdentifier: FileCellView.identifier, owner: nil) as? FileCellView ?? FileCellView()
        configure(cell, for: node(item))
        return cell
    }

    private func configure(_ cell: FileCellView, for node: FileNode) {
        cell.configure(node, isPinned: isPinned(node))
        cell.onTogglePin = { [weak self, weak node] in
            guard let self, let node else { return }
            self.delegate?.fileTree(self, didTogglePinOf: node.item.url)
        }
    }

    /// nil when the row has no pin: files, packages and messages.
    private func isPinned(_ node: FileNode) -> Bool? {
        node.isExpandable ? pinnedKeys.contains(node.item.id) : nil
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !node(item).isMessage
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        let node = node(item)
        return node.isMessage ? nil : node.item.name
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard suppressSelectionCallbacks == 0 else { return }
        pendingSelection = nil
        delegate?.fileTree(self, didSelect: selectedURL)
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        node.isExpanded = true
        if node.children == nil {
            load(node, isRefresh: false)
        } else if !isRestoringExpansion {
            // Show what we have immediately and refresh in the background.
            load(node, isRefresh: true)
        } else {
            watch(node)
        }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        // NSOutlineView re-expands remembered children; make sure they are watched and current.
        var expanded = node.displayChildren.filter { outlineView.isItemExpanded($0) }
        while let child = expanded.popLast() {
            if child.children == nil {
                if !child.isLoading { load(child, isRefresh: false) }
            } else {
                watch(child)
                expanded.append(contentsOf: child.displayChildren.filter { outlineView.isItemExpanded($0) })
            }
        }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        node.isExpanded = false
        stopAllWork(in: node)
    }
}

private extension FileNode.Kind {
    var isListable: Bool {
        switch self {
        case .root, .location, .entry: true
        case .message: false
        }
    }
}

// MARK: Context menu

extension FileTreeController {
    /// The item a right-click is about: the clicked row, which need not be the selection.
    private var clickedNode: FileNode? {
        guard let node = outlineView.item(atRow: outlineView.clickedRow) as? FileNode, !node.isMessage else { return nil }
        return node
    }

    private var clickedURL: URL? { clickedNode?.item.url }

    func menuNeedsUpdate(_ menu: NSMenu) {
        updateContextMenu(menu, for: clickedURL, isPinned: clickedNode.flatMap(isPinned))
    }

    func menuDidClose(_ menu: NSMenu) {
        cancelOpenWithLookup()
    }

    private func cancelOpenWithLookup() {
        openWithGeneration &+= 1
        openWithTask?.cancel()
        openWithTask = nil
    }

    /// Build the menu immediately. Launch Services and file metadata can take time on slow volumes.
    /// `isPinned` is nil for items that can't be pinned.
    func updateContextMenu(_ menu: NSMenu, for url: URL?, isPinned: Bool? = nil) {
        cancelOpenWithLookup()
        menu.removeAllItems()
        guard let url else { return }
        let reveal = NSMenuItem(title: String(localized: "Reveal in Finder"), action: #selector(revealClicked(_:)), keyEquivalent: "")
        reveal.target = self
        reveal.representedObject = url
        menu.addItem(reveal)

        let openWith = NSMenuItem(title: String(localized: "Open With"), action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.addItem(withTitle: String(localized: "Loading Applications…"), action: nil, keyEquivalent: "")
        openWith.submenu = submenu
        menu.addItem(openWith)

        menu.addItem(.separator())
        let copy = NSMenuItem(title: String(localized: "Copy Absolute Path"), action: #selector(copyPathClicked(_:)), keyEquivalent: "")
        copy.target = self
        copy.representedObject = url
        menu.addItem(copy)

        if let isPinned {
            menu.addItem(.separator())
            let pin = NSMenuItem(title: isPinned ? String(localized: "Unpin Folder") : String(localized: "Pin Folder"),
                                 action: #selector(togglePinClicked(_:)), keyEquivalent: "")
            pin.target = self
            pin.representedObject = url
            menu.addItem(pin)
        }

        let loadApplications = loadApplications
        let generation = openWithGeneration
        let apply: @MainActor @Sendable ([FileActions.OpenWithEntry]) -> Void = { [weak self, weak openWith] entries in
            guard let self, self.openWithGeneration == generation, let openWith, let submenu = openWith.submenu else { return }
            self.openWithTask = nil
            submenu.removeAllItems()
            for entry in entries {
                submenu.addItem(OpenWithMenuItem(url: url, entry: entry))
                if entry.isDefault, entries.count > 1 { submenu.addItem(.separator()) }
            }
            openWith.isEnabled = !entries.isEmpty
        }
        openWithTask = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return }
            let applications = loadApplications(url)
            guard !Task.isCancelled else { return }
            let entries = FileActions.openWithEntries(for: applications)
            guard !Task.isCancelled else { return }
            // A menu can track events in a nested run loop while main actor tasks are deferred.
            RunLoop.main.perform(inModes: [.default, .eventTracking]) {
                MainActor.assumeIsolated { apply(entries) }
            }
        }
    }

    /// The menu has no shortcuts; this keeps key presses from building it.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool {
        false
    }

    @objc private func revealClicked(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        FileActions.reveal(url)
    }

    @objc private func togglePinClicked(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        delegate?.fileTree(self, didTogglePinOf: url)
    }

    @objc private func copyPathClicked(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(PathFormatting.absolutePath(of: url), forType: .string)
    }
}
