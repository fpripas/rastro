import Foundation
import Testing

/// The non-invasive harness must itself catch the kinds of change Rastro promises never to make.
struct FilesystemSnapshotTests {
    private func makeFixture() throws -> TemporaryDirectory {
        let dir = try TemporaryDirectory()
        try dir.file("README.md", "# Hello\n")
        try dir.file("src/main.swift", "print(1)\n")
        try dir.file(".hidden", "secret")
        try dir.symlink("link", to: "README.md")
        return dir
    }

    @Test func identicalWhenNothingChanges() throws {
        let dir = try makeFixture()
        let before = try FilesystemSnapshot.capture(dir.url)
        _ = try Data(contentsOf: dir.url.appending(path: "README.md")) // reading is not a change
        let after = try FilesystemSnapshot.capture(dir.url)
        #expect(after.differences(from: before).isEmpty)
        #expect(before.paths.contains("src/main.swift"))
        #expect(before.paths.contains(".hidden"))
    }

    @Test func detectsNewHiddenMetadataFile() throws {
        let dir = try makeFixture()
        let before = try FilesystemSnapshot.capture(dir.url)
        try dir.file("src/.DS_Store", "x")
        let diff = try FilesystemSnapshot.capture(dir.url).differences(from: before)
        #expect(diff.contains { $0.hasPrefix("added src/.DS_Store") })
    }

    @Test func detectsContentPermissionAndAttributeChanges() throws {
        let dir = try makeFixture()
        let before = try FilesystemSnapshot.capture(dir.url)
        try dir.file("README.md", "# Changed\n")
        try dir.setPermissions("src/main.swift", 0o600)
        let path = dir.url.appending(path: ".hidden").path(percentEncoded: false)
        #expect(setxattr(path, "com.example.test", "v", 1, 0, 0) == 0)
        let diff = try FilesystemSnapshot.capture(dir.url).differences(from: before)
        #expect(diff.contains { $0.hasPrefix("changed README.md") })
        #expect(diff.contains { $0.hasPrefix("changed src/main.swift") })
        #expect(diff.contains { $0.hasPrefix("changed .hidden") })
    }

    @Test func detectsAtomicReplacement() throws {
        let dir = try makeFixture()
        let before = try FilesystemSnapshot.capture(dir.url)
        // Same bytes, new inode: what an editor's safe-save does.
        try Data("# Hello\n".utf8).write(to: dir.url.appending(path: "README.md"), options: .atomic)
        let diff = try FilesystemSnapshot.capture(dir.url).differences(from: before)
        #expect(diff.contains { $0.hasPrefix("changed README.md") })
    }

    @Test func recordsUnreadableFolders() throws {
        let dir = try makeFixture()
        try dir.directory("locked/inner")
        try dir.setPermissions("locked", 0o000)
        let snapshot = try FilesystemSnapshot.capture(dir.url)
        #expect(snapshot.paths.contains("locked"))
        #expect(!snapshot.paths.contains("locked/inner"))
    }
}
