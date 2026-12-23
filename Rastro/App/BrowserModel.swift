import AppKit
import Combine
import SwiftUI

/// The three areas of the window, for focus commands.
enum Pane: Hashable {
    case navigation, preview, inspector
}

/// The places the navigation bar always offers.
enum ScopeShortcut: Hashable {
    case locations
    case home
    case pinned
}

/// How a JSON, CSV or TSV file is shown: as an outline or table, or as its text.
enum StructuredMode: String, Hashable {
    case structured
    case source
}

enum MarkdownMode: String, Hashable {
    case rendered, source
}

/// One back/forward history step: where the navigation pane was rooted, what was selected,
/// which folders were expanded and how far it was scrolled.
struct HistoryEntry {
    var scope: Scope
    var selection: URL?
    var expanded: [URL] = []
    /// nil to show the selection wherever it is, or the top.
    var scroll: CGFloat?
}

/// Commits for the file or folder the Git section describes. `key` changes with the item and with HEAD.
struct CommitHistory {
    /// The files of a commit opened in a folder's history.
    enum Files {
        case loading
        case loaded(GitCommitFiles)
        case failed(String)
    }

    let key: String
    let target: URL
    let head: String
    let isPartialClone: Bool
    var request: GitHistoryRequest
    var page: GitHistoryPage?
    var isLoading = true
    var error: String?
    /// Commits opened to show their files, by hash. Folders only.
    var openCommits: Set<String> = []
    var files: [String: Files] = [:]

    var isFolder: Bool { request.location.isFolder }
}

/// A committed version, a commit's changes or the local changes, shown instead of the working copy.
struct RevisionState {
    let request: GitRevisionRequest
    /// nil while loading.
    var content: GitRevisionContent?

    var isShowingDiff: Bool {
        if case .diff? = content { true } else { false }
    }
}

/// View ▸ Zoom In, Zoom Out and Actual Size.
enum ZoomCommand {
    case zoomIn, zoomOut, actualSize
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
    typealias ApplicationsLoading = @Sendable (URL) -> OpenWithApplications
    typealias GitLoading = @Sendable (URL) async -> GitState
    typealias HistoryLoading = @Sendable (GitHistoryRequest) async -> Result<GitHistoryPage, GitFailure>
    typealias CommitFilesLoading = @Sendable (GitCommitFilesRequest) async -> Result<GitCommitFiles, GitFailure>
    typealias RevisionLoading = @Sendable (GitRevisionRequest) async -> GitRevisionContent

