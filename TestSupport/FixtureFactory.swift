import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Builds a representative folder tree for browsing tests. Everything is generated at runtime
/// inside a temporary directory; nothing here reads or writes user data.
enum FixtureFactory {
    static let markdown = """
    # Fixture Title

    Some **bold**, *italic*, `code`, ~~strike~~ and a [relative link](docs/guide.md).

    - [x] Done task
    - [ ] Open task
      - Nested item

    1. First
    2. Second

    > Quoted text

    ```swift
    let answer = 42
    ```

    | Left | Right |
    |:-----|------:|
    | a    | 1     |

    ---

    ![Local image](docs/pixel.png)
    ![Remote image](https://example.com/remote.png)

    <div>raw html</div>
    """

    /// Creates the standard fixture. Returns the root folder.
    @discardableResult
    static func populate(_ dir: TemporaryDirectory) throws -> URL {
        try dir.file("README.md", markdown)
        try dir.file("notes.txt", "Line one\nLine two\nLine three\n")
        try dir.file("src/main.swift", "import Foundation\nprint(\"hello\")\n")
        try dir.file("src/config.json", "{\"name\": \"fixture\"}\n")
        try dir.file("Makefile", "all:\n\techo build\n")
        try dir.file("docs/guide.md", "# Guide\n\nBack to [readme](../README.md).\n")
        try dir.file("docs/nested/deep/leaf.txt", "leaf\n")
        try dir.file("with space/ünïcödé 日本.txt", "unicode name\n")
        try dir.file(".env", "SECRET=1\n")
        try dir.file(".config/settings.txt", "hidden folder file\n")
        try dir.file("blob", data: Data([0x00, 0x01, 0x02, 0xFF, 0x00, 0x10])) // no extension: sniffed
        try dir.file("latin1.txt", data: Data([0x63, 0x61, 0x66, 0xE9, 0x0A])) // "café\n" in Latin-1
        try dir.file("docs/pixel.png", data: png(width: 8, height: 6))
        try dir.file("image.png", data: png(width: 320, height: 200))
        try dir.file("document.pdf", data: pdf(pages: 3))
        try dir.file("App.app/Contents/Info.plist", "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict/></plist>\n")
        try dir.directory("empty")
        try dir.symlink("link-to-notes.txt", to: "notes.txt")
        try dir.symlink("link-to-docs", to: "docs")
        try dir.symlink("broken-link", to: "does-not-exist")
        try dir.symlink("docs/loop", to: "..")
        try dir.file("locked/secret.txt", "locked\n")
        try dir.setPermissions("locked", 0o000)
        try dir.file("unreadable.txt", "no access\n")
        try dir.setPermissions("unreadable.txt", 0o000)
        let fifo = dir.url.appending(path: "pipe").path(percentEncoded: false)
        guard mkfifo(fifo, 0o644) == 0 else { throw POSIXError(.EIO) }
        return dir.url
    }

    static func png(width: Int, height: Int) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.95, green: 0.7, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        let image = context.makeImage()!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    static func pdf(pages: Int) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let consumer = CGDataConsumer(data: data)!
        let context = CGContext(consumer: consumer, mediaBox: &box, nil)!
        for page in 0..<pages {
            context.beginPDFPage(nil)
            context.setFillColor(gray: CGFloat(page + 1) / CGFloat(pages + 1), alpha: 1)
            context.fill(CGRect(x: 20, y: 20, width: 260, height: 160))
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
