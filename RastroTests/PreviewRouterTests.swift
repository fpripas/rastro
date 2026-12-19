import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Rastro

struct PreviewRouterTests {
    private func kind(_ name: String) -> PreviewKind {
        let url = URL(filePath: "/tmp/\(name)")
        let ext = url.pathExtension
        return PreviewRouter.kind(for: url, contentType: ext.isEmpty ? .data : UTType(filenameExtension: ext))
    }

    @Test(arguments: [
        ("README.md", PreviewKind.markdown),
        ("notes.markdown", .markdown),
        ("main.swift", .text),
        ("config.json", .text),
        ("style.css", .text),
        ("notes.txt", .text),
        ("data.csv", .text),
        ("icon.svg", .text),
        ("photo.png", .image),
        ("photo.jpeg", .image),
        ("paper.pdf", .pdf),
        ("archive.zip", .unsupported),
        ("movie.mov", .unsupported),
        ("index.ts", .sniff),
        ("Makefile", .sniff),
        ("Info.plist", .sniff),
    ])
    func routes(name: String, expected: PreviewKind) {
        #expect(kind(name) == expected)
    }

    @Test func unknownTypeIsSniffed() {
        #expect(PreviewRouter.kind(for: URL(filePath: "/tmp/LICENSE"), contentType: nil) == .sniff)
    }
}
