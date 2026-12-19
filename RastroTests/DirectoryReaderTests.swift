import Foundation
import Testing
@testable import Rastro

struct DirectoryReaderTests {
    @Test func listsEveryEntryFoldersFirstWithTypeFlags() throws {
        let dir = try TemporaryDirectory()
        try FixtureFactory.populate(dir)
        let items = try DirectoryReader.contents(of: dir.url)
        func item(_ name: String) throws -> FileItem { try #require(items.first { $0.name == name }) }

        let firstFile = try #require(items.firstIndex { !$0.isExpandable })
        #expect(items[..<firstFile].allSatisfy { $0.isExpandable })
        #expect(items[firstFile...].allSatisfy { !$0.isExpandable })

        #expect(try item(".env").isHidden)
        #expect(try item(".config").isHidden)
        #expect(try !item("README.md").isHidden)

        let app = try item("App.app")
        #expect(app.isPackage && !app.isExpandable)

        let linkToDocs = try item("link-to-docs")
        #expect(linkToDocs.isSymbolicLink && linkToDocs.isExpandable && !linkToDocs.isBrokenSymbolicLink)
        let linkToNotes = try item("link-to-notes.txt")
        #expect(linkToNotes.isSymbolicLink && !linkToNotes.isDirectory)
        let broken = try item("broken-link")
        #expect(broken.isBrokenSymbolicLink && !broken.isExpandable)

        #expect(try item("pipe").isExpandable == false)
        #expect(try item("with space").isExpandable)
    }

    @Test func reportsPermissionDenied() throws {
        let dir = try TemporaryDirectory()
        try FixtureFactory.populate(dir)
        #expect(throws: DirectoryReadError.permissionDenied) {
            try DirectoryReader.contents(of: dir.url.appending(path: "locked"))
        }
    }

    @Test func reportsMissingAndNotDirectory() throws {
        let dir = try TemporaryDirectory()
        try FixtureFactory.populate(dir)
        #expect(throws: DirectoryReadError.missing) {
            try DirectoryReader.contents(of: dir.url.appending(path: "nope"))
        }
        #expect(throws: DirectoryReadError.notDirectory) {
            try DirectoryReader.contents(of: dir.url.appending(path: "notes.txt"))
        }
    }

    @Test func childrenKeepTheBrowsedPath() throws {
        let dir = try TemporaryDirectory()
        try FixtureFactory.populate(dir)
        let viaLink = dir.url.appending(path: "link-to-docs", directoryHint: .isDirectory)
        let children = try DirectoryReader.contents(of: viaLink)
        let guide = try #require(children.first { $0.name == "guide.md" })
        #expect(guide.url.pathKey == viaLink.pathKey + "/guide.md")

        // /tmp is a symbolic link to /private/tmp; listing must not switch to the resolved form.
        let tmp = URL(filePath: "/tmp", directoryHint: .isDirectory)
        if let first = try DirectoryReader.contents(of: tmp).first {
            #expect(first.url.pathKey.hasPrefix("/tmp/"))
        }
    }

    @Test func emptyFolderListsNothing() throws {
        let dir = try TemporaryDirectory()
        try FixtureFactory.populate(dir)
        #expect(try DirectoryReader.contents(of: dir.url.appending(path: "empty")).isEmpty)
    }
}
