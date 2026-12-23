import Combine
import Foundation

/// The Git folders the user pinned, kept as paths in the app's own preferences. Nothing is
/// written in the folders. Every window shares one list.
@MainActor
@Observable
final class PinnedFolders {
    static let key = "pinnedFolders"
    static let shared = PinnedFolders()
    /// For launches with `StartupOptions.startPathVariable`: starts empty and saves nothing, so tests
    /// never touch the user's pins.
    static let unsaved = PinnedFolders(defaults: nil)

    /// By name, then path.
    private(set) var folders: [URL]
    /// Sends the new list after each change.
    @ObservationIgnored let changes = PassthroughSubject<[URL], Never>()
    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        let paths = defaults?.stringArray(forKey: Self.key) ?? []
        folders = Self.sorted(Set(paths.filter { $0.hasPrefix("/") }.map(PathFormatting.normalize)))
    }

    func contains(_ url: URL) -> Bool {
        let key = url.pathKey
        return folders.contains { $0.pathKey == key }
    }

    func toggle(_ url: URL) {
        var paths = Set(folders.map(\.pathKey))
        if paths.remove(url.pathKey) == nil { paths.insert(url.pathKey) }
        folders = Self.sorted(paths)
        defaults?.set(folders.map(\.pathKey), forKey: Self.key)
        changes.send(folders)
    }

    private static func sorted(_ paths: Set<String>) -> [URL] {
        paths.map { URL(filePath: $0, directoryHint: .isDirectory) }.sorted {
            switch $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: $0.pathKey < $1.pathKey
            }
        }
    }
}
