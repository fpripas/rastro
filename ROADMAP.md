# Rastro — Roadmap

The M4 reading and navigation work shipped in v0.2.0. [Latest GitHub release](https://github.com/fpripas/rastro/releases/latest) · [Release notes](docs/releases)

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

Done, with these items deliberately left for later: syntax highlighting and Reveal in Finder and Open With (now part of M4), Cmd+P quick navigation (listed under Later), and Git (M2). See ARCHITECTURE.md for implementation notes and limits.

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
- Published the free, signed and notarized macOS ZIP and checksum. [GitHub release v0.1.0](https://github.com/fpripas/rastro/releases/tag/v0.1.0)
- Review performance on documented hardware and collect voluntary issue reports (no telemetry).

## M4 — Reading and navigation (v0.2.0)
Fixes from the v0.1 code review:
- A link to a heading in the same Markdown file (`#install`) re-rooted the file list at the file's folder, added a Back step and reset the preview. It now scrolls to the heading.
- An image over the 200-megapixel decoding limit was reported as over the 100 MB file-size limit.
- Large files were briefly held twice in memory while being read (up to about 400 MB for a 200 MB PDF).
- Measured the Git processes each selection starts in a repository. Caching the repository lookup would save about 6 ms of roughly 30 ms and could go stale, so it isn't cached (numbers in ARCHITECTURE.md).

Markdown:
- Use the full width of the middle panel; tables fit the width and wrap between words.
- Pointing-hand cursor on links; a small arrow after web and mail links.
- Local images from Markdown and HTML `<img>` syntax, including SVG. Remote images stay blocked.
- Heading anchors; a breadcrumb trail for links between local files, with back, no repeated crumbs, and a message when a target is missing.
- YAML front matter shown as a key and value table.
- Mermaid diagrams and math, drawn by bundled mermaid and KaTeX in a hidden, offline web view.

Previews and actions:
- Syntax highlighting for source files and Markdown code blocks.
- Structured JSON (outline) and CSV/TSV (table) views with a Source toggle.
- Reveal in Finder and Open With, as explicit actions.
- Locations and Home buttons at the top of the navigation pane, with Collapse All Folders at its end.

Exit: each item works with the mouse, the keyboard and VoiceOver; unit tests cover the parsers, the link policy and the trail; the non-invasive tests still pass; SPEC, ARCHITECTURE and README describe the result; third-party code is listed with its licenses.

Done: everything above. Unit tests cover math extraction, HTML, anchors, rendering, table widths, the link policy, the trail and the model's link handling, the hidden renderer, the highlighter, JSON and CSV parsing and views, and Open With; the non-invasive tests pass. KaTeX and Mermaid are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). See the [v0.2.0 release notes](docs/releases/v0.2.0.md) for the full list of changes.

## M5 — Pinned folders and Git history (v0.3.0)
- Git folders have their own icon. Any folder can be pinned; Pinned joins Locations and Home at the top of the navigation pane.
- The inspector lists a folder's commits and the files each one changed; a file opens its diff and is found in the file list.
- A committed file is shown whole with the commit's changes marked in place.
- Returning to Locations, Home or Pinned restores open folders, selection and scroll position. Back and Forward also restore these details for recently visited folders.

See the [v0.3.0 release notes](docs/releases/v0.3.0.md).

## Later, if justified by user demand
- Richer preview types, and more languages for syntax highlighting.
- Scope-limited fuzzy find, richer local diffs/blame.
- Consider more formats and performance refinements without requiring an index or workspace metadata.

Not on the current roadmap: full Finder replacement, IDE features, write-capable Git client, file editing, cloud sync, AI chat or telemetry. Revisit only with explicit maintainer direction.
