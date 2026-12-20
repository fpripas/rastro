import Foundation

/// What the inspector shows about Git for one item.
enum GitState: Sendable, Equatable {
    /// Not in a working tree (or nothing selected): only ordinary metadata is shown.
    case none
    /// Git can't describe this item; a short, unobtrusive explanation is shown instead.
    case unavailable(String)
    case repository(GitSummary)
}

struct GitSummary: Sendable, Equatable {
    let location: GitLocation
    /// nil when status couldn't be read; `statusNote` says why.
    var branch: GitBranch?
    var status: GitItemStatus?
    var statusNote: String?
    var remotes: [GitRemote] = []
    var isPartialClone = false
    /// `-c` settings that switch the repository's filters off; nil when that isn't possible.
    var filterOverrides: [String]?

    /// History and diffs are offered for files Git tracks, once there is a commit.
    var hasHistory: Bool {
        guard !location.isFolder, branch?.commit != nil, case .file(let state) = status else { return false }
        return state.isTracked
    }

    var hasLocalChanges: Bool {
        guard hasHistory, case .file(.changed) = status else { return false }
        return true
    }
}

struct GitFailure: Error, Sendable, Equatable {
    let message: String
}

/// The only entry point the app uses for Git. Everything here is asynchronous, bounded and
/// read-only; failures become `GitState` values, never errors in the UI.
struct GitInspector: Sendable {
    static let shared = GitInspector {
        await GitLocator.shared.executable().map { GitRunner(executable: $0) }
    }

    let makeRunner: @Sendable () async -> Result<GitRunner, GitUnavailable>

