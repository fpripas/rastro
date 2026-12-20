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

    static func message(for error: GitError) -> String {
        switch error {
        case .cancelled: String(localized: "Cancelled.")
        case .timedOut: String(localized: "Git took too long to respond.")
        case .launchFailed(let message): String(localized: "Git couldn’t be started: \(message)")
        case .disallowed(let command): String(localized: "Refused to run a Git command that isn’t read-only (\(command)).")
        }
    }
}
