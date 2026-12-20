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
                return .repository(GitSummary(location: location))
            }
        } catch {
            return .unavailable(Self.message(for: error))
        }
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