    static let showHiddenFilesKey = "showHiddenFiles"
    static let showStatusBarKey = "showStatusBar"
    /// Text zoom levels, shared by Markdown, plain text and diffs.
    static let textZoomLevels: [Double] = [0.5, 0.67, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    static let fileChangeDelay: Duration = .milliseconds(200)
    /// Git runs only once the selection rests this long, so key-repeat browsing starts no processes.
    static let gitDelay: Duration = .milliseconds(60)
    /// Changes inside the Git directory (index, HEAD, refs) are coalesced for this long.
    static let gitChangeDelay: Duration = .milliseconds(300)

    private(set) var scope: Scope
    private(set) var selection: URL?
    private(set) var historyCanGoBack = false
    private(set) var historyCanGoForward = false
    /// Documents opened by following links from Markdown. While it is active, the preview,
    /// inspector and file watching follow its last document and the file list keeps its selection.
    private(set) var trail: DocumentTrail?
    /// A file opened from a commit in a folder's history. While it is set, the preview, inspector
    /// paths and file list follow it, and the inspector keeps the folder's commits.
    private(set) var commitFile: URL?
    /// A problem with the last link followed, shown under the preview's header until dismissed.
    private(set) var linkMessage: String?
    /// A heading to scroll to once its document is shown.
    private(set) var anchorRequest: AnchorRequest?
    private(set) var preview: PreviewState = .empty
    private(set) var metadata: FileMetadata?
    /// Git context for `gitTarget`. It may briefly describe the previous selection while Git runs,
    /// so the inspector doesn't flicker; actions use `currentGitLocation`, which never lags.
    private(set) var git: GitState = .none
    private(set) var gitTarget: URL?
    /// History of the file or folder in `git`, or of the folder `commitFile` was opened from; nil
    /// when it has none (untracked or ignored items, no commits).
    private(set) var commitHistory: CommitHistory?
    /// Set while the middle panel shows a revision instead of the working copy.
    private(set) var revision: RevisionState?
    /// Whether a commit opens as the file it committed or as its changes; kept between commits.
    private(set) var revisionKind: GitRevisionRequest.Kind = .changes
    private(set) var locations: [Location] = []
    var markdownMode: MarkdownMode = .rendered
    var structuredMode: StructuredMode = .structured
    /// The same choices for a committed file, whose source marks what the commit changed.
    var revisionMarkdownMode: MarkdownMode = .source
    var revisionStructuredMode: StructuredMode = .source
    /// Text size for Markdown, plain text and diffs; kept until the app quits.
    private(set) var textZoom: Double = 1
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

    var isStatusBarVisible: Bool {
        didSet {
            guard isStatusBarVisible != oldValue else { return }
            defaults.set(isStatusBarVisible, forKey: Self.showStatusBarKey)
        }
    }

    /// Pinned folders, shared by every window.
    let pins: PinnedFolders

    @ObservationIgnored let tree = FileTreeController()
    /// Zoom for the image or PDF being shown, for the View menu.
    @ObservationIgnored weak var mediaZoom: (any Zoomable)?
    @ObservationIgnored let homeURL: URL
    /// The AppKit view of the current preview (text, image, PDF), for focus commands.
    @ObservationIgnored weak var previewFocusView: NSView?

    @ObservationIgnored private var history = NavigationHistory<HistoryEntry>()
    /// Locations, Home and Pinned as they were last left, to come back to.
    @ObservationIgnored private var places: [Scope: HistoryEntry] = [:]
    @ObservationIgnored private let placeScopes: Set<Scope>
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let remembersFolder: Bool
    @ObservationIgnored private let loadPreview: PreviewLoading
    @ObservationIgnored private let loadMetadata: MetadataLoading
    @ObservationIgnored private let loadApplications: ApplicationsLoading
    @ObservationIgnored private let loadGit: GitLoading
    @ObservationIgnored private let loadHistory: HistoryLoading
    @ObservationIgnored private let loadCommitFiles: CommitFilesLoading
    @ObservationIgnored private let loadRevision: RevisionLoading
    @ObservationIgnored private var historyTask: Task<Void, Never>?
    @ObservationIgnored private var commitFilesTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var revisionTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var metadataTask: Task<Void, Never>?
    @ObservationIgnored private var gitTask: Task<Void, Never>?
    @ObservationIgnored private var gitWatcher: FileSystemWatcher?
    @ObservationIgnored private var gitWatcherPath: String?
    @ObservationIgnored private var gitChangeTask: Task<Void, Never>?
    @ObservationIgnored private var fileWatcher: FileSystemWatcher?
    @ObservationIgnored private var fileChangeTask: Task<Void, Never>?
    @ObservationIgnored private var volumeObserver: AnyCancellable?
    @ObservationIgnored private var pinsObserver: AnyCancellable?
    @ObservationIgnored private var focusCounter = 0
    @ObservationIgnored private var anchorCounter = 0

    init(
        defaults: UserDefaults = .standard,
        pins: PinnedFolders? = nil,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        initialScope: Scope = .locations,
        remembersFolder: Bool = true,
        discoversLocations: Bool = true,
        loadPreview: @escaping PreviewLoading = { PreviewLoader.load($0) },
        loadMetadata: @escaping MetadataLoading = { FileMetadata.load($0) },
        loadApplications: @escaping ApplicationsLoading = { OpenWithApplications.load(for: $0) },
        loadGit: @escaping GitLoading = { await GitInspector.shared.state(for: $0) },
        loadHistory: @escaping HistoryLoading = { await GitInspector.shared.history($0) },
        loadCommitFiles: @escaping CommitFilesLoading = { await GitInspector.shared.commitFiles($0) },
        loadRevision: @escaping RevisionLoading = { await GitInspector.shared.revision($0) }
    ) {
        self.defaults = defaults
        self.pins = pins ?? PinnedFolders(defaults: defaults)
        self.remembersFolder = remembersFolder
        self.homeURL = homeURL
        placeScopes = [.locations, .pinned, .folder(homeURL)]
        self.loadPreview = loadPreview
        self.loadMetadata = loadMetadata
        self.loadApplications = loadApplications
        self.loadGit = loadGit
        self.loadHistory = loadHistory
        self.loadCommitFiles = loadCommitFiles
        self.loadRevision = loadRevision
        self.showHiddenFiles = defaults.bool(forKey: Self.showHiddenFilesKey)
        self.isStatusBarVisible = defaults.object(forKey: Self.showStatusBarKey) as? Bool ?? true
        self.scope = initialScope
        history.visit(HistoryEntry(scope: initialScope))
        tree.delegate = self
        tree.alwaysKeptScopes = placeScopes
        tree.setShowsHiddenFiles(showHiddenFiles)
        tree.setPinned(self.pins.folders)
        pinsObserver = self.pins.changes.sink { [weak self] folders in
            MainActor.assumeIsolated { self?.tree.setPinned(folders) }
        }
        tree.setScope(initialScope, selecting: nil, expanded: [])
        refreshTarget(resetContent: true)
        if discoversLocations {
            refreshLocations()
            observeVolumes()
        }
    }

    deinit {
        previewTask?.cancel()
        metadataTask?.cancel()
        gitTask?.cancel()
        historyTask?.cancel()
        commitFilesTasks.values.forEach { $0.cancel() }
        revisionTask?.cancel()
        fileChangeTask?.cancel()
        gitChangeTask?.cancel()
    }

    // MARK: Titles

    var title: String {
        switch scope {
        case .locations: String(localized: "Locations")
        case .pinned: String(localized: "Pinned")
        case .folder(let url):
            locations.first { $0.id == url.pathKey }?.name ?? (url.pathKey == "/" ? "/" : url.lastPathComponent)
        }
    }

    /// What the preview and inspector describe: the document trail's current document, the file
    /// opened from a commit, the selection, or the current folder.
    var target: URL? {
        if let trail, trail.isActive { return trail.current }
        return commitFile ?? selection ?? scope.folderURL
    }

    /// Back and Forward step through the document trail before the folder history.
    var canGoBack: Bool { trail?.canGoBack == true || historyCanGoBack }
    var canGoForward: Bool { trail?.canGoForward == true || historyCanGoForward }

    /// The documents in the trail, oldest first; empty when no trail is shown.
    var trailItems: [URL] {
        guard let trail, trail.isActive else { return [] }
        return trail.items
    }

    // MARK: Navigation

    var canGoToParent: Bool { scope.folderURL != nil }

    /// Locations, Home and Pinned come back as they were left, with `selection` selected instead
    /// when given; any other folder starts closed.
    func navigate(to newScope: Scope, selecting selection: URL? = nil) {
        saveCurrentEntry()
        var entry = places[newScope] ?? HistoryEntry(scope: newScope)
        if let selection {
            entry.selection = selection
            entry.scroll = nil
        }
        history.visit(entry)
        apply(entry)
    }

    /// For the navigation bar and its menu items: nothing to do when already there.
    private func goToPlace(_ place: Scope) {
        if scope != place { navigate(to: place) }
    }

    func goBack() {
        if var trail, trail.canGoBack {
            trail.goBack()
            showTrail(trail)
            return
        }
        trail = nil
        saveCurrentEntry()
        if let entry = history.goBack() { apply(entry) }
    }

    func goForward() {
        if var trail, trail.canGoForward {
            trail.goForward()
            showTrail(trail)
            return
        }
        trail = nil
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

    func goHome() { goToPlace(.folder(homeURL)) }

    /// Which button of the navigation bar matches where the window is, if any.
    var currentShortcut: ScopeShortcut? {
        switch scope {
        case .locations: .locations
        case .pinned: .pinned
        case .folder(let url): url.pathKey == homeURL.pathKey ? .home : nil
        }
    }

    func goToLocations() { goToPlace(.locations) }
    func goToPinned() { goToPlace(.pinned) }

    // MARK: Pinned folders

    var isTargetPinned: Bool { target.map(pins.contains) ?? false }

    /// Any folder can be pinned, but not a package; anything pinned can be unpinned.
    var canTogglePin: Bool {
        if isTargetPinned { return true }
        guard case .loaded(.directory(let folder)) = preview else { return false }
        return !folder.isPackage
    }

    func togglePin() {
        guard canTogglePin, let target else { return }
        togglePin(of: target)
    }

    /// Pinning a folder shows it in Pinned, in this window; unpinning goes nowhere.
    private func togglePin(of url: URL) {
        pins.toggle(url)
        guard pins.contains(url) else { return }
        if scope == .pinned { select(url) } else { navigate(to: .pinned, selecting: url) }
    }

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

    func select(_ url: URL?) {
        let wasShowingSomethingElse = endDetour()
        guard url?.pathKey != selection?.pathKey || wasShowingSomethingElse else { return }
        selection = url
        tree.select(url)
        refreshTarget(resetContent: true)
    }

    // MARK: Links and the document trail

    private enum LinkTarget: Sendable {
        case missing, folder, package, file
    }

    /// Follows a link clicked in the Markdown document `document` to a local file or folder.
    /// A file opens in the middle panel and joins the trail, which starts with `document`; a folder
    /// opens in the file list; a missing target changes nothing and says so.
    func followLink(_ url: URL, from document: URL) async {
        let file = url.normalizedFileURL
        let fragment = url.fragment(percentEncoded: false).flatMap { $0.isEmpty ? nil : $0 }
        let kind = await Task.detached(priority: .userInitiated) { () -> LinkTarget in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file.pathKey, isDirectory: &isDirectory) else { return .missing }
            guard isDirectory.boolValue else { return .file }
            let isPackage = (try? file.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
            return isPackage == true ? .package : .folder
        }.value
        // The reader may have moved on while the filesystem was checked.
        guard target?.pathKey == document.pathKey else { return }
        switch kind {
        case .missing:
            linkMessage = String(localized: "There’s no file or folder at “\(PathFormatting.absolutePath(of: file))”.")
        case .folder:
            navigate(to: .folder(file))
        case .package:
            navigate(to: .folder(file.deletingLastPathComponent()), selecting: file)
        case .file:
            var trail = self.trail ?? DocumentTrail(root: document)
            trail.follow(file)
            anchorRequest = nil
            if let fragment {
                anchorCounter += 1
                anchorRequest = AnchorRequest(url: file, fragment: fragment, id: anchorCounter)
            }
            showTrail(trail, keepingAnchor: true)
        }
    }

    /// Shows an earlier document in the trail, as if Back were chosen until it appears.
    func goToTrailItem(_ index: Int) {
        guard var trail, trail.isActive, index < trail.items.count - 1 else { return }
        trail.goBack(to: index)
        showTrail(trail)
    }

    func showLinkMessage(_ message: String) { linkMessage = message }

    func dismissLinkMessage() { linkMessage = nil }

    private func showTrail(_ trail: DocumentTrail, keepingAnchor: Bool = false) {
        self.trail = trail
        commitFile = nil
        if !keepingAnchor { anchorRequest = nil }
        revealInFileList(trail.current)
        refreshTarget(resetContent: true)
    }

    /// Opens the file list's folders down to the document shown and selects it, when the list
    /// can show it; the list's folder never changes. Otherwise the list shows no selection.
    /// The selection is set first, so the tree reporting it back doesn't end the trail.
    private func revealInFileList(_ url: URL) {
        if tree.canReveal(url) {
            selection = url
            tree.reveal(url)
        } else {
            selection = nil
            tree.select(nil)
        }
    }

    /// Drops the trail and the file opened from a commit, so the file list decides what is shown.
    /// Returns whether either was deciding the target.
    @discardableResult
    private func endDetour() -> Bool {
        let wasActive = trail?.isActive == true || commitFile != nil
        trail = nil
        commitFile = nil
        anchorRequest = nil
        return wasActive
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

    /// Apps that can open the current item, for Open With; loaded with its metadata.
    private(set) var openWithApplications: OpenWithApplications = .none

    var canRevealInFinder: Bool { metadata?.exists == true }

    func revealInFinder() {
        guard canRevealInFinder, let target else { return }
        FileActions.reveal(target)
    }

    func open(with app: URL) {
        guard let target else { return }
        FileActions.open(target, with: app)
    }

    /// Where the current target sits in a repository, once Git has described it.
    var currentGitLocation: GitLocation? {
        guard let target, gitTarget?.pathKey == target.pathKey, case .repository(let summary) = git else { return nil }
        return summary.location
    }

    var canCopyGitRelativePath: Bool { currentGitLocation != nil }

    /// The Git summary of the current target, once Git has described it.
    var currentGitSummary: GitSummary? {
        guard let target, gitTarget?.pathKey == target.pathKey, case .repository(let summary) = git else { return nil }
        return summary
    }

    var canShowLocalChanges: Bool { currentGitSummary?.hasLocalChanges == true }
    var isShowingRevision: Bool { revision != nil }

    // MARK: Zoom

    var canZoomTextIn: Bool { textZoom < Self.textZoomLevels.last! }
    var canZoomTextOut: Bool { textZoom > Self.textZoomLevels.first! }

    func zoomTextIn() {
        textZoom = Self.textZoomLevels.first { $0 > textZoom + 0.001 } ?? textZoom
    }

    func zoomTextOut() {
        textZoom = Self.textZoomLevels.last { $0 < textZoom - 0.001 } ?? textZoom
    }

    func resetTextZoom() { textZoom = 1 }

    private enum ZoomKind { case text, media, none }

    /// What's in the middle panel, as far as zoom is concerned.
    private var zoomKind: ZoomKind {
        let content: PreviewContent?
        if let revision {
            switch revision.content {
            case .diff?: return .text
            case .file(let file)?: content = file
            default: return .none
            }
        } else if case .loaded(let loaded) = preview {
            content = loaded
        } else {
            content = nil
        }
        switch content {
        case .text?, .markdown?: return .text
        case .image?, .pdf?: return .media
        default: return .none
        }
    }

    private var showsText: Bool { zoomKind == .text }
    private var showsMedia: Bool { zoomKind == .media }

    func canZoom(_ command: ZoomCommand) -> Bool {
        if showsText {
            switch command {
            case .zoomIn: return canZoomTextIn
            case .zoomOut: return canZoomTextOut
            case .actualSize: return textZoom != 1
            }
        }
        return showsMedia
    }

    /// Text previews share one zoom level; images and PDFs zoom on their own.
    func zoom(_ command: ZoomCommand) {
        if showsText {
            switch command {
            case .zoomIn: zoomTextIn()
            case .zoomOut: zoomTextOut()
            case .actualSize: resetTextZoom()
            }
        } else if showsMedia, let mediaZoom {
            switch command {
            case .zoomIn: mediaZoom.zoomIn()
            case .zoomOut: mediaZoom.zoomOut()
            case .actualSize: mediaZoom.zoomToActualSize()
            }
        }
    }

    // MARK: History and revisions

    func loadMoreHistory() {
        guard var history = commitHistory, let page = history.page, page.hasMore, !history.isLoading else { return }
        let request = GitHistoryRequest(location: history.request.location, limit: page.commits.count + GitHistory.pageSize,
                                        followRenames: history.request.followRenames)
        history.isLoading = true
        commitHistory = history
        startHistoryLoad(request, key: history.key)
    }

    /// Opens a commit from the file's history in the middle panel.
    func showRevision(_ commit: GitCommit) {
        guard let target, let summary = currentGitSummary, !summary.location.isFolder else { return }
        openRevision(GitRevisionRequest(target: target, location: summary.location, commit: commit, kind: revisionKind,
                                        isPartialClone: summary.isPartialClone))
    }

    /// Shows or hides the files a commit in the folder's history changed.
    func toggleCommit(_ commit: GitCommit) {
        guard var history = commitHistory, history.isFolder else { return }
        let hash = commit.hash
        defer { commitHistory = history }
        if history.openCommits.remove(hash) != nil {
            commitFilesTasks.removeValue(forKey: hash)?.cancel()
            // A list that was still loading, or failed, is read again next time.
            if case .loaded? = history.files[hash] {} else { history.files[hash] = nil }
            return
        }
        history.openCommits.insert(hash)
        guard history.files[hash] == nil else { return }
        history.files[hash] = .loading
        let request = GitCommitFilesRequest(location: history.request.location, hash: hash, isPartialClone: history.isPartialClone)
        let loadCommitFiles = loadCommitFiles
        commitFilesTasks[hash] = Task.detached(priority: .userInitiated) { [weak self] in
            let result = await loadCommitFiles(request)
            guard !Task.isCancelled else { return }
            await self?.applyCommitFiles(result, for: request)
        }
    }

    private func applyCommitFiles(_ result: Result<GitCommitFiles, GitFailure>, for request: GitCommitFilesRequest) {
        guard !Task.isCancelled, commitHistory?.request.location == request.location else { return }
        commitFilesTasks[request.hash] = nil
        commitHistory?.files[request.hash] = switch result {
        case .success(let files): .loaded(files)
        case .failure(let failure): .failed(failure.message)
        }
    }

    /// Opens what a commit in the folder's history changed in one file, and finds the file in the
    /// file list. The inspector keeps the folder's commits until something is chosen in the list.
    func showCommitFile(_ file: GitCommitFile, in commit: GitCommit) {
        guard let history = commitHistory, history.isFolder else { return }
        let repository = history.request.location.repository
        let url = repository.rootURL.appending(path: file.path, directoryHint: .notDirectory).normalizedFileURL
        guard url.isDescendant(of: repository.rootURL) else { return } // a tree entry named ".."
        let isShown = commitFile?.pathKey == url.pathKey
        endDetour()
        commitFile = url
        revealInFileList(url)
        if !isShown { refreshTarget(resetContent: true) }
        requestFocus(.inspector)
        openRevision(GitRevisionRequest(target: url, location: GitLocation(repository: repository, relativePath: file.path, isFolder: false),
                                        commit: commit.applied(to: file), kind: revisionKind, isPartialClone: history.isPartialClone))
    }

    /// Whether the middle panel shows this file's changes in this commit.
    func isShowing(_ file: GitCommitFile, in commit: GitCommit) -> Bool {
        guard commitFile != nil, let shown = revision?.request.commit else { return false }
        return shown.hash == commit.hash && shown.path == file.path
    }

    /// Shows the working copy's changes since the last commit.
    func showLocalChanges() {
        guard let target, let summary = currentGitSummary, summary.hasLocalChanges else { return }
        openRevision(GitRevisionRequest(target: target, location: summary.location, commit: nil, kind: .changes,
                                        isPartialClone: summary.isPartialClone))
    }

    func setRevisionKind(_ kind: GitRevisionRequest.Kind) {
        revisionKind = kind
        guard var request = revision?.request, request.commit != nil, request.kind != kind else { return }
        request.kind = kind
        openRevision(request)
    }

    func showWorkingCopy() {
        revisionTask?.cancel()
        revision = nil
    }

    private func openRevision(_ request: GitRevisionRequest, keepingContent: Bool = false) {
        revisionTask?.cancel()
        let content = keepingContent ? revision?.content : nil
        revision = RevisionState(request: request, content: content)
        let loadRevision = loadRevision
        let current = generation
        revisionTask = Task.detached(priority: .userInitiated) { [weak self] in
            let content = await loadRevision(request)
            await self?.applyRevision(content, for: request, generation: current)
        }
    }

    private func applyRevision(_ content: GitRevisionContent, for request: GitRevisionRequest, generation: Int) {
        // Refreshing the selected file only invalidates diffs of its working copy.
        guard !Task.isCancelled, revision?.request == request else { return }
        if request.isLocalChanges, generation != self.generation { return }
        revision = RevisionState(request: request, content: content)
    }

    /// Loads the first page of history when the described item or its HEAD changed.
    private func updateHistory(for state: GitState, target: URL) {
        if commitFile != nil, let current = commitHistory, current.isFolder {
            // The folder's commits stay while its files are read; only a new HEAD reloads them.
            guard case .repository(let summary) = state, let head = summary.branch?.commit, head != current.head,
                  summary.location.repository == current.request.location.repository else { return }
            beginHistory(for: current.target, location: current.request.location, head: head,
                         followRenames: current.request.followRenames, isPartialClone: summary.isPartialClone)
            return
        }
        guard case .repository(let summary) = state, let head = summary.historyHead else {
            clearHistory()
            return
        }
        beginHistory(for: target, location: summary.location, head: head,
                     followRenames: summary.historyFollowsRenames, isPartialClone: summary.isPartialClone)
    }

    private func beginHistory(for target: URL, location: GitLocation, head: String, followRenames: Bool, isPartialClone: Bool) {
        let key = "\(target.pathKey)\n\(location.relativePath)\n\(head)\n\(followRenames)"
        guard commitHistory?.key != key else { return }
        let request = GitHistoryRequest(location: location, limit: GitHistory.pageSize, followRenames: followRenames)
        var history = CommitHistory(key: key, target: target, head: head, isPartialClone: isPartialClone, request: request)
        if let old = commitHistory, old.target.pathKey == target.pathKey, old.request.location == location {
            // Commits never change, so the ones that are open stay open when a new one arrives.
            history.openCommits = old.openCommits
            history.files = old.files
        } else {
            cancelCommitFiles()
        }
        commitHistory = history
        startHistoryLoad(request, key: key)
    }

    private func clearHistory() {
        historyTask?.cancel()
        cancelCommitFiles()
        commitHistory = nil
    }

    private func cancelCommitFiles() {
        commitFilesTasks.values.forEach { $0.cancel() }
        commitFilesTasks = [:]
    }

    private func startHistoryLoad(_ request: GitHistoryRequest, key: String) {
        historyTask?.cancel()
        let loadHistory = loadHistory
        historyTask = Task.detached(priority: .utility) { [weak self] in
            let result = await loadHistory(request)
            guard !Task.isCancelled else { return }
            await self?.applyHistory(result, request: request, key: key)
        }
    }

    private func applyHistory(_ result: Result<GitHistoryPage, GitFailure>, request: GitHistoryRequest, key: String) {
        guard var history = commitHistory, history.key == key else { return }
        history.request = request
        history.isLoading = false
        switch result {
        case .success(let page):
            history.page = page
            history.error = nil
        case .failure(let failure):
            history.error = failure.message
        }
        commitHistory = history
    }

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
            revisionTask?.cancel()
            revision = nil
            linkMessage = nil
        }

        guard let target else {
            preview = .empty
            metadata = nil
            openWithApplications = .none
            git = .none
            gitTarget = nil
            clearHistory()
            updateGitWatcher(for: .none)
            return
        }
        if resetContent {
            preview = .loading(target)
            // Without metadata the inspector is empty; keep it, and its scroll position, while the
            // files of a commit are opened from it.
            if commitFile == nil { metadata = nil }
            openWithApplications = .none
        }

        let loadPreview = loadPreview
        previewTask = Task.detached(priority: .userInitiated) { [weak self] in
            let content = loadPreview(target)
            guard !Task.isCancelled else { return }
            await self?.applyPreview(content, generation: current)
        }
        let loadMetadata = loadMetadata
        let loadApplications = loadApplications
        metadataTask = Task.detached(priority: .utility) { [weak self] in
            let metadata = loadMetadata(target)
            guard !Task.isCancelled else { return }
            await self?.applyMetadata(metadata, generation: current)
            guard metadata.exists else { return }
            let applications = loadApplications(target)
            guard !Task.isCancelled else { return }
            await self?.applyApplications(applications, generation: current)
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
        if commitFile?.pathKey == metadata.url.pathKey, !metadata.exists {
            // Deleted or renamed since the commit: there is no row to select.
            selection = nil
            tree.select(nil)
        }
    }

    private func applyApplications(_ applications: OpenWithApplications, generation: Int) {
        guard generation == self.generation, applications != openWithApplications else { return }
        openWithApplications = applications
    }

    private func applyGit(_ state: GitState, for target: URL, generation: Int) {
        guard generation == self.generation else { return }
        if git != state { git = state }
        gitTarget = target
        updateGitWatcher(for: state)
        updateHistory(for: state, target: target)
        if let request = revision?.request, request.isLocalChanges {
            if case .repository(let summary) = state, summary.hasLocalChanges || summary.status == nil {
                openRevision(request, keepingContent: true)
            } else {
                showWorkingCopy() // committed or reverted elsewhere: nothing left to compare
            }
        }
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
        let names = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification]
        volumeObserver = Publishers.MergeMany(names.map { center.publisher(for: $0) })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshLocations() }
    }

