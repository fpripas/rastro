import Foundation
import Testing
@testable import Rastro

struct JSONDocumentTests {
    private func parseError(_ text: String, limits: JSONDocument.Limits = .standard) -> JSONParseError? {
        do {
            _ = try JSONDocument.parse(text, limits: limits)
            return nil
        } catch {
            return error
        }
    }

    /// Every node in pre-order.
    private func allNodes(_ root: JSONNode) -> [JSONNode] {
        var result: [JSONNode] = []
        var stack = [root]
        while let node = stack.popLast() {
            result.append(node)
            stack.append(contentsOf: (node.children ?? []).reversed())
        }
        return result
    }

    private func slice(_ text: String, _ node: JSONNode) -> String? {
        Range(node.sourceRange, in: text).map { String(text[$0]) }
    }

    @Test func membersKeepFileOrderAndDuplicates() throws {
        let root = try JSONDocument.parse(#"{"z": 1, "a": 2, "m": 3, "a": 4}"#)
        #expect(root.kind == .object)
        #expect(root.children?.map(\.key) == ["z", "a", "m", "a"])
        #expect(root.children?.map(\.value) == ["1", "2", "3", "4"])
        #expect(root.children?.allSatisfy { $0.index == nil } == true)
    }

    @Test func allValueKinds() throws {
        let root = try JSONDocument.parse(#"{"s": "text", "n": -12.5e+3, "t": true, "f": false, "z": null, "o": {}, "a": [1, "x"]}"#)
        let children = try #require(root.children)
        #expect(children.map(\.kind) == [.string, .number, .bool, .bool, .null, .object, .array])
        #expect(children.map(\.value) == ["text", "-12.5e+3", "true", "false", "null", "", ""])
        #expect(children.prefix(5).allSatisfy { $0.children == nil })
        #expect(children[5].children?.isEmpty == true)
        let array = try #require(children[6].children)
        #expect(array.map(\.index) == [0, 1])
        #expect(array.map(\.key) == [nil, nil])
        #expect(array.map(\.kind) == [.number, .string])
        #expect(root.key == nil && root.index == nil)
    }

    @Test(arguments: ["0", "-0", "1.50", "1E10", "2e-3", "123456789012345678901234567890", "-0.0e+00"])
    func numbersKeepTheirText(_ text: String) throws {
        let root = try JSONDocument.parse(text)
        #expect(root.kind == .number)
        #expect(root.value == text)
    }

    @Test(arguments: ["01", "1.", ".5", "-", "+1", "1e", "1e+", "NaN", "Infinity", "-Infinity", "0x10"])
    func invalidNumbersAreRejected(_ text: String) {
        #expect(parseError(text) != nil)
    }

    @Test(arguments: ["42", "\"s\"", "null", " true ", "\n[]\n"])
    func anyTopLevelValue(_ text: String) throws {
        let root = try JSONDocument.parse(text)
        #expect(root.key == nil)
        #expect(root.index == nil)
        #expect(root.id == 0)
    }

    @Test func simpleEscapes() throws {
        let root = try JSONDocument.parse(#""a\"b\\c\/d\b\f\n\r\t""#)
        #expect(root.value == "a\"b\\c/d\u{08}\u{0C}\n\r\t")
    }

    @Test func unicodeEscapesAndSurrogatePairs() throws {
        #expect(try JSONDocument.parse(#""\u00e9\u4E2D""#).value == "é中")
        #expect(try JSONDocument.parse(#""\ud83d\ude00!""#).value == "😀!")
        #expect(try JSONDocument.parse(#""\u0000""#).value == "\u{0}")
        // Lone surrogates are valid syntax but not text.
        #expect(try JSONDocument.parse(#""\ud83dx""#).value == "\u{FFFD}x")
        #expect(try JSONDocument.parse(#""\ude00""#).value == "\u{FFFD}")
        #expect(try JSONDocument.parse(#""\ud83d\u0041""#).value == "\u{FFFD}A")
        // Unescaped non-ASCII text passes through.
        #expect(try JSONDocument.parse(#""héllo 世界 👨‍👩‍👧""#).value == "héllo 世界 👨‍👩‍👧")
    }

    @Test(arguments: [#"["\x"]"#, #"["\u12"]"#, #"["\u12G4"]"#, #"["\'"]"#, #"["\U0041"]"#])
    func invalidEscapesPointAtTheBackslash(_ text: String) throws {
        let error = try #require(parseError(text))
        #expect(error.line == 1)
        #expect(error.column == 3)
        #expect(error.message.lowercased().contains("escape"))
    }

    @Test func controlCharactersMustBeEscaped() throws {
        let error = try #require(parseError("[\"a\tb\"]"))
        #expect(error.column == 4)
        #expect(parseError("[\"a\nb\"]") != nil)
    }

    @Test func errorLineAndColumn() throws {
        let error = try #require(parseError("{\n  \"a\": 1,\n  \"b\": tru\n}"))
        #expect(error == JSONParseError(message: String(localized: "Expected a value."), line: 3, column: 8))

        // CRLF counts as one line break, a lone CR as one too.
        let crlf = try #require(parseError("[\r\n1,\r\n?]"))
        #expect((crlf.line, crlf.column) == (3, 1))
        let cr = try #require(parseError("[\r1,\r\r?]"))
        #expect((cr.line, cr.column) == (4, 1))

        // Columns count characters, not bytes or UTF-16 units.
        let emoji = try #require(parseError("[\"😀👨‍👩‍👧\", x]"))
        #expect((emoji.line, emoji.column) == (1, 8))
    }

    @Test func unexpectedEndAndTrailingText() throws {
        let end = try #require(parseError("{\"a\": [1, 2"))
        #expect(end.message == String(localized: "Unexpected end of file."))
        #expect(end.column == 12)
        let trailing = try #require(parseError("[1] [2]"))
        #expect(trailing.message == String(localized: "Unexpected text after the JSON value."))
        #expect(trailing.column == 5)
        let unterminated = try #require(parseError("[1, \"abc"))
        #expect(unterminated.message == String(localized: "Unterminated string."))
        #expect(unterminated.column == 5)
    }

    @Test(arguments: ["", "   \n", "{'a': 1}", "{a: 1}", "[1 2]", "{\"a\" 1}", "{\"a\": 1 \"b\": 2}", "[1,,2]", "[,1]", "{,}",
                      "[1,\u{0C}2]", "tru", "nul", "[true false]", "{\"a\":}", "[1]]", "\u{FEFF}"])
    func malformedInputIsRejected(_ text: String) {
        #expect(parseError(text) != nil)
    }

    @Test(arguments: ["[1, 2,]", "{\"a\": 1,}", "[[1,],2]", "{\"a\": [1, 2 , \n ] }"])
    func trailingCommasAreRejected(_ text: String) throws {
        let error = try #require(parseError(text))
        #expect(error.message == String(localized: "Trailing commas aren’t allowed in JSON."))
    }

    @Test(arguments: ["// note\n{}", "{/* note */}", "[1, // note\n2]", "{\"a\": 1 /* note */}"])
    func commentsAreRejected(_ text: String) throws {
        let error = try #require(parseError(text))
        #expect(error.message == String(localized: "Comments aren’t allowed in JSON."))
    }

    @Test func hostileNestingIsRejectedWithoutRecursion() throws {
        let error = try #require(parseError(String(repeating: "[", count: 100_000)))
        #expect(error.message.contains("256"))
        #expect((error.line, error.column) == (1, 257))
        let objects = String(repeating: "{\"a\":", count: 100_000)
        #expect(parseError(objects) != nil)
    }

    @Test func nestingUpToTheLimitIsAllowed() throws {
        let deep = String(repeating: "[", count: 256) + String(repeating: "]", count: 256)
        var node = try JSONDocument.parse(deep)
        var depth = 1
        while let child = node.children?.first {
            node = child
            depth += 1
        }
        #expect(depth == 256)
        #expect(parseError("[" + deep + "]") != nil)
        #expect(parseError("[[[1]]]", limits: .init(maximumDepth: 2)) != nil)
    }

    @Test func nodeLimit() throws {
        // The array and its four numbers are five values.
        #expect(try JSONDocument.parse("[1, 2, 3, 4]", limits: .init(maximumNodes: 5)).children?.count == 4)
        let error = try #require(parseError("[1, 2, 3, 4]", limits: .init(maximumNodes: 4)))
        #expect(error.message.contains("Too large"))
    }

    @Test func idsAreUniqueAndStable() throws {
        let text = #"{"a": [1, {"b": null}], "c": "d"}"#
        let first = allNodes(try JSONDocument.parse(text)).map(\.id)
        let second = allNodes(try JSONDocument.parse(text)).map(\.id)
        #expect(first == second)
        #expect(first == Array(0..<first.count), "numbered in the order values start")
    }

    @Test func sourceRangesSliceTheOriginalText() throws {
        let text = "{\"emoji 😀\": \"中文\",\n \"nested\": {\"list\": [1, \"👨‍👩‍👧\", {\"k\": null}], \"t\": true}, \"esc\": \"a\\u00e9\"}"
        let root = try JSONDocument.parse(text)
        #expect(slice(text, root) == text)
        for node in allNodes(root) {
            let source = try #require(slice(text, node))
            let reparsed = try JSONDocument.parse(source)
            #expect(reparsed.kind == node.kind)
            #expect(reparsed.value == node.value)
            #expect(reparsed.children?.count == node.children?.count)
        }
        let nested = try #require(root.children?[1])
        #expect(slice(text, nested) == "{\"list\": [1, \"👨‍👩‍👧\", {\"k\": null}], \"t\": true}")
        let family = try #require(nested.children?[0].children?[1])
        #expect(slice(text, family) == "\"👨‍👩‍👧\"")
        let escaped = try #require(root.children?[2])
        #expect(escaped.value == "aé")
        #expect(slice(text, escaped) == "\"a\\u00e9\"")
    }

    @Test func leadingByteOrderMarkIsSkipped() throws {
        let text = "\u{FEFF}[1, \"é\"]"
        let root = try JSONDocument.parse(text)
        #expect(root.children?.count == 2)
        #expect(root.sourceRange.location == 1, "the BOM is one UTF-16 unit of the parsed text")
        #expect(slice(text, root) == "[1, \"é\"]")
        let error = try #require(parseError("\u{FEFF}[x]"))
        #expect((error.line, error.column) == (1, 2))
    }

    @Test func summaries() throws {
        let root = try JSONDocument.parse(#"{"o": {"a": 1, "b": 2, "c": 3}, "one": {"a": 1}, "e": {}, "a": [1,2,3,4,5,6,7,8,9,10,11,12], "s1": [0], "s": "text", "n": 42, "b": false, "z": null}"#)
        let summaries = try #require(root.children?.map(\.summary))
        #expect(summaries == ["{3 keys}", "{1 key}", "{0 keys}", "[12 items]", "[1 item]", "\"text\"", "42", "false", "null"])
        #expect(root.summary == "{9 keys}")
    }

    @Test func cancellationStopsParsing() async {
        let text = "[" + Array(repeating: "1", count: 20_000).joined(separator: ",") + "]"
        let task = Task.detached { () -> JSONParseError? in
            while !Task.isCancelled { await Task.yield() }
            do throws(JSONParseError) {
                _ = try JSONDocument.parse(text)
                return nil
            } catch {
                return error
            }
        }
        task.cancel()
        #expect(await task.value == .cancelled)
    }
}
