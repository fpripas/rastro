# Rastro — Roadmap

M0, M1 and M2 are implemented; nothing is released yet. M3 is next. Favor a trustworthy small release over breadth.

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

## M2 — Git context (v0.1 MVP, done)
- Detect repository roots, nested repositories, worktrees and detached HEAD.
- Distinguish tracked/untracked/ignored state and safe local status; gracefully omit unsafe operations.
- Show repository information, file-specific history, historical revision and local diff without mutating Git.
- Copy Git-relative paths.
- Verify non-invasive and offline behavior, malformed inputs, accessibility, responsiveness and cancellation.
Exit: every MVP acceptance criterion in SPEC.md passes or the documented limitation is explicitly accepted.

Done: repository detection (nested repositories, linked worktrees, submodules, bare repositories and `.git` folders), root markers in the file list, Copy Git-relative Path, branch, detached HEAD, upstream and redacted remotes, tracked/untracked/ignored/changed/conflicted status, per-file history following renames, committed versions, commit diffs and local diffs. See ARCHITECTURE.md for how each part stays read-only.

MVP acceptance, as checked by the unit and integration tests (UI tests run on request):
- Browse normal and Git folders with mouse and keyboard: M1, plus Git sections that never block browsing.
- Rapid selections never show stale results: previews, Git details, history and revisions all carry the selection's generation, and running Git processes are stopped when the selection moves on (`GitHardeningTests`).
- Regular, nested, linked-worktree, detached, untracked and ignored cases: `RepositoryResolverTests`, `GitStatusIntegrationTests`.
- History and local diffs without Git mutations or remote traffic: `GitHistoryTests`, `GitHardeningTests` (a partial clone whose promisor would run a tripwire), `GitNonInvasiveTests` (snapshots of the repository and Git's home before and after browsing, and tripwires for hooks, fsmonitor, filters, pagers, credential helpers, external diff, textconv and gpg).
- Both path forms for spaces, Unicode, deep nesting and odd names (newlines, tabs, leading dashes, quotes).
- All Git work is off the main thread, cancellable, bounded and reported in one quiet line when it fails.

Accepted limitations:
- Deleted files can't be selected, so "deleted" shows only as Staged for removal for files that are still on disk.
- The file list marks repository roots but not per-file status; the spec makes file badges optional.
- In a partial clone, renames aren't followed and versions that aren't on the Mac are reported rather than downloaded.
- History rows are standard buttons: reachable with the pointer, VoiceOver and Full Keyboard Access, without dedicated shortcuts.

## M3 — First public release
- Publish a free, signed and notarized macOS download on GitHub Releases, with release notes, screenshots, installation instructions, supported macOS versions and known limitations.
- Offer Rastro on the Mac App Store as a paid convenience download, targeting a US price of about $1. Confirm the storefront price in App Store Connect.
- Validate the Mac App Store build with App Sandbox enabled. Test read-only access to user-selected folders, reopening those folders, and optional Git context inside the sandbox. Document any differences between the two builds.
- Review performance on documented hardware and collect voluntary issue reports (no telemetry).
- Homebrew cask and optional rastro CLI launcher.

## Later, if justified by user demand
- Better syntax highlighting, Mermaid, math, structured JSON and CSV, richer preview types.
- Scope-limited fuzzy find, richer local diffs/blame, optional pinning of locations.
- Consider more formats and performance refinements without requiring an index or workspace metadata.

Not on the current roadmap: full Finder replacement, IDE features, write-capable Git client, file editing, cloud sync, AI chat or telemetry. Revisit only with explicit maintainer direction.
