import Darwin
import Foundation

enum FileReadError: Error, Equatable, Sendable {
    case missing
    case permissionDenied
    /// A cloud placeholder (dataless file). Rastro never downloads it.
    case notDownloaded
    /// A FIFO, socket, device or anything else that is not a plain file.
    case notRegularFile
    case cancelled
    case io(Int32)

    init(errno code: Int32) {
        switch code {
        case ENOENT, ENOTDIR: self = .missing
        case EACCES, EPERM: self = .permissionDenied
        // Returned when the materialization policy below refuses to fetch a dataless file.
        case EDEADLK: self = .notDownloaded
        default: self = .io(code)
        }
    }
}

struct FileReadResult: Sendable {
    let data: Data
    let totalSize: Int64
    var isTruncated: Bool { Int64(data.count) < totalSize }
}

/// The only way Rastro reads file contents.
///
/// - Opens read-only, non-blocking, and refuses anything that is not a regular file, so a FIFO
///   or device can never hang a preview.
/// - Reads at most `limit` bytes in chunks and stops when the calling task is cancelled.
/// - Disables materialization of dataless (cloud placeholder) files for the reading thread, so
///   previewing never triggers a download.
enum SafeFileReader {
    static let chunkSize = 256 * 1024

    static func read(_ url: URL, limit: Int) throws(FileReadError) -> FileReadResult {
        try withMaterializationDisabled { () throws(FileReadError) -> FileReadResult in
            let fd = open(url.path(percentEncoded: false), O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw FileReadError(errno: errno) }
            defer { close(fd) }

            var info = stat()
            guard fstat(fd, &info) == 0 else { throw FileReadError(errno: errno) }
            guard info.st_mode & S_IFMT == S_IFREG else { throw .notRegularFile }
            if info.st_flags & UInt32(SF_DATALESS) != 0 { throw .notDownloaded }

            let total = Int64(info.st_size)
            let target = Int(min(Int64(max(limit, 0)), total))
            // Read straight into the result, so a large file is held in memory once, not twice.
            var data = Data(count: target)
            var offset = 0
            while offset < target {
                if Task.isCancelled { throw .cancelled }
                let wanted = min(chunkSize, target - offset)
                let count = data.withUnsafeMutableBytes { raw in
                    Darwin.read(fd, raw.baseAddress! + offset, wanted)
                }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw FileReadError(errno: errno)
                }
                if count == 0 { break } // The file shrank while reading.
                offset += count
            }
            if offset < data.count { data.count = offset }
            return FileReadResult(data: data, totalSize: max(total, Int64(offset)))
        }
    }

    /// Runs `body` with dataless-file materialization turned off for the current thread only.
    static func withMaterializationDisabled<T, E: Error>(_ body: () throws(E) -> T) throws(E) -> T {
        let previous = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer {
            if previous >= 0 {
                setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, previous)
            }
        }
        return try body()
    }
}
