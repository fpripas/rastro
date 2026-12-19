import Foundation

/// A throwaway fixture folder under the test process's temporary directory.
/// Never points at user data. Call `remove()` (or rely on `deinit`) to delete it.
final class TemporaryDirectory {
    let url: URL

    init(_ label: String = #function) throws {
        let safeLabel = label.filter { $0.isLetter || $0.isNumber }
        let base = FileManager.default.temporaryDirectory
            .appending(path: "RastroTests-\(safeLabel.prefix(40))-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // Resolve /var -> /private/var once so every URL derived from it compares consistently.
        url = base.resolvingSymlinksInPath()
    }

    deinit { remove() }

    @discardableResult
    func file(_ relativePath: String, _ contents: String) throws -> URL {
        try file(relativePath, data: Data(contents.utf8))
    }

    @discardableResult
    func file(_ relativePath: String, data: Data) throws -> URL {
        let fileURL = url.appending(path: relativePath, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL)
        return fileURL
    }

    @discardableResult
    func directory(_ relativePath: String) throws -> URL {
        let dirURL = url.appending(path: relativePath, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        return dirURL
    }

    @discardableResult
    func symlink(_ relativePath: String, to destination: String) throws -> URL {
        let linkURL = url.appending(path: relativePath, directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(atPath: linkURL.path(percentEncoded: false), withDestinationPath: destination)
        return linkURL
    }

    func setPermissions(_ relativePath: String, _ mode: Int) throws {
        let target = url.appending(path: relativePath)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path(percentEncoded: false))
    }

    func remove() {
        let fm = FileManager.default
        let root = url.path(percentEncoded: false)
        guard fm.fileExists(atPath: root) else { return }
        // Restore permissions so locked fixture folders can be deleted.
        if let enumerator = fm.enumerator(atPath: root) {
            while let relative = enumerator.nextObject() as? String {
                chmod(root + "/" + relative, 0o755)
            }
        }
        chmod(root, 0o755)
        if let enumerator = fm.enumerator(atPath: root) {
            while let relative = enumerator.nextObject() as? String {
                chmod(root + "/" + relative, 0o755)
            }
        }
        try? fm.removeItem(atPath: root)
    }
}
