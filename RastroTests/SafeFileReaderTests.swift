import Darwin
import Foundation
import Testing
@testable import Rastro

struct SafeFileReaderTests {
    @Test func readsWholeSmallFile() throws {
        let dir = try TemporaryDirectory()
        let url = try dir.file("a.txt", "hello")
        let result = try SafeFileReader.read(url, limit: 1024)
        #expect(result.data == Data("hello".utf8))
        #expect(!result.isTruncated)
    }

    @Test func limitTruncatesAndReportsTotalSize() throws {
        let dir = try TemporaryDirectory()
        let url = try dir.file("big.txt", String(repeating: "x", count: 1000))
        let result = try SafeFileReader.read(url, limit: 100)
        #expect(result.data.count == 100)
        #expect(result.totalSize == 1000)
        #expect(result.isTruncated)
    }

    @Test func refusesFIFOsWithoutBlocking() throws {
        let dir = try TemporaryDirectory()
        let path = dir.url.appending(path: "pipe").path(percentEncoded: false)
        #expect(mkfifo(path, 0o644) == 0)
        #expect(throws: FileReadError.notRegularFile) {
            try SafeFileReader.read(URL(filePath: path), limit: 10)
        }
    }

    @Test func mapsMissingAndPermissionErrors() throws {
        let dir = try TemporaryDirectory()
        try dir.file("locked.txt", "x")
        try dir.setPermissions("locked.txt", 0o000)
        #expect(throws: FileReadError.permissionDenied) {
            try SafeFileReader.read(dir.url.appending(path: "locked.txt"), limit: 10)
        }
        #expect(throws: FileReadError.missing) {
            try SafeFileReader.read(dir.url.appending(path: "nope.txt"), limit: 10)
        }
    }

    @Test func stopsWhenTheTaskIsCancelled() async throws {
        let dir = try TemporaryDirectory()
        let url = try dir.file("big.bin", data: Data(count: 4 * 1024 * 1024))
        let result = await Task.detached { () -> FileReadError? in
            withUnsafeCurrentTask { $0?.cancel() }
            do throws(FileReadError) {
                _ = try SafeFileReader.read(url, limit: .max)
                return nil
            } catch {
                return error
            }
        }.value
        #expect(result == .cancelled)
    }

    @Test func restoresTheThreadMaterializationPolicy() throws {
        let dir = try TemporaryDirectory()
        let url = try dir.file("a.txt", "x")
        let before = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        var during: Int32 = -1
        SafeFileReader.withMaterializationDisabled {
            during = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        }
        _ = try SafeFileReader.read(url, limit: 10)
        #expect(during == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        #expect(getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD) == before)
    }
}