    // MARK: History

    private func saveCurrentEntry() {
        let entry = HistoryEntry(scope: scope, selection: selection, expanded: tree.expandedURLs(), scroll: tree.scrollOffset)
        history.replaceCurrent(entry)
        if placeScopes.contains(scope) { places[scope] = entry }
    }

    private func apply(_ entry: HistoryEntry) {
        endDetour()
        scope = entry.scope
        if remembersFolder, let folder = scope.folderURL?.pathKey, defaults.string(forKey: StartupOptions.lastFolderPathKey) != folder {
            defaults.set(folder, forKey: StartupOptions.lastFolderPathKey)
        }
        selection = entry.selection
        historyCanGoBack = history.canGoBack
        historyCanGoForward = history.canGoForward
        tree.setScope(entry.scope, selecting: entry.selection, expanded: entry.expanded, scroll: entry.scroll)
        refreshTarget(resetContent: true)
    }

    // MARK: FileTreeControllerDelegate

    func fileTree(_ tree: FileTreeController, didSelect url: URL?) {
        // The tree also reports the selection it restores after loading rows; only a change ends a detour.
        guard url?.pathKey != selection?.pathKey else { return }
        endDetour()
        selection = url
        refreshTarget(resetContent: true)
    }

    /// Clicking the file a commit opened, already selected, goes back to the file's own details.
    func fileTree(_ tree: FileTreeController, didClick url: URL) {
        guard commitFile != nil, url.pathKey == selection?.pathKey else { return }
        endDetour()
        refreshTarget(resetContent: true)
    }

    func fileTree(_ tree: FileTreeController, didTogglePinOf url: URL) { togglePin(of: url) }

    func fileTree(_ tree: FileTreeController, didOpenFolder url: URL) {
        navigate(to: .folder(url))
    }

    func fileTreeDidRequestPreviewFocus(_ tree: FileTreeController) { focus(.preview) }
    func fileTreeDidRequestParent(_ tree: FileTreeController) { goToParent() }
    func fileTreeDidRequestBack(_ tree: FileTreeController) { goBack() }
    func fileTreeDidRequestForward(_ tree: FileTreeController) { goForward() }
}
