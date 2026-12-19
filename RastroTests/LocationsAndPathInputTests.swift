import Foundation
import Testing
@testable import Rastro

struct LocationsProviderTests {
    @Test func startsWithHomeAndTheStartupVolume() throws {
        let locations = LocationsProvider.discover()
        try #require(locations.count >= 2)
        #expect(locations[0].kind == .home)
        #expect(locations[0].url.pathKey == FileManager.default.homeDirectoryForCurrentUser.pathKey)
        #expect(locations[1].kind == .startupVolume)
        #expect(locations[1].url.pathKey == "/")
        #expect(Set(locations.map(\.id)).count == locations.count)
        #expect(locations.allSatisfy { !$0.name.isEmpty })
    }
}

struct PathInputTests {
    let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
    let base = URL(filePath: "/projects/app", directoryHint: .isDirectory)

    private func resolve(_ input: String) -> String? {
        PathInput.resolve(input, relativeTo: base, home: home).map(PathFormatting.absolutePath)
    }

    @Test func forms() {
        #expect(resolve("") == nil)
        #expect(resolve("   ") == nil)
        #expect(resolve("~") == "/Users/someone")
        #expect(resolve("~/Dev/x") == "/Users/someone/Dev/x")
        #expect(resolve("/tmp/../var/log") == "/var/log")
        #expect(resolve("  /tmp/with space  ") == "/tmp/with space")
        #expect(resolve("src/main.swift") == "/projects/app/src/main.swift")
        #expect(resolve("../other") == "/projects/other")
        #expect(resolve("file:///tmp/a%20b") == "/tmp/a b")
    }
}
