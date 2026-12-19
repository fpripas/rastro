import Foundation

/// Ordinary metadata for the inspector. Never computes folder sizes.
struct FileMetadata: Sendable, Equatable {
    let url: URL
    let name: String
    let kind: String
    let size: Int64?
    let created: Date?
    let modified: Date?
    let isDirectory: Bool
    let isSymbolicLink: Bool
    let linkDestination: String?
    let exists: Bool

    var absolutePath: String { PathFormatting.absolutePath(of: url) }

    /// Blocking: call off the main thread.
    static func load(_ url: URL) -> FileMetadata {
        var logical = url
        logical.removeAllCachedResourceValues()
        let name = url.pathKey == "/" ? "/" : url.lastPathComponent
        guard let linkValues = try? logical.resourceValues(forKeys: [.isSymbolicLinkKey, .creationDateKey, .contentModificationDateKey]) else {
            return FileMetadata(url: url, name: name, kind: String(localized: "Missing item"), size: nil, created: nil, modified: nil,
                                isDirectory: false, isSymbolicLink: false, linkDestination: nil, exists: false)
        }
        let isLink = linkValues.isSymbolicLink ?? false
        let destination = isLink ? try? FileManager.default.destinationOfSymbolicLink(atPath: logical.pathKey) : nil
        let target = isLink ? logical.resolvingSymlinksInPath() : logical
        let values = try? target.resourceValues(forKeys: [
            .localizedTypeDescriptionKey, .isDirectoryKey, .isPackageKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey,
        ])
        let isDirectory = values?.isDirectory ?? false
        let isPackage = values?.isPackage ?? false
        let kind = values?.localizedTypeDescription ?? (isLink ? String(localized: "Symbolic link") : String(localized: "Document"))
        return FileMetadata(
            url: url,
            name: name,
            kind: isLink ? String(localized: "\(kind) (symbolic link)") : kind,
            size: isDirectory || isPackage ? nil : values?.fileSize.map(Int64.init),
            created: values?.creationDate ?? linkValues.creationDate,
            modified: values?.contentModificationDate ?? linkValues.contentModificationDate,
            isDirectory: isDirectory,
            isSymbolicLink: isLink,
            linkDestination: destination,
            exists: true
        )
    }
}
