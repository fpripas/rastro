import Foundation

enum DirectoryReadError: Error, Equatable, Sendable {
    case missing
    case permissionDenied
    case notDirectory
    case cancelled
    case other(String)

    init(_ error: any Error) {
        if let error = error as? DirectoryReadError {
            self = error
            return
        }
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        let posix = nsError.domain == NSPOSIXErrorDomain ? nsError.code : (underlying?.domain == NSPOSIXErrorDomain ? underlying!.code : nil)
        switch (nsError.domain, nsError.code, posix.map(Int32.init)) {
        case (_, _, ENOTDIR?): self = .notDirectory
        case (_, _, EACCES?), (_, _, EPERM?): self = .permissionDenied
        case (_, _, ENOENT?): self = .missing
        case (NSCocoaErrorDomain, NSFileReadNoPermissionError, _): self = .permissionDenied
        case (NSCocoaErrorDomain, NSFileReadNoSuchFileError, _), (NSCocoaErrorDomain, NSFileNoSuchFileError, _): self = .missing
        default: self = .other(nsError.localizedDescription)
        }
    }

    var message: String {
        switch self {
        case .missing: String(localized: "This folder no longer exists.")
        case .permissionDenied: String(localized: "Rastro doesn’t have permission to read this folder.")
        case .notDirectory: String(localized: "This item is not a folder.")
        case .cancelled: String(localized: "Loading was cancelled.")
        case .other(let description): description
        }
    }
}

/// Lists one folder, non-recursively. Blocking: call off the main thread.
enum DirectoryReader {
    private static let keySet = Set(FileItem.resourceKeys)

    /// All entries, hidden ones included (the tree filters them), sorted folders first.
    ///
    /// Child URLs are built under `url` exactly as browsed. Foundation's listing reports children
    /// under the folder's resolved path (for example /private/tmp for /tmp, or a link's target), so
    /// the resolved folder is listed for its fast attribute prefetch and each name is re-rooted.
    static func contents(of url: URL) throws(DirectoryReadError) -> [FileItem] {
        if Task.isCancelled { throw .cancelled }
        let state = Performance.signposter.beginInterval("List Directory")
        defer { Performance.signposter.endInterval("List Directory", state) }

        let physical = url.resolvingSymlinksInPath()
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: physical, includingPropertiesForKeys: FileItem.resourceKeys, options: [])
        } catch {
            throw DirectoryReadError(error)
        }
        var items: [FileItem] = []
        items.reserveCapacity(urls.count)
        for child in urls {
            if Task.isCancelled { throw .cancelled }
            let name = child.lastPathComponent
            if let values = try? child.resourceValues(forKeys: keySet) {
                let hint: URL.DirectoryHint = values.isDirectory == true ? .isDirectory : .notDirectory
                var item = FileItem(url: url.appending(path: name, directoryHint: hint), values: values)
                if item.isExpandable {
                    // One or two stats on the folder as listed; no Git process runs while browsing.
                    item.isGitRepository = GitRootMarker.isRepositoryRoot(folderPath: child.path(percentEncoded: false))
                }
                items.append(item)
            } else {
                // The entry vanished or can't be described; still list it by name.
                items.append(FileItem(url: url.appending(path: name, directoryHint: .notDirectory), name: name, isDirectory: false))
            }
        }
        if Task.isCancelled { throw .cancelled }
        return FileSorting.sorted(items)
    }
}
