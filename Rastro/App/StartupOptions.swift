import Foundation

/// Development and UI-test hook: `RASTRO_START_PATH=/some/folder` opens that folder instead of
/// Locations. Ignored unless it names an existing folder. Nothing is persisted.
enum StartupOptions {
    static var initialScope: Scope {
        guard let path = ProcessInfo.processInfo.environment["RASTRO_START_PATH"], !path.isEmpty else { return .locations }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return .locations }
        return .folder(URL(filePath: path, directoryHint: .isDirectory))
    }
}
