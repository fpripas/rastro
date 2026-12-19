import Foundation
import Testing
@testable import Rastro

struct TextDecoderTests {
    @Test func plainUTF8() {
        let decoded = TextDecoder.decode(Data("héllo\n".utf8))
        #expect(decoded == .init(text: "héllo\n", encodingName: "UTF-8"))
    }

    @Test func utf8ByteOrderMarkIsHiddenButReported() {
        let decoded = TextDecoder.decode(Data([0xEF, 0xBB, 0xBF]) + Data("hi".utf8))
        #expect(decoded == .init(text: "hi", encodingName: "UTF-8 (BOM)"))
    }

    @Test func utf16LittleEndian() {
        let decoded = TextDecoder.decode(Data([0xFF, 0xFE, 0x68, 0x00, 0x69, 0x00]))
        #expect(decoded == .init(text: "hi", encodingName: "UTF-16 LE"))
    }

    @Test func legacyEightBitFallsBackToWindowsLatin1() {
        let decoded = TextDecoder.decode(Data([0x63, 0x61, 0x66, 0xE9]))
        #expect(decoded?.text == "café")
        #expect(decoded?.encodingName == "Western (Windows Latin 1)")
    }

    @Test func nulBytesMeanBinary() {
        #expect(TextDecoder.decode(Data([0x41, 0x00, 0x42])) == nil)
        #expect(TextDecoder.looksBinary(Data([0x89, 0x50, 0x4E, 0x47, 0x00])))
        #expect(!TextDecoder.looksBinary(Data("text\twith\ttabs\r\n".utf8)))
    }

    @Test func truncationInsideAMultibyteCharacter() {
        let bytes = Data("aé".utf8) // 61 C3 A9
        #expect(TextDecoder.decode(bytes.prefix(2), isTruncated: true)?.text == "a")
    }

    @Test(arguments: [
        ("", [0]),
        ("one", [0]),
        ("a\nb", [0, 2]),
        ("a\n", [0, 2]),
        ("a\r\nb\rc\n", [0, 3, 5, 7]),
    ])
    func lineStarts(text: String, expected: [Int]) {
        #expect(TextDecoder.lineStarts(of: text) == expected)
    }
}
