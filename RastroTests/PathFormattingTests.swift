import Foundation
import Testing
@testable import Rastro

struct PathFormattingTests {
    @Test(arguments: [
        ("/", "/"),
        ("/Users/someone/", "/Users/someone"),
        ("/tmp/with space/file name.md", "/tmp/with space/file name.md"),
        ("/tmp/ünïcödé/日本語.txt", "/tmp/ünïcödé/日本語.txt"),
        ("/tmp/a/./b/../c", "/tmp/a/c"),
        ("/tmp/quote's \"and\" $dollar", "/tmp/quote's \"and\" $dollar"),
        ("//tmp//double///slashes/", "/tmp/double/slashes"),
        ("/../..", "/"),
    ])
    func absolutePath(input: String, expected: String) {
        #expect(PathFormatting.absolutePath(of: URL(filePath: input)) == expected)
    }

    @Test func deeplyNestedPath() {
        let components = (1...60).map { "level \($0)" }
        let path = "/" + components.joined(separator: "/")
        #expect(PathFormatting.absolutePath(of: URL(filePath: path, directoryHint: .isDirectory)) == path)
    }

    @Test func abbreviatesOnlyTheHomeFolder() {
        let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
        #expect(PathFormatting.abbreviatedPath(of: URL(filePath: "/Users/someone/Dev"), home: home) == "~/Dev")
        #expect(PathFormatting.abbreviatedPath(of: URL(filePath: "/Users/someone2/Dev"), home: home) == "/Users/someone2/Dev")
        #expect(PathFormatting.abbreviatedPath(of: home, home: home) == "~")
    }

    @Test func descendantUsesComponentsNotStringPrefixes() {
        let root = URL(filePath: "/tmp/project")
        #expect(URL(filePath: "/tmp/project/src/a.swift").isDescendant(of: root))
        #expect(URL(filePath: "/tmp/project").isDescendant(of: root))
        #expect(!URL(filePath: "/tmp/project-old/a.swift").isDescendant(of: root))
        #expect(URL(filePath: "/anything").isDescendant(of: URL(filePath: "/")))
    }

    @Test func keepsPrivatePrefixOfExistingPaths() {
        // /private/tmp exists and /tmp links to it; the path must stay exactly as browsed.
        #expect(PathFormatting.absolutePath(of: URL(filePath: "/private/tmp")) == "/private/tmp")
        #expect(PathFormatting.absolutePath(of: URL(filePath: "/private/var/../tmp")) == "/private/tmp")
    }

    @Test func pathKeyIgnoresTrailingSlash() {
        #expect(URL(filePath: "/a/b/", directoryHint: .isDirectory).pathKey == URL(filePath: "/a/b").pathKey)
    }
}
