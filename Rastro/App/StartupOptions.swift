import Darwin
import Foundation

enum StartupOptions {
    static let startPathVariable = "RASTRO_START_PATH"
    static let lastFolderPathKey = "lastFolderPath"

    /// The development and UI-test override also accepts an empty value to open Locations.
    @MainActor
    static func initialScope(startPath: String? = nil, defaults: UserDefaults = .standard) async -> Scope {
        guard let path = startPath ?? defaults.string(forKey: lastFolderPathKey), path.hasPrefix("/") else { return .locations }
        let url = URL(filePath: path, directoryHint: .isDirectory)
        let check = Task.detached(priority: .userInitiated) {
            SafeFileReader.withMaterializationDisabled {
                guard !Task.isCancelled else { return false }
                let resolved = url.resolvingSymlinksInPath()
                guard let values = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .volumeIsLocalKey]),
                      values.isDirectory == true else { return false }
                if startPath == nil, values.isPackage == true || values.volumeIsLocal != true { return false }
                return access(path, R_OK | X_OK) == 0
            }
        }
        return await withTaskCancellationHandler {
            await check.value && !Task.isCancelled ? .folder(url) : .locations
        } onCancel: {
            check.cancel()
        }
    }
}