    func state(for url: URL) async -> GitState {
        let signpost = Performance.signposter.beginInterval("Git Lookup")
        defer { Performance.signposter.endInterval("Git Lookup", signpost) }

        let folder = RepositoryResolver.startingFolder(for: url).folder
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.pathKey, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .none
        }
        let runner: GitRunner
        switch await makeRunner() {
        case .success(let found):
            runner = found
        case .failure(let reason):
            return GitRootMarker.isInsideRepository(folder) ? .unavailable(reason.message) : .none
        }
        do {
            switch try await RepositoryResolver.resolve(url, runner: runner) {
            case .outside, .gitDirectory:
                return .none
            case .untrusted:
                return .unavailable(String(localized: "Git doesn’t trust this repository because another user owns it. Rastro doesn’t change Git’s settings, so Git details aren’t shown."))
            case .failed(let message):
                return .unavailable(String(localized: "Git can’t read this repository: \(message)"))
            case .inside(let location):
                return .repository(await describe(location, runner: runner))
            }
        } catch {
            return .unavailable(Self.message(for: error))
        }
    }

    /// Remotes, branch and status for an item already known to be in a working tree. Config is read
    /// first so that every filter driver can be switched off before Git looks at working-tree files.
    func describe(_ location: GitLocation, runner: GitRunner) async -> GitSummary {
        var summary = GitSummary(location: location)
        let root = location.repository.rootURL
        do {
            let config = GitConfigSnapshot.parse(try await runner.run(GitConfigSnapshot.command, in: root).stdout)
            summary.remotes = config.remotes
            summary.isPartialClone = config.isPartialClone
            summary.filterOverrides = config.filterOverrides
            guard let overrides = config.filterOverrides else {
                summary.statusNote = String(localized: "Status isn’t shown because this repository configures a filter that Rastro can’t safely switch off.")
                return summary
            }
            let output = try await runner.run(
                GitStatusReport.command(relativePath: location.relativePath, isFolder: location.isFolder), in: root, overrides: overrides)
            guard output.succeeded else {
                summary.statusNote = String(localized: "Git couldn’t read the status: \(output.errorSummary)")
                return summary
            }
            let report = GitStatusReport.parse(output.stdout, isTruncated: output.isTruncated)
            summary.branch = report.branch
            summary.status = report.status(for: location.relativePath, isFolder: location.isFolder)
        } catch {
            summary.statusNote = Self.message(for: error)
        }
        return summary
    }

    /// Commits that changed one file, newest first.
    func history(_ request: GitHistoryRequest) async -> Result<GitHistoryPage, GitFailure> {
        let state = Performance.signposter.beginInterval("Git History")
        defer { Performance.signposter.endInterval("Git History", state) }
        let runner: GitRunner
        switch await makeRunner() {
        case .success(let value): runner = value
        case .failure(let unavailable): return .failure(GitFailure(message: unavailable.message))
        }
        do {
            let output = try await runner.run(GitHistory.command(request), in: request.location.repository.rootURL)
            guard output.succeeded else { return .failure(GitFailure(message: output.errorSummary)) }
            return .success(GitHistory.parse(output.stdout, request: request, isTruncated: output.isTruncated))
        } catch {
            return .failure(GitFailure(message: Self.message(for: error)))
        }
    }

    /// The file as committed, what a commit changed, or the local changes, for the middle panel.
    func revision(_ request: GitRevisionRequest) async -> GitRevisionContent {
        let state = Performance.signposter.beginInterval("Git Revision")
        defer { Performance.signposter.endInterval("Git Revision", state) }
        let runner: GitRunner
        switch await makeRunner() {
        case .success(let value): runner = value
        case .failure(let unavailable): return .unavailable(unavailable.message)
        }
        let root = request.location.repository.rootURL
        do {
            guard let commit = request.commit else {
                guard let overrides = request.filterOverrides else {
                    return .unavailable(String(localized: "Local changes aren’t shown because this repository configures a filter that Rastro can’t safely switch off."))
                }
                let output = try await runner.run(GitRevision.localDiffCommand(request.location), in: root, overrides: overrides)
                guard output.succeeded else { return .unavailable(Self.revisionMessage(for: output, isPartialClone: request.isPartialClone)) }
                return .diff(DiffPreview(text: output.text, isTruncated: output.isTruncated))
            }
            switch request.kind {
            case .changes:
                let output = try await runner.run(GitRevision.commitDiffCommand(commit), in: root)
                guard output.succeeded else { return .unavailable(Self.revisionMessage(for: output, isPartialClone: request.isPartialClone)) }
                return .diff(DiffPreview(text: output.text, isTruncated: output.isTruncated))
            case .file:
                if commit.change == .deleted {
                    return .unavailable(String(localized: "This commit deleted the file."))
                }
                let name = request.target.deletingLastPathComponent().appending(path: (commit.path as NSString).lastPathComponent)
                guard let limit = PreviewLoader.byteLimit(for: name) else {
                    return .file(PreviewLoader.content(of: Data(), totalSize: 0, url: name))
                }
                let output = try await runner.run(GitRevision.fileCommand(commit, limit: limit), in: root)
                guard output.succeeded else { return .unavailable(Self.revisionMessage(for: output, isPartialClone: request.isPartialClone)) }
                var total = Int64(output.stdout.count)
                if output.isTruncated {
                    let size = try await runner.run(GitRevision.sizeCommand(commit), in: root)
                    total = Int64(size.text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? total + 1
                }
                try Task.checkCancellation()
                return .file(PreviewLoader.content(of: output.stdout, totalSize: total, url: name))
            }
        } catch let error as GitError {
            return .unavailable(Self.message(for: error))
        } catch {
            return .unavailable(Self.message(for: .cancelled))
        }
    }

    /// Git's message for a failed revision, or a plain explanation when the object simply isn't on
    /// this Mac (a partial clone): Rastro never downloads it.
    static func revisionMessage(for output: GitOutput, isPartialClone: Bool) -> String {
        let stderr = output.stderr.lowercased()
        if isPartialClone || stderr.contains("promisor remote") || stderr.contains("lazy fetching disabled") {
            return String(localized: "This version isn’t on this Mac. The repository is a partial clone, and Rastro never downloads missing files.")
        }
        return output.errorSummary
    }

    static func message(for error: GitError) -> String {
        switch error {
        case .cancelled: String(localized: "Cancelled.")
        case .timedOut: String(localized: "Git took too long to respond.")
        case .launchFailed(let message): String(localized: "Git couldn’t be started: \(message)")
        case .disallowed(let command): String(localized: "Refused to run a Git command that isn’t read-only (\(command)).")
        }
    }
}
