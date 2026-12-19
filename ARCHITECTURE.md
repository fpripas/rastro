# Rastro — Architecture

Status: proposed design; no implementation exists yet.

## Platform
Native Swift, SwiftUI for window composition and AppKit where necessary for performant outline views, keyboard handling, PDF/images and native integrations. Start with macOS 14+ as a provisional target; validate SDK/dependency compatibility before committing to the minimum version. Use an Xcode project with unit and UI test targets; avoid Electron and heavyweight dependencies. Prefer Apple frameworks and small maintained MIT-compatible dependencies.

## Components
- App/UI: three-pane composition, focused selection, toolbar, menus, accessibility and command routing.
- Navigation: LocationsProvider, DirectoryReader, path/history state, lazy tree, incremental updates; no disk crawl.
- Preview: PreviewRouter chooses Markdown, text, image, PDF or fallback based on UTType and bounded content inspection.
- Inspector: file metadata, path actions and Git context/history.
- Git: RepositoryResolver, GitRunner, StatusService, HistoryService and historical-content reader. No UI calls directly into Git.
- Observation: watch the selected file/current expanded directories as needed; coalesce changes. Use appropriate filesystem event APIs and reload after rename/deletion or external repository changes.
- Preferences: app-owned UserDefaults for window layout and optional last location; no per-directory persisted state or mandatory cache.

Suggested source layout: Rastro/App, Rastro/Navigation, Rastro/Preview, Rastro/Inspector, Rastro/Git, Rastro/Infrastructure, RastroTests and RastroUITests. Names are illustrative, not a mandate for premature abstraction.

## Data flow
Selection -> update a generation token -> start asynchronous bounded metadata/preview and Git lookup independently -> publish only results matching current selection. Keep UI updates on the main actor, blocking I/O off it. Cancel previous tasks and terminate unnecessary subprocesses. Handle timeout, process output limits and malformed results. Cache only small recent results in memory, invalidate on filesystem changes and bound by count/bytes.

Represent selections as file URLs; do not use string prefix checks for path ancestry. Distinguish logical displayed paths from resolved filesystem identity; detect symlink loops; operation errors are data, not crashes. Handle Unicode, spaces, non-UTF-8 Git path output where practicable, and case sensitivity. Don't traverse packages or remote network volumes automatically.

## Git strategy
Begin with the installed local Git executable if available; use a clearly configured absolute executable path, no shell interpolation. Detect the nearest working tree with Git's root discovery (including gitfile/worktrees). No Git installed/untrusted repository/unsupported case means ordinary file browsing remains usable.

Candidate read-only command families: rev-parse, symbolic-ref, ls-files, log, show and diff; status only when side effects are adequately controlled. Pass paths as separate arguments and use -- path separators; use NUL-delimited machine formats for path/status parsing and bounded output with explicit pagination. Avoid parsing localized human output. Handle unborn branches, detached HEAD, nested repositories, submodules, worktrees and renames.

Safety requirements:
- No write-capable commands, checkout, fetch, hooks, filters, arbitrary repository-configured programs, external diff/textconv helpers, credential prompts or network access.
- Disable optional locks/index refresh (for example GIT_OPTIONAL_LOCKS=0), fsmonitor hooks, external diff/textconv; guard against lazy fetching from partial clones and untrusted config. Do not bypass safe.directory protections. Audit each actual command and arguments against a local allowlist. If side effects or helper execution cannot be ruled out, degrade to safe committed-object/history operations or hide that status/detail rather than execute it.
- Sanitize inherited environment as needed, set terminal prompts off, redact credentials in remote URLs, never launch an interactive shell. Treat file names, commit messages, config and preview contents as untrusted.
- Validate these safeguards using adversarial repositories with hook/helper configuration, partial clones and filesystem snapshots. The CLI is a proposed implementation path, not proof of safety; consider a vetted read-only library if the command strategy cannot meet the promise.

## Preview safety
Render Markdown with a small maintained parser after evaluating GFM coverage; consider a native renderer or carefully restricted web view. No arbitrary HTML/JS execution, external assets, navigation or remote fonts. Resolve local images relative to the document; respect permissions and resource limits. Never execute source, open active content in an external app automatically or invoke repository tools. Use native image/PDF rendering where feasible and system Quick Look for suitable formats only after testing non-invasive behavior. For unsupported or oversized input, show metadata and explicit fallback. Limit decoding pixels, document size, process memory/output and history page size; tune using benchmarks rather than hard-code unjustified limits.

## Testing
Use temporary fixtures and no user's data. Unit tests for sorting, path handling, relative paths, cancellation, parsers and Git state. Integration tests for root/status/history, changes while selected, permissions and special files; assert contents, index and config unchanged, no new visited-directory entries, no unintended helper/network execution. UI tests for keyboard navigation, focus, panel resizing and no stale previews.

Measure cold/warm launch, directory listing latency, selection-to-preview latency, memory and idle CPU on a documented Mac and realistic fixtures (small/large folders and repos). Set initial indicative targets after baselining; never present unmeasured targets as benchmarks.

## Distribution
Develop and test in Xcode on macOS. Plan signed/notarized universal releases, then Homebrew cask and an optional CLI launcher that opens an existing path. Decide sandboxing/distribution model after testing macOS file access and Git process constraints; respect TCC and user permissions regardless. No automatic installs or privilege escalation. No network access for browsing; future update checks must be explicit and separately considered.
