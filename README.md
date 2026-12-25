# Rastro

**Every file has a story.**

A free Mac app for reading files, with each file's Git history beside it. Built for people who work with AI agents.

![Rastro showing additions and deletions from a selected Git commit alongside the file history](docs/screenshots/rastro-git-diff.png)

A fast, native, open-source macOS file explorer with rich previews and Git awareness. No workspaces. No clutter. Just your files.

## Install

Download the free macOS ZIP from [GitHub Releases](https://github.com/fpripas/rastro/releases/latest), unzip it, and move `Rastro.app` to Applications. The download is signed and notarized. It supports macOS 14 or later on Apple silicon and Intel Macs. Each release includes a SHA-256 checksum alongside the ZIP.

## Navigate. Preview. Understand.

Rastro is designed for developers, founders, knowledge-base users and anyone exploring files created by humans or AI coding agents — without opening an IDE.

| Navigate | Preview | Understand |
| --- | --- | --- |
| Browse from your last open folder or macOS Locations with mouse or keyboard; Locations, Home and your pinned folders are always one click away. Git folders have their own icon. | Read formatted Markdown with tables, images, math and Mermaid diagrams, and follow its links between documents. See source with syntax colors, JSON as an outline, CSV as a table, plus images, PDFs and other supported files. | Inspect repository context, the commits of a folder or file and local diffs; copy absolute or Git-relative paths; reveal an item in Finder or open it in another app. |

## Screenshots

![Rastro rendering a Mermaid flowchart with two coastal routes in a Markdown preview](docs/screenshots/v0.2.0/mermaid.png)

![Rastro showing a three-document Markdown breadcrumb trail above the rendered shore checklist](docs/screenshots/v0.2.0/markdown-navigation.png)

![Rastro displaying coastal survey observations as a CSV table with numbered rows and column headers](docs/screenshots/v0.2.0/csv-preview.png)

## What Rastro doesn't do
- **Edit or manage files.** You can't edit, move, rename or delete anything in Rastro. Open the file in another app for that.
- **Change repositories.** No staging, commits, pushes or fetches.
- **Search for files by name.** You can go straight to a path with Cmd+Shift+G.
- **Update itself.** Rastro never checks for new versions. To hear about them, choose **Watch → Custom → Releases** on GitHub.

## Philosophy
- **Filesystem first.** No project setup, imports or workspaces.
- **Fast and native.** Swift, macOS-native UI and immediate feedback.
- **Non-invasive.** Browsing must not modify visited files or repositories or create hidden metadata.
- **Git-aware, not Git-dependent.** Ordinary directories work just as well.
- **Local and private.** No accounts, telemetry, cloud dependency or automatic remote fetches.
- **Read-only by default.** Not an IDE, editor or full Git client.
- **Changes nothing on your Mac.** Rastro never writes Git configuration (yours, the system's or a repository's), system settings or other apps' preferences, and never installs or offers to install tools. Its only writes are its own preferences, in its own app storage, and the clipboard when you copy a path.

## Build and run
Requirements: macOS 14 or later and a recent Xcode. The project uses Xcode 16 folder-synchronized groups; it is developed and tested with Xcode 27.3 on macOS 27.3. The only third-party code is KaTeX and Mermaid, bundled unchanged to draw math and diagrams; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

```bash
xcodebuild -project Rastro.xcodeproj -scheme Rastro -configuration Debug -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Debug/Rastro.app
```

Or open `Rastro.xcodeproj` in Xcode and run the Rastro scheme.

Tests use temporary fixtures only, never your files:

```bash
xcodebuild -project Rastro.xcodeproj -scheme Rastro -derivedDataPath build/DerivedData test -only-testing:RastroTests
xcodebuild -project Rastro.xcodeproj -scheme Rastro -derivedDataPath build/DerivedData test -only-testing:RastroUITests
```

UI tests take over the keyboard and screen for about a minute.

## Markdown
Markdown fills the middle panel at any width, and tables wrap long cells between words. Local images show, SVG included; remote images are never downloaded. Common HTML such as `<img>`, `<br>`, links, emphasis and centered blocks is kept, and scripts are dropped. `$…$`, `$$…$$`, ` ```math ` and ` ```mermaid ` blocks are drawn by bundled copies of KaTeX and Mermaid in a hidden web view that has no network access. A formula or diagram that can't be drawn shows its source and the error. Code blocks are colored by their fence's language. Front matter at the top of a file, such as a skill's `name` and `description` between `---` lines, shows as a small table of keys and values.

Links act only when clicked. Web and mail links have a small arrow after their text and open in your browser or mail app. `#heading` links scroll within the document. A link to another local file opens it in place, opens its folders in the file list and selects it there, and starts a trail of the documents you followed under the file name. The file list stays on the same folder; a document outside it, or hidden, leaves the list without a selection. Following a link to a document already in the trail goes back to it, and Back (in the trail, the toolbar or the Go menu) steps back through it. Selecting something in the file list ends the trail. If a link's file is missing, the header says so.

## Git
Git details are optional. Rastro uses an installed Git 2.31 or later: the one from Xcode or the Command Line Tools, or Homebrew's. It never runs `/usr/bin/git`, which offers to install Apple's developer tools when they are missing. Without Git, browsing and previews work as usual.

Rastro only reads repositories. It runs a short list of read-only Git commands with optional locks, hooks, fsmonitor and repository-configured helpers turned off and network access blocked, so browsing never changes a repository or Git's configuration.

The status bar under the preview and inspector shows the branch (or detached commit) with ahead and behind counts as of your last fetch (Rastro never fetches), and whether the selected file is modified, staged, untracked, ignored or conflicted; for a folder, how many files below it changed. Click the branch for the repository, upstream and remotes, with any credentials in their URLs hidden. It updates when you commit or stage elsewhere. Filter drivers such as Git LFS are switched off while Rastro reads status, so they never run.

For a tracked file, the inspector lists the commits that changed it, newest first, following renames, 50 at a time. Choose a commit to see it in the middle panel: **Changes** shows only what it changed, and **File** the whole file as it was with those changes marked in place, opened at the first one. Markdown, JSON and CSV files can still be shown rendered, as an outline or as a table; choose Local Changes to compare the working copy with the last commit. **Changes** shows only the changed lines and a few around them, with old and new line numbers, and says how many unchanged lines are skipped in between. Press Esc or click Working Copy to go back. Viewing history never checks anything out: committed versions are read straight from Git's object store, and external diff and textconv programs are never run. In a partial clone, versions that aren't on your Mac are reported, never downloaded.

For a folder in a repository, the inspector lists the commits that changed something in it; the repository's own folder lists them all. Click a commit to show or hide the files it changed inside that folder, marked A, M, D or R for added, modified, deleted or renamed. Click a file to see what the commit changed in it, in the middle panel; the file list opens its folders and selects it. The folder's commits stay in the inspector, so you can go from file to file. Click anything in the file list, even the file already selected, to go back to its own details. A file that was since deleted, moved or is hidden still shows its changes, without a selection in the file list.

In VoiceOver, choose **Changed lines** in the rotor to move through additions and removals and hear their line numbers. Rastro skips status and local diffs if it cannot read a complete Git configuration or start the macOS process sandbox that prevents Git from launching helpers. The inspector can still show history and versions of files in the current commit.

### Pinned folders
Point at any folder in the file list and a pin appears at the right of its row; on a pinned folder it always shows. Click it to pin or unpin the folder, or use **Pin Folder** in the File menu or the row's context menu. Pinning a folder takes you to **Pinned** with the folder selected; Back returns to where you were. Locations, Home and **Pinned** each keep their open folders, selection and scroll position while you are elsewhere, until you close the window. **Pinned**, at the top of the left pane and in the Go menu, lists your pinned folders by name. Pins are kept in Rastro's own preferences; nothing is written to the folders.

## Keyboard
Arrow and Return shortcuts apply while the file list has focus.

**File → New Window** opens another browser with its own selection and history. Rastro opens new windows at the last folder you navigated to when it can restore it, and opens Locations otherwise. Choose **View → Collapse All Folders**, or click the collapse icon at the top right of the left pane, to fold its tree within the current folder.

| Shortcut | Action |
| --- | --- |
| Cmd+N | New window |
| Up / Down | Previous / next row |
| Right / Left | Expand / collapse, or select parent |
| Return | Enter folder / focus file preview |
| Cmd+Up | Enclosing folder |
| Cmd+Left / Right | Back / forward |
| Cmd+Shift+G | Go to folder or file |
| Cmd+Shift+H | Home |
| Cmd+Shift+. | Show or hide hidden files |
| Cmd+1 / 2 / 3 | Focus navigation / preview / inspector |
| Cmd+Shift+C | Copy absolute path |
| Cmd+Option+C | Copy Git-relative path |
| Cmd+Option+R | Reveal in Finder |
| Cmd+Plus / Minus / 0 | Zoom in / out / actual size (text, Markdown and diffs share one level; images and PDFs zoom on their own) |
| Cmd+/ | Show or hide the status bar |
| Esc | Back to the working copy from a commit or local changes |

## Project documents
- [Product specification](SPEC.md)
- [Technical architecture](ARCHITECTURE.md)
- [Roadmap](ROADMAP.md)
- [Release notes](docs/releases)
- [Release process](docs/RELEASING.md)
- [Contributor and coding agent guidelines](AGENTS.md)
- [Third-party notices](THIRD_PARTY_NOTICES.md)

## Contributing
Ideas, bug reports and focused contributions are welcome. Read the specification and contributor guidelines before proposing features. The guiding rule: keep Rastro simple, fast and non-invasive.

- [How to contribute](CONTRIBUTING.md)
- [Code of conduct](CODE_OF_CONDUCT.md)
- [Reporting a security vulnerability](SECURITY.md)

## License
[MIT](LICENSE).
