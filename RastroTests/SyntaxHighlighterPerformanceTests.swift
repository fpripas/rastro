import XCTest
@testable import Rastro

/// Baselines, not promises. Run in Release on documented hardware before quoting numbers.
final class SyntaxHighlighterPerformanceTests: XCTestCase {
    /// About 1 MB of varied Swift: declarations, attributes, interpolation, comments, numbers.
    static func swiftSource(bytes: Int) -> String {
        let snippet = #"""
            import Foundation

            /// Loads previews off the main thread and cancels stale work.
            @MainActor final class PreviewController<Item: Sendable>: NSObject, Identifiable {
                private(set) var items: [Item] = []
                let id = UUID()
                static let limit = 2 * 1024 * 1024 // bytes
                #if DEBUG
                var debugName: String { "Controller \(id.uuidString.prefix(8)) with \(items.count) items" }
                #endif

                func load(_ url: URL, retries: Int = 3) async throws -> Data? {
                    guard !Task.isCancelled else { return nil }
                    for attempt in 0..<retries where attempt < 0x10 {
                        let delay = Double(attempt) * 1.5e-3 /* back off */
                        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        if let data = try? Data(contentsOf: url), !data.isEmpty {
                            return data
                        }
                    }
                    let message = #"Could not load "\(url.lastPathComponent)""#
                    print(message, "after", retries, "tries")
                    return nil
                }
            }

            """#
        return String(repeating: snippet, count: max(1, bytes / snippet.utf8.count))
    }

    func testHighlightingOneMegabyteOfSwift() {
        let source = Self.swiftSource(bytes: 1024 * 1024)
        XCTAssertGreaterThan(source.utf8.count, 1_000_000)
        measure(metrics: [XCTClockMetric()]) {
            XCTAssertGreaterThan(SyntaxHighlighter.tokens(in: source, language: .swift).count, 50_000)
        }
    }

    func testHighlightingTwoMegabytesOfJSON() {
        let record = #"{"id": 12345, "name": "Example \"quoted\" name", "tags": ["a", "b", "c"], "score": -1.25e3, "active": true, "parent": null},"#
        let source = "[\n" + String(repeating: record + "\n", count: 2 * 1024 * 1024 / (record.utf8.count + 1) - 1) + "{}]"
        XCTAssertLessThanOrEqual(source.utf16.count, SyntaxHighlighter.maximumLength)
        measure(metrics: [XCTClockMetric()]) {
            XCTAssertGreaterThan(SyntaxHighlighter.tokens(in: source, language: .json).count, 100_000)
        }
    }
}
