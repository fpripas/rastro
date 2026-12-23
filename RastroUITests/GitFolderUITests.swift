import XCTest

/// Pins and a folder's commits, with real clicks, in a throwaway repository. RASTRO_START_PATH also
/// keeps the app's pins in memory, so the user's own are neither shown nor changed.
@MainActor
final class GitFolderUITests: XCTestCase {
    private var dir: TemporaryDirectory!
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        dir = try TemporaryDirectory("GitUITests")
        try dir.file("plain/note.txt", "n\n")
        try dir.file("repo/README.md", "# Repo\n")
        try dir.file("repo/src/main.swift", "// One\nlet value = 1\n")
        try git("init", "-q")
        try commit("First commit")
        try dir.file("repo/src/main.swift", "// One\nlet value = 2\n")
        try commit("Change the value")

        app = XCUIApplication()
        app.launchEnvironment["RASTRO_START_PATH"] = dir.url.path(percentEncoded: false)
        app.launchArguments += ["-showHiddenFiles", "NO", "-ApplePersistenceIgnoreState", "YES"]
    }

    override func tearDown() async throws {
        app?.terminate()
        dir?.remove()
    }

    private func commit(_ message: String) throws {
        try git("add", "-A")
        try git("commit", "-q", "-m", message)
    }

    /// Never `/usr/bin/git`, which can offer to install Apple's developer tools.
    private func git(_ arguments: String...) throws {
        let selected = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")
        let candidates = [selected.map { $0 + "/usr/bin/git" }, "/Library/Developer/CommandLineTools/usr/bin/git",
                          "/Applications/Xcode.app/Contents/Developer/usr/bin/git", "/opt/homebrew/bin/git"].compactMap { $0 }
        guard let path = candidates.first(where: FileManager.default.isExecutableFile) else { throw XCTSkip("Git isn't installed") }
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = ["-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "-c", "maintenance.auto=false"] + arguments
        process.currentDirectoryURL = dir.url.appending(path: "repo")
        process.environment = [
            "HOME": dir.url.path(percentEncoded: false), "GIT_CONFIG_NOSYSTEM": "1", "PATH": "/usr/bin:/bin",
            "GIT_AUTHOR_NAME": "Rastro Tests", "GIT_AUTHOR_EMAIL": "tests@example.invalid",
            "GIT_COMMITTER_NAME": "Rastro Tests", "GIT_COMMITTER_EMAIL": "tests@example.invalid",
        ]
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments): \(message)")
    }

    private var outline: XCUIElement { app.outlines.firstMatch }

    private func row(_ name: String) -> XCUIElement {
        outline.staticTexts.matching(NSPredicate(format: "value == %@ OR label == %@", name, name)).firstMatch
    }

    private func button(_ text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Any element type: the inspector's section titles are headings, not plain text.
    private func text(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR value == %@", text, text)).firstMatch
    }

    func testPinsAndAFoldersCommits() throws {
        app.launch()
        XCTAssertTrue(row("repo").waitForExistence(timeout: 10))

        // Any folder can be pinned; pinning goes to Pinned, with the folder selected.
        row("plain").hover()
        button("Pin “plain”").click()
        XCTAssertTrue(row("repo").waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.windows.firstMatch.title, "Pinned")
        XCTAssertTrue(row("plain").exists)
        app.typeKey(.leftArrow, modifierFlags: .command)
        XCTAssertTrue(row("repo").waitForExistence(timeout: 5))
        row("repo").hover()
        button("Pin “repo”").click()
        XCTAssertTrue(button("Unpin “repo”").waitForExistence(timeout: 5))
        XCTAssertEqual(app.windows.firstMatch.title, "Pinned")

        // The folder's commits, then one commit's files.
        XCTAssertTrue(text("Commits in repo").waitForExistence(timeout: 10))
        let commit = button("Change the value")
        XCTAssertTrue(commit.waitForExistence(timeout: 5))
        let file = button("Modified, src/main.swift")
        XCTAssertFalse(file.exists)
        commit.click()
        XCTAssertTrue(file.waitForExistence(timeout: 5))
        commit.click()
        XCTAssertTrue(file.waitForNonExistence(timeout: 5))
        commit.click()
        XCTAssertTrue(file.waitForExistence(timeout: 5))

        // A file opens its diff and is found in the file list; the commits stay.
        file.click()
        let diff = app.textViews["Changes"]
        XCTAssertTrue(diff.waitForExistence(timeout: 5))
        XCTAssertEqual(diff.value as? String, "// One\nlet value = 1\nlet value = 2")
        XCTAssertTrue(row("main.swift").waitForExistence(timeout: 5))
        XCTAssertTrue(text("Commits in repo").exists)
        XCTAssertTrue(file.exists)

        // File shows the whole file, with the change marked in it.
        app.radioButtons["File"].click()
        let whole = app.textViews["File with changes"]
        XCTAssertTrue(whole.waitForExistence(timeout: 5))
        XCTAssertEqual(whole.value as? String, "// One\nlet value = 1\nlet value = 2")
        app.radioButtons["Changes"].click()
        XCTAssertTrue(diff.waitForExistence(timeout: 5))

        // Clicking the file in the list, already selected there, shows its own details.
        row("main.swift").click()
        XCTAssertTrue(text("Commits in repo").waitForNonExistence(timeout: 5))
        XCTAssertTrue(diff.waitForNonExistence(timeout: 5))
        XCTAssertTrue(text("History").waitForExistence(timeout: 5))

        row("repo").hover()
        button("Unpin “repo”").click()
        XCTAssertTrue(row("repo").waitForNonExistence(timeout: 5))
    }
}
