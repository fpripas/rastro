import Foundation
import os

/// Signposts for the operations whose latency matters most. View them in Instruments
/// (Points of Interest) for subsystem `io.github.fpripas.Rastro`. Names only; no paths are logged.
enum Performance {
    static let signposter = OSSignposter(subsystem: "io.github.fpripas.Rastro", category: .pointsOfInterest)

    static func measure<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let state = signposter.beginInterval(name, id: signposter.makeSignpostID())
        defer { signposter.endInterval(name, state) }
        return try body()
    }
}
