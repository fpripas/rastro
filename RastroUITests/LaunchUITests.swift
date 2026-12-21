import XCTest

@MainActor
final class LaunchUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testLaunchShowsMainWindow() throws {
        let app = XCUIApplication()
        app.launchEnvironment["RASTRO_START_PATH"] = ""
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        app.terminate()
    }

    func testLaunchRestoresRememberedFolder() throws {
        let dir = try TemporaryDirectory("RememberedFolder")
        try dir.file("restored.txt", "Restored")
        let app = XCUIApplication()
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-lastFolderPath", dir.url.path(percentEncoded: false)]
        app.launch()
        defer { app.terminate() }
        let window = app.windows[dir.url.lastPathComponent]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        XCTAssertTrue(window.outlines.firstMatch.descendants(matching: .any)["restored.txt"].waitForExistence(timeout: 5))
    }
}
