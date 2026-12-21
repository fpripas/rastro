import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers
import XCTest

/// Drives the real app against a generated fixture folder (never user data).
@MainActor
final class NavigationUITests: XCTestCase {
    private var dir: TemporaryDirectory!
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        dir = try TemporaryDirectory("UITests")
        try FixtureFactory.populate(dir)
        app = XCUIApplication()
        app.launchEnvironment["RASTRO_START_PATH"] = dir.url.path(percentEncoded: false)
        app.launchArguments += ["-showHiddenFiles", "NO", "-ApplePersistenceIgnoreState", "YES"]
    }

    override func tearDown() async throws {
        app?.terminate()
        dir?.remove()
    }

    private var outline: XCUIElement { app.outlines.firstMatch }

    private func item(_ name: String) -> XCUIElement {
        outline.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR value == %@", name, name)).firstMatch
    }

    private func text(_ value: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", value, value)).firstMatch
    }

    /// The window title is the current folder's name, with no path subtitle.
    private func assertFolder(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(app.windows.firstMatch.title, name, file: file, line: line)
    }

    private func attachScreenshot(_ name: String) async {
        // Diagnostics must not interrupt the assertions if screen capture is unavailable.
        guard CGPreflightScreenCaptureAccess() else {
            XCTContext.runActivity(named: "\(name): screen capture permission unavailable") { _ in }
            return
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let window = content.windows.first(where: {
                $0.owningApplication?.bundleIdentifier == "io.github.fpripas.Rastro" &&
                    $0.title == dir.url.lastPathComponent
            }) else {
                XCTContext.runActivity(named: "\(name): fixture window unavailable for capture") { _ in }
                return
            }
            // Capture the fixture window independently of its position and display.
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            guard let width = Int(exactly: (filter.contentRect.width * scale).rounded(.up)),
                  let height = Int(exactly: (filter.contentRect.height * scale).rounded(.up)),
                  width > 0, height > 0 else {
                XCTContext.runActivity(named: "\(name): invalid fixture window size for capture") { _ in }
                return
            }
            let config = SCStreamConfiguration()
            config.width = width
            config.height = height
            config.ignoreShadowsSingleWindow = true
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                XCTContext.runActivity(named: "\(name): could not encode screenshot") { _ in }
                return
            }
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: UTType.png.identifier)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        } catch {
            XCTContext.runActivity(named: "\(name): screenshot unavailable (\(error.localizedDescription))") { _ in }
        }
    }

    /// Types text into `element`. Under the U.S. International – PC layout XCUITest's `typeText`
    /// silently drops a lowercase "c" (and "~"), while `typeKey` delivers it, so "c" goes by key.
    private func enter(_ text: String, into element: XCUIElement) {
        var pending = ""
        func flush() {
            if !pending.isEmpty { element.typeText(pending) }
            pending = ""
        }
        for character in text {
            if character == "c" {
                flush()
                element.typeKey("c", modifierFlags: [])
            } else {
                pending.append(character)
            }
        }
        flush()
    }

    /// Type-select a row. The pause lets the outline's type-select buffer reset between names.
    private func typeSelect(_ prefix: String) {
        Thread.sleep(forTimeInterval: 1.5)
        enter(prefix, into: app)
    }

    private func launch() {
        app.launch()
        XCTAssertTrue(item("README.md").waitForExistence(timeout: 10), "fixture folder listed")
    }

    func testKeyboardBrowsingAndPreviews() async throws {
        launch()
        XCTAssertFalse(item(".env").exists, "hidden files are off by default")
        await attachScreenshot("01 folder")

        // Type-select, preview on selection, focus stays in navigation.
        typeSelect("notes")
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue((app.textViews.firstMatch.value as? String ?? "").hasPrefix("Line one"))
        await attachScreenshot("02 text")

        typeSelect("README")
        XCTAssertTrue(text("Fixture Title").waitForExistence(timeout: 5), "rendered Markdown heading")
        await attachScreenshot("03 markdown")

        typeSelect("image")
        XCTAssertTrue(text("320 × 200 px").waitForExistence(timeout: 5))
        await attachScreenshot("04 image")

        typeSelect("document")
        XCTAssertTrue(text("Page 1 of 3").waitForExistence(timeout: 5))
        await attachScreenshot("05 pdf")

        typeSelect("blob")
        XCTAssertTrue(text("Binary File").waitForExistence(timeout: 5))

        typeSelect("unreadable")
        XCTAssertTrue(text("No Permission").waitForExistence(timeout: 5))
    }

    func testFolderNavigationShortcuts() throws {
        launch()
        let fixtureName = dir.url.lastPathComponent

        // → expands, ← collapses.
        typeSelect("docs")
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(item("guide.md").waitForExistence(timeout: 5))
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(item("guide.md").waitForNonExistence(timeout: 5))

        // Return enters the folder; ⌘← back, ⌘→ forward, ⌘↑ parent.
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(item("guide.md").waitForExistence(timeout: 5))
        XCTAssertFalse(item("README.md").exists)
        assertFolder("docs")

        app.typeKey(.leftArrow, modifierFlags: .command)
        XCTAssertTrue(item("README.md").waitForExistence(timeout: 5))
        assertFolder(fixtureName)

        app.typeKey(.rightArrow, modifierFlags: .command)
        XCTAssertTrue(item("guide.md").waitForExistence(timeout: 5))

        app.typeKey(.upArrow, modifierFlags: .command)
        XCTAssertTrue(item("README.md").waitForExistence(timeout: 5))
        assertFolder(fixtureName)

        // ⇧⌘. shows hidden files.
        app.typeKey(".", modifierFlags: [.command, .shift])
        XCTAssertTrue(item(".env").waitForExistence(timeout: 5))
        app.typeKey(".", modifierFlags: [.command, .shift])
        XCTAssertTrue(item(".env").waitForNonExistence(timeout: 5))
    }

    func testGoToFolderSelectsAFile() throws {
        launch()
        app.typeKey("g", modifierFlags: [.command, .shift])
        let field = app.sheets.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        enter("src/main.swift\r", into: field)
        XCTAssertTrue(item("main.swift").waitForExistence(timeout: 5))
        assertFolder("src")
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue((app.textViews.firstMatch.value as? String ?? "").contains("print(\"hello\")"))
    }

    func testNewWindowHasIndependentNavigationAndReceivesCommands() throws {
        launch()
        let initialTitle = dir.url.lastPathComponent
        app.typeKey("n", modifierFlags: .command)
        let twoWindows = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.app.windows.count == 2 }, object: app)
        wait(for: [twoWindows], timeout: 5)

        app.typeKey("g", modifierFlags: [.command, .shift])
        let field = app.sheets.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        enter("src\r", into: field)
        let sourceWindow = app.windows["src"]
        XCTAssertTrue(sourceWindow.waitForExistence(timeout: 5))
        XCTAssertTrue(app.windows[initialTitle].exists)

        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(sourceWindow.waitForNonExistence(timeout: 5))
        assertFolder(initialTitle)
        XCTAssertTrue(item("README.md").exists)
    }

    func testViewMenuCollapsesAllFolders() throws {
        launch()
        typeSelect("docs")
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(item("guide.md").waitForExistence(timeout: 5))

        app.menuBars.menuBarItems["View"].click()
        app.menuBars.menuItems["Collapse All Folders"].click()
        XCTAssertTrue(item("guide.md").waitForNonExistence(timeout: 5))
        XCTAssertTrue(item("docs").exists)
        assertFolder(dir.url.lastPathComponent)
    }

    /// SPEC.md MVP acceptance: browsing leaves contents, paths and metadata unchanged and creates nothing.
    func testBrowsingTheFixtureChangesNothingOnDisk() throws {
        let before = try FilesystemSnapshot.capture(dir.url)
        launch()
        app.typeKey(".", modifierFlags: [.command, .shift])
        XCTAssertTrue(item(".env").waitForExistence(timeout: 5))
        // Walk every row, expanding folders on the way.
        for _ in 0..<40 {
            app.typeKey(.rightArrow, modifierFlags: [])
            app.typeKey(.downArrow, modifierFlags: [])
        }
        typeSelect("README")
        XCTAssertTrue(text("Fixture Title").waitForExistence(timeout: 5))
        // Leave the app's own hidden-files preference off, as it was.
        app.typeKey(".", modifierFlags: [.command, .shift])
        XCTAssertTrue(item(".env").waitForNonExistence(timeout: 5))
        app.terminate()

        let after = try FilesystemSnapshot.capture(dir.url)
        XCTAssertEqual(after.differences(from: before), [])
        XCTAssertFalse(after.paths.contains { $0.hasSuffix(".DS_Store") || $0.contains(".rastro") })
    }
}
