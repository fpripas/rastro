import AppKit
import SwiftUI

/// The three areas of the window, for focus commands.
enum Pane: Hashable {
    case navigation, preview, inspector
}

enum MarkdownMode: String, Hashable {
    case rendered, source
}

/// One back/forward history step: where the navigation pane was rooted, what was selected,
/// and which folders were expanded.
struct HistoryEntry {
    var scope: Scope
    var selection: URL?
    var expanded: [URL] = []
}

enum PreviewState {
    /// Nothing to show (Locations with no selection).
    case empty
    /// Loading a new target; the view shows progress only if this lasts.
    case loading(URL)
    case loaded(PreviewContent)
}

/// Window-level state. Filesystem work happens in detached tasks; results are applied only if they
/// still match the current selection (`generation`), so rapid selection never shows stale content.
@MainActor
@Observable
final class BrowserModel: FileTreeControllerDelegate {
    typealias PreviewLoading = @Sendable (URL) -> PreviewContent
    typealias MetadataLoading = @Sendable (URL) -> FileMetadata
    typealias GitLoading = @Sendable (URL) async -> GitState

    static let showHiddenFilesKey = "showHiddenFiles"
    static let fileChangeDelay: Duration = .milliseconds(200)
    /// Git runs only once the selection rests this long, so key-repeat browsing starts no processes.
    static let gitDelay: Duration = .milliseconds(60)
    /// Changes inside the Git directory (index, HEAD, refs) are coalesced for this long.
    static let gitChangeDelay: Duration = .milliseconds(300)

    private(set) var scope: Scope
    private(set) var selection: URL?
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var preview: PreviewState = .empty
    private(set) var metadata: FileMetadata?
    /// Git context for `gitTarget`. It may briefly describe the previous selection while Git runs,
    /// so the inspector doesn't flicker; actions use `currentGitLocation`, which never lags.
    private(set) var git: GitState = .none
    private(set) var gitTarget: URL?
    private(set) var locations: [Location] = []
    var markdownMode: MarkdownMode = .rendered
    var isInspectorPresented = true
    var isGoToFolderPresented = false
    var columnVisibility: NavigationSplitViewVisibility = .all
    /// Set when a SwiftUI pane should take keyboard focus.
    private(set) var focusRequest: (pane: Pane, id: Int)?

    var showHiddenFiles: Bool {
        didSet {
            guard showHiddenFiles != oldValue else { return }
            defaults.set(showHiddenFiles, forKey: Self.showHiddenFilesKey)
            tree.setShowsHiddenFiles(showHiddenFiles)
        }
    }

    @ObservationIgnored let tree = FileTreeController()
    @ObservationIgnored let homeURL: URL
    /// The AppKit view of the current preview (text, image, PDF), for focus commands.
    @ObservationIgnored weak var previewFocusView: NSView?

    @ObservationIgnored private var history = NavigationHistory<HistoryEntry>()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let loadPreview: PreviewLoading
    @ObservationIgnored private let loadMetadata: MetadataLoading
    @ObservationIgnored private let loadGit: GitLoading
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var metadataTask: Task<Void, Never>?
    @ObservationIgnored private var gitTask: Task<Void, Never>?
    @ObservationIgnored private var gitWatcher: FileSystemWatcher?
    @ObservationIgnored private var gitWatcherPath: String?
    @ObservationIgnored private var gitChangeTask: Task<Void, Never>?
    @ObservationIgnored private var fileWatcher: FileSystemWatcher?
    @ObservationIgnored private var fileChangeTask: Task<Void, Never>?
    @ObservationIgnored private var volumeObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var focusCounter = 0

    init(
        defaults: UserDefaults = .standard,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        initialScope: Scope = .locations,
        discoversLocations: Bool = true,
        loadPreview: @escaping PreviewLoading = { PreviewLoader.load($0) },
        loadMetadata: @escaping MetadataLoading = { FileMetadata.load($0) },
        loadGit: @escaping GitLoading = { await GitInspector.shared.state(for: $0) }
    ) {
        self.defaults = defaults
        self.homeURL = homeURL
        self.loadPreview = loadPreview
        self.loadMetadata = loadMetadata
        self.loadGit = loadGit
        self.showHiddenFiles = defaults.bool(forKey: Self.showHiddenFilesKey)
        self.scope = initialScope
        history.visit(HistoryEntry(scope: initialScope))
        tree.delegate = self
        tree.setShowsHiddenFiles(showHiddenFiles)
        tree.setScope(initialScope, selecting: nil, expanded: [])
        refreshTarget(resetContent: true)
        if discoversLocations {
            refreshLocations()
            observeVolumes()
        }
    }

    // MARK: Titles

