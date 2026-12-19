# Rastro

**Every file has a story.**

A fast, native, open-source macOS file explorer with rich previews and Git awareness. No workspaces. No clutter. Just your files.

> **Status:** milestones M0 and M1 are implemented. Rastro builds from source as a fast, read-only explorer with previews. Git awareness (M2) is not built yet, and there is no packaged release.

## Navigate. Preview. Understand.

Rastro is designed for developers, founders, knowledge-base users and anyone exploring files created by humans or AI coding agents — without opening an IDE.

| Navigate | Preview | Understand |
| --- | --- | --- |
| Start from macOS Locations and browse the filesystem with mouse or keyboard. Git roots are visually distinct. | Read formatted Markdown, source, images, PDFs and other supported files on selection. | Inspect repository context, per-file Git history and local diffs; copy absolute or Git-relative paths. |

## Philosophy
- **Filesystem first.** No project setup, imports or workspaces.
- **Fast and native.** Swift, macOS-native UI and immediate feedback.
- **Non-invasive.** Browsing must not modify visited files or repositories or create hidden metadata.
- **Git-aware, not Git-dependent.** Ordinary directories work just as well.
- **Local and private.** No accounts, telemetry, cloud dependency or automatic remote fetches.
- **Read-only by default.** Not an IDE, editor or full Git client.

## Build and run
Requirements: macOS 14 or later and a recent Xcode. The project uses Xcode 16 folder-synchronized groups; it is developed and tested with Xcode 27.3 on macOS 27.3. There are no third-party dependencies.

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

## Keyboard
Arrow and Return shortcuts apply while the file list has focus.

| Shortcut | Action |
| --- | --- |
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

## Project documents
- [Product specification](SPEC.md)
- [Technical architecture](ARCHITECTURE.md)
- [Roadmap](ROADMAP.md)
- [Contributor and coding agent guidelines](AGENTS.md)

## Contributing
Ideas, bug reports and focused contributions are welcome. Read the specification and contributor guidelines before proposing features. The guiding rule: keep Rastro simple, fast and non-invasive.

- [How to contribute](CONTRIBUTING.md)
- [Code of conduct](CODE_OF_CONDUCT.md)
- [Reporting a security vulnerability](SECURITY.md)

## License
[MIT](LICENSE).
