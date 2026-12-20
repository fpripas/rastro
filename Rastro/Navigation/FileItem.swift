import Foundation
import UniformTypeIdentifiers

/// One filesystem entry as listed in the navigation pane.
///
/// `url` is the logical location the user browsed to; symbolic links are not resolved in it.
/// The type flags describe the link target when the entry is a symbolic link.
struct FileItem: Hashable, Sendable, Identifiable {
    let url: URL
    let name: String
    /// True for directories and for symbolic links that point to one.
    let isDirectory: Bool
    let isPackage: Bool
    let isSymbolicLink: Bool
    let isBrokenSymbolicLink: Bool
    let isHidden: Bool
    let contentType: UTType?
    let fileSize: Int?
    let modificationDate: Date?
    /// A folder that is the root of a Git working tree (it holds `.git`). Set by `DirectoryReader`.
    var isGitRepository = false

    var id: String { url.pathKey }

    /// Folders expand in the tree; packages (apps, bundles) stay single items.
    var isExpandable: Bool { isDirectory && !isPackage }

    static let resourceKeys: [URLResourceKey] = [
        .nameKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey,
        .contentTypeKey, .fileSizeKey, .contentModificationDateKey,
    ]

    init(
        url: URL, name: String, isDirectory: Bool, isPackage: Bool = false,
        isSymbolicLink: Bool = false, isBrokenSymbolicLink: Bool = false, isHidden: Bool = false,
        contentType: UTType? = nil, fileSize: Int? = nil, modificationDate: Date? = nil
    ) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isSymbolicLink = isSymbolicLink
        self.isBrokenSymbolicLink = isBrokenSymbolicLink
        self.isHidden = isHidden
        self.contentType = contentType
        self.fileSize = fileSize
        self.modificationDate = modificationDate
    }

    /// Builds an item from prefetched resource values. Blocking: call off the main thread.
    init(url: URL, values: URLResourceValues) {
        let isLink = values.isSymbolicLink ?? false
        var isDirectory = values.isDirectory ?? false
        var isPackage = values.isPackage ?? false
        var contentType = values.contentType
        var isBroken = false
        if isLink {
            // Describe the target without following further than one stat of the resolved path.
            let target = url.resolvingSymlinksInPath()
            if let targetValues = try? target.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .contentTypeKey]),
               target.pathKey != url.pathKey {
                isDirectory = targetValues.isDirectory ?? false
                isPackage = targetValues.isPackage ?? false
                contentType = targetValues.contentType ?? contentType
            } else {
                isBroken = true
                isDirectory = false
                isPackage = false
            }
        }
        self.init(
            url: url,
            name: values.name ?? url.lastPathComponent,
            isDirectory: isDirectory,
            isPackage: isPackage,
            isSymbolicLink: isLink,
            isBrokenSymbolicLink: isBroken,
            isHidden: values.isHidden ?? url.lastPathComponent.hasPrefix("."),
            contentType: contentType,
            fileSize: values.fileSize,
            modificationDate: values.contentModificationDate
        )
    }

    /// Reads the item for a single URL. Blocking: call off the main thread.
    static func load(_ url: URL) throws -> FileItem {
        var url = url
        url.removeAllCachedResourceValues()
        let values = try url.resourceValues(forKeys: Set(resourceKeys))
        return FileItem(url: url, values: values)
    }

    // Identity is the path; metadata changes are compared separately.
    static func == (lhs: FileItem, rhs: FileItem) -> Bool { lhs.url.pathKey == rhs.url.pathKey }
    func hash(into hasher: inout Hasher) { hasher.combine(url.pathKey) }

    /// True when anything shown for the item differs, not just its identity.
    func hasSameMetadata(as other: FileItem) -> Bool {
        name == other.name && isDirectory == other.isDirectory && isPackage == other.isPackage
            && isSymbolicLink == other.isSymbolicLink && isBrokenSymbolicLink == other.isBrokenSymbolicLink
            && isHidden == other.isHidden && contentType == other.contentType
            && fileSize == other.fileSize && modificationDate == other.modificationDate
            && isGitRepository == other.isGitRepository
    }
}

enum FileSorting {
    /// Folders first, then Finder-like, locale-aware name order ("file2" before "file10").
    static func areInIncreasingOrder(_ a: FileItem, _ b: FileItem) -> Bool {
        if a.isExpandable != b.isExpandable { return a.isExpandable }
        switch a.name.localizedStandardCompare(b.name) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: return a.name < b.name
        }
    }

    static func sorted(_ items: [FileItem]) -> [FileItem] {
        items.sorted(by: areInIncreasingOrder)
    }
}