    var title: String {
        switch scope {
        case .locations: String(localized: "Locations")
        case .folder(let url):
            locations.first { $0.id == url.pathKey }?.name ?? (url.pathKey == "/" ? "/" : url.lastPathComponent)
        }
    }

    /// What the preview and inspector describe: the selection, or the current folder.
    var target: URL? { selection ?? scope.folderURL }

    // MARK: Navigation

    var canGoToParent: Bool { scope != .locations }

    func navigate(to newScope: Scope, selecting selection: URL? = nil) {
        saveCurrentEntry()
        history.visit(HistoryEntry(scope: newScope, selection: selection))
        apply(history.current!)
    }

    func goBack() {
        saveCurrentEntry()
        if let entry = history.goBack() { apply(entry) }
    }

    func goForward() {
        saveCurrentEntry()
        if let entry = history.goForward() { apply(entry) }
    }

    /// Goes to the enclosing folder and selects the folder we came from.
    /// The parent of "/" is the Locations list, where the startup volume is selected.
    func goToParent() {
        guard case .folder(let url) = scope else { return }
        if url.pathKey == "/" {
            navigate(to: .locations, selecting: url)
        } else {
            navigate(to: .folder(url.deletingLastPathComponent()), selecting: url)
        }
    }

    func goHome() { navigate(to: .folder(homeURL)) }

    func goToLocations() { navigate(to: .locations) }

