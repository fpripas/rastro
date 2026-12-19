import CryptoKit
import Foundation

/// A recursive, link-preserving record of a fixture tree used to prove that browsing changed nothing.
///
/// It records type, size, permissions, flags, inode, modification and status-change times,
/// a content hash for readable files, link targets and extended attributes. Access time is
/// deliberately excluded: reading a file may update it, which is not a modification.
/// Status-change time (ctime) is included, so any metadata write is caught.
struct FilesystemSnapshot: Equatable {
    struct Entry: Equatable, CustomStringConvertible {
        var type: String
        var size: Int64
        var mode: UInt16
        var flags: UInt32
        var inode: UInt64
        var modified: [Int]
        var statusChanged: [Int]
        var contentHash: String?
        var linkTarget: String?
        var extendedAttributes: [String: String]
        var listingError: Int32?

        var description: String {
            "\(type) size=\(size) mode=\(String(mode, radix: 8)) flags=\(flags) inode=\(inode) "
                + "mtime=\(modified) ctime=\(statusChanged) hash=\(contentHash ?? "-") link=\(linkTarget ?? "-") "
                + "xattrs=\(extendedAttributes.keys.sorted()) listingError=\(listingError.map(String.init) ?? "-")"
        }
    }

    private(set) var entries: [String: Entry] = [:]

    var paths: [String] { entries.keys.sorted() }

    static func capture(_ root: URL) throws -> FilesystemSnapshot {
        var snapshot = FilesystemSnapshot()
        try snapshot.visit(root.path(percentEncoded: false).trimmingTrailingSlash(), relative: ".")
        return snapshot
    }

    /// Human-readable differences; empty when the trees are identical.
    func differences(from other: FilesystemSnapshot) -> [String] {
        var result: [String] = []
        for path in Set(entries.keys).union(other.entries.keys).sorted() {
            switch (other.entries[path], entries[path]) {
            case (nil, let now?): result.append("added \(path): \(now)")
            case (let before?, nil): result.append("removed \(path): \(before)")
            case (let before?, let now?) where before != now:
                result.append("changed \(path):\n  before \(before)\n  after  \(now)")
            default: break
            }
        }
        return result
    }

    private mutating func visit(_ path: String, relative: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

        let fileType = info.st_mode & S_IFMT
        var entry = Entry(
            type: Self.typeName(fileType),
            size: info.st_size,
            mode: info.st_mode & 0o7777,
            flags: info.st_flags,
            inode: info.st_ino,
            modified: [Int(info.st_mtimespec.tv_sec), info.st_mtimespec.tv_nsec],
            statusChanged: [Int(info.st_ctimespec.tv_sec), info.st_ctimespec.tv_nsec],
            contentHash: nil,
            linkTarget: nil,
            extendedAttributes: Self.extendedAttributes(path)
        )

        switch fileType {
        case S_IFREG:
            if let data = FileManager.default.contents(atPath: path) {
                entry.contentHash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            } else {
                entry.contentHash = "unreadable"
            }
        case S_IFLNK:
            entry.linkTarget = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
        case S_IFDIR:
            do {
                let children = try FileManager.default.contentsOfDirectory(atPath: path)
                entries[relative] = entry
                for child in children.sorted() {
                    try visit(path + "/" + child, relative: relative == "." ? child : relative + "/" + child)
                }
                return
            } catch let error as CocoaError {
                entry.listingError = Int32(error.code.rawValue)
            }
        default:
            break
        }
        entries[relative] = entry
    }

    private static func typeName(_ type: mode_t) -> String {
        switch type {
        case S_IFREG: "file"
        case S_IFDIR: "directory"
        case S_IFLNK: "symlink"
        case S_IFIFO: "fifo"
        case S_IFSOCK: "socket"
        case S_IFCHR: "char-device"
        case S_IFBLK: "block-device"
        default: "other"
        }
    }

    private static func extendedAttributes(_ path: String) -> [String: String] {
        let length = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard length > 0 else { return [:] }
        var buffer = [CChar](repeating: 0, count: length)
        guard listxattr(path, &buffer, length, XATTR_NOFOLLOW) == length else { return [:] }
        let names = buffer.split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
        var result: [String: String] = [:]
        for name in names {
            let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard size >= 0 else { result[name] = "unreadable"; continue }
            var value = [UInt8](repeating: 0, count: size)
            _ = getxattr(path, name, &value, size, 0, XATTR_NOFOLLOW)
            result[name] = SHA256.hash(data: value).map { String(format: "%02x", $0) }.joined()
        }
        return result
    }
}

private extension String {
    func trimmingTrailingSlash() -> String {
        var s = self
        while s.count > 1, s.hasSuffix("/") { s.removeLast() }
        return s
    }
}
