# Rastro — Roadmap

M0 and M1 are implemented and M2 is in progress; nothing is released yet. Favor a trustworthy small release over breadth.

## M0 — Foundation (done)
- Establish product spec, architecture, contributor instructions and licensing.
- Create native Xcode project and test targets; settle supported macOS versions.
- Define selection/navigation state, application window and basic fixtures.
- Establish baseline performance instrumentation and non-invasive test harness.

Done: Xcode project with app, unit and UI test targets; macOS 14+; selection, scope and history state; fixture factory; filesystem snapshot harness; signpost intervals and performance tests.

## M1 — Navigation and preview (done)
- Locations, lazy filesystem tree, keyboard and mouse navigation, path shortcuts and back/forward/parent.
- Hidden-file toggle, permissions and special-file handling, three resizable panels.
- Markdown rendered/source, native text, image and PDF preview, supported file fallback.
- Asynchronous selection updates, file observation and bounded resource use.
- Ordinary file metadata and copy absolute path.
Exit: usable fast read-only explorer even without Git.

Done, with these items deliberately left for later: syntax highlighting and Cmd+P quick navigation (listed under Later), Reveal in Finder and Open With (inspector actions not required by M1), and Git (M2). See ARCHITECTURE.md for implementation notes and limits.

## M2 — Git context (v0.1 MVP)
- Detect repository roots, nested repositories, worktrees and detached HEAD.
- Distinguish tracked/untracked/ignored state and safe local status; gracefully omit unsafe operations.
- Show repository information, file-specific history, historical revision and local diff without mutating Git.
- Copy Git-relative paths.
- Verify non-invasive and offline behavior, malformed inputs, accessibility, responsiveness and cancellation.
Exit: every MVP acceptance criterion in SPEC.md passes or the documented limitation is explicitly accepted.

Progress: repository detection (including nested repositories, linked worktrees and submodules), root markers in the file list, Copy Git-relative Path, branch/upstream/remote details, tracked, untracked, ignored and changed status, and per-file history with committed versions, commit diffs and local diffs are done.

## M3 — First public release
- macOS packaging and compatibility validation, release notes, screenshots and install instructions.
- Signing/notarization where available; publish GitHub release with clearly stated support and known limitations.
- Review performance on documented hardware and collect voluntary issue reports (no telemetry).
- Homebrew cask and optional rastro CLI launcher.

## Later, if justified by user demand
- Better syntax highlighting, Mermaid, math, structured JSON and CSV, richer preview types.
- Scope-limited fuzzy find, richer local diffs/blame, optional pinning of locations.
- Consider more formats and performance refinements without requiring an index or workspace metadata.

Not on the current roadmap: full Finder replacement, IDE features, write-capable Git client, file editing, cloud sync, AI chat or telemetry. Revisit only with explicit maintainer direction.