    /// Go to Folder: a folder becomes the scope; a file is selected inside its folder.
    /// Returns an error message to show, or nil on success.
    func goTo(path input: String) async -> String? {
        guard let url = PathInput.resolve(input, relativeTo: scope.folderURL, home: homeURL) else {
            return String(localized: "Enter a path.")
        }
        let kind = await Task.detached(priority: .userInitiated) { () -> Bool? in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.pathKey, isDirectory: &isDirectory) else { return nil }
            return isDirectory.boolValue
        }.value
        switch kind {
        case true?: navigate(to: .folder(url))
        case false?: navigate(to: .folder(url.deletingLastPathComponent()), selecting: url)
        case nil: return String(localized: "There’s no file or folder at “\(PathFormatting.absolutePath(of: url))”.")
        }
        return nil
    }

    /// Follows a link clicked in a Markdown preview to a local file or folder.
    func reveal(_ url: URL) {
        Task { _ = await goTo(path: PathFormatting.absolutePath(of: url)) }
    }

    func select(_ url: URL?) {
        guard url?.pathKey != selection?.pathKey else { return }
        selection = url
        tree.select(url)
        refreshTarget(resetContent: true)
    }

    // MARK: Focus and clipboard

    func focus(_ pane: Pane) {
        switch pane {
        case .navigation:
            tree.focus()
        case .preview:
            if let view = previewFocusView, let window = view.window, window.makeFirstResponder(view) { return }
            requestFocus(.preview)
        case .inspector:
            requestFocus(.inspector)
        }
    }

    private func requestFocus(_ pane: Pane) {
        if pane == .inspector { isInspectorPresented = true }
        focusCounter += 1
        focusRequest = (pane, focusCounter)
    }

    var canCopyPath: Bool { target != nil }

    /// Where the current target sits in a repository, once Git has described it.
    var currentGitLocation: GitLocation? {
        guard let target, gitTarget?.pathKey == target.pathKey, case .repository(let summary) = git else { return nil }
        return summary.location
    }

    var canCopyGitRelativePath: Bool { currentGitLocation != nil }

    /// Writes the path relative to the working tree root (slash-separated, not quoted) to the pasteboard.
    func copyGitRelativePath(to pasteboard: NSPasteboard = .general) {
        guard let location = currentGitLocation else { return }
        pasteboard.clearContents()
        pasteboard.setString(location.relativePath, forType: .string)
    }

    /// Writes the plain path string, nothing else, to the pasteboard.
    func copyAbsolutePath(to pasteboard: NSPasteboard = .general) {
        guard let target else { return }
        pasteboard.clearContents()
        pasteboard.setString(PathFormatting.absolutePath(of: target), forType: .string)
    }

    // MARK: Preview and metadata

    /// Starts loading the preview and metadata for the current target, cancelling older work.
    /// With `resetContent` false (a change on disk), the current content stays until the new one is ready.
    private func refreshTarget(resetContent: Bool) {
        generation &+= 1
        let current = generation
        previewTask?.cancel()
        metadataTask?.cancel()
        gitTask?.cancel()
        fileChangeTask?.cancel()
        if resetContent {
            fileWatcher?.cancel()
            fileWatcher = nil
        }

        guard let target else {
            preview = .empty
            metadata = nil
            git = .none
            gitTarget = nil
            updateGitWatcher(for: .none)
            return
        }
        if resetContent {
            preview = .loading(target)
            metadata = nil
        }

        let loadPreview = loadPreview
        previewTask = Task.detached(priority: .userInitiated) { [weak self] in
            let content = loadPreview(target)
            guard !Task.isCancelled else { return }
            await self?.applyPreview(content, generation: current)
        }
        let loadMetadata = loadMetadata
        metadataTask = Task.detached(priority: .utility) { [weak self] in
            let metadata = loadMetadata(target)
            guard !Task.isCancelled else { return }
            await self?.applyMetadata(metadata, generation: current)
        }
        startGitLookup(for: target, generation: current, delay: Self.gitDelay)
    }

    private func startGitLookup(for target: URL, generation: Int, delay: Duration) {
        gitTask?.cancel()
        let loadGit = loadGit
        gitTask = Task.detached(priority: .utility) { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let state = await loadGit(target)
            guard !Task.isCancelled else { return }
            await self?.applyGit(state, for: target, generation: generation)
        }
    }

    private func applyPreview(_ content: PreviewContent, generation: Int) {
        guard generation == self.generation else { return }
        preview = .loaded(content)
        fileWatcher?.cancel()
        fileWatcher = nil
        if content.isObservableFile {
            fileWatcher = FileSystemWatcher(url: content.url) { [weak self] in self?.fileDidChange() }
        }
    }

    private func applyMetadata(_ metadata: FileMetadata, generation: Int) {
        guard generation == self.generation else { return }
        self.metadata = metadata
    }

    private func applyGit(_ state: GitState, for target: URL, generation: Int) {
        guard generation == self.generation else { return }
        if git != state { git = state }
        gitTarget = target
        updateGitWatcher(for: state)
    }

    /// Watches the repository's Git directory (event-only, like every watcher) so that commits,
    /// staging and checkouts made elsewhere refresh the inspector. Only entries being added, removed
    /// or renamed count; reads, which only touch access times, never trigger a refresh.
    private func updateGitWatcher(for state: GitState) {
        var directory: URL?
        if case .repository(let summary) = state { directory = summary.location.repository.gitDirectory }
        guard directory?.pathKey != gitWatcherPath else { return }
        gitWatcher?.cancel()
        gitWatcher = nil
        gitChangeTask?.cancel()
        gitWatcherPath = directory?.pathKey
        if let directory {
            gitWatcher = FileSystemWatcher(url: directory, events: [.write, .delete, .rename, .link, .revoke]) { [weak self] in
                self?.gitDidChange()
            }
        }
    }

    private func gitDidChange() {
        gitChangeTask?.cancel()
        gitChangeTask = Task { [weak self] in
            try? await Task.sleep(for: Self.gitChangeDelay)
            guard !Task.isCancelled, let self, let target = self.target else { return }
            self.startGitLookup(for: target, generation: self.generation, delay: .zero)
        }
    }

    private func fileDidChange() {
        fileChangeTask?.cancel()
        fileChangeTask = Task { [weak self] in
            try? await Task.sleep(for: Self.fileChangeDelay)
            guard !Task.isCancelled else { return }
            self?.refreshTarget(resetContent: false)
        }
    }

    // MARK: Locations

    func refreshLocations() {
        Task { [weak self] in
            let locations = await Task.detached(priority: .userInitiated) { LocationsProvider.discover() }.value
            guard let self else { return }
            self.locations = locations
            self.tree.setLocations(locations)
        }
    }

    private func observeVolumes() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            volumeObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshLocations() }
            })
        }
    }

    // MARK: History

    private func saveCurrentEntry() {
        history.replaceCurrent(HistoryEntry(scope: scope, selection: selection, expanded: tree.expandedURLs()))
    }

    private func apply(_ entry: HistoryEntry) {
        scope = entry.scope
        selection = entry.selection
        canGoBack = history.canGoBack
        canGoForward = history.canGoForward
        tree.setScope(entry.scope, selecting: entry.selection, expanded: entry.expanded)
        refreshTarget(resetContent: true)
    }

    // MARK: FileTreeControllerDelegate

    func fileTree(_ tree: FileTreeController, didSelect url: URL?) {
        guard url?.pathKey != selection?.pathKey else { return }
        selection = url
        refreshTarget(resetContent: true)
    }

    func fileTree(_ tree: FileTreeController, didOpenFolder url: URL) {
        navigate(to: .folder(url))
    }

    func fileTreeDidRequestPreviewFocus(_ tree: FileTreeController) { focus(.preview) }
    func fileTreeDidRequestParent(_ tree: FileTreeController) { goToParent() }
    func fileTreeDidRequestBack(_ tree: FileTreeController) { goBack() }
    func fileTreeDidRequestForward(_ tree: FileTreeController) { goForward() }
}
