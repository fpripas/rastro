# Rastro — Architecture

Status: M0, M1 and M2 are implemented as described under Implementation notes.

## Platform
Native Swift, SwiftUI for window composition and AppKit where necessary for performant outline views, keyboard handling, PDF/images and native integrations. The minimum is macOS 14; the app has no third-party dependencies. Use an Xcode project with unit and UI test targets; avoid Electron and heavyweight dependencies. Prefer Apple frameworks and small maintained MIT-compatible dependencies.

## Components
- App/UI: three-pane composition, focused selection, toolbar, menus, accessibility and command routing.
- Navigation: LocationsProvider, DirectoryReader, path/history state, lazy tree, incremental updates; no disk crawl.
- Preview: PreviewRouter chooses Markdown, text, image, PDF or fallback based on UTType and bounded content inspection.
- Inspector: path actions and per-file Git history. A status bar under the preview and inspector carries file metadata and Git branch/status, with repository details in a popover.
- Git: RepositoryResolver, GitRunner, StatusService, HistoryService and historical-content reader. No UI calls directly into Git.
- Observation: watch the selected file/current expanded directories as needed; coalesce changes. Use appropriate filesystem event APIs and reload after rename/deletion or external repository changes.
- Preferences: app-owned UserDefaults stores the last folder path and display preferences.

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
- Never change configuration: no `git config` writes at any level, no safe.directory exceptions, no credential helpers, and no tool that could prompt to install Apple's developer tools (`/usr/bin/git`, `xcrun`).
- Validate these safeguards using adversarial repositories with hook/helper configuration, partial clones and filesystem snapshots. The CLI is a proposed implementation path, not proof of safety; consider a vetted read-only library if the command strategy cannot meet the promise.

## Preview safety
Markdown is parsed with Foundation's `AttributedString(markdown:)` and drawn with native SwiftUI views (see Implementation notes); there is no web view. No arbitrary HTML/JS execution, external assets, navigation or remote fonts. Resolve local images relative to the document; respect permissions and resource limits. Never execute source, open active content in an external app automatically or invoke repository tools. Use native image/PDF rendering where feasible and system Quick Look for suitable formats only after testing non-invasive behavior. For unsupported or oversized input, show metadata and explicit fallback. Limit decoding pixels, document size, process memory/output and history page size; tune using benchmarks rather than hard-code unjustified limits.

## Testing
Use temporary fixtures and no user's data. Unit tests for sorting, path handling, relative paths, cancellation, parsers and Git state. Integration tests for root/status/history, changes while selected, permissions and special files; assert contents, index and config unchanged, no new visited-directory entries, no unintended helper/network execution. UI tests for keyboard navigation, focus, panel resizing and no stale previews.

Measure cold/warm launch, directory listing latency, selection-to-preview latency, memory and idle CPU on a documented Mac and realistic fixtures (small/large folders and repos). Set initial indicative targets after baselining; never present unmeasured targets as benchmarks.

## Implementation notes (M0–M1)
**Project.** `Rastro.xcodeproj` uses folder-synchronized groups: files added under `Rastro/`, `RastroTests/`, `RastroUITests/` or `TestSupport/` join their target automatically. `TestSupport/` (fixture factory, temporary directories, filesystem snapshots) is compiled into both test targets. Swift 6 language mode with strict concurrency; UI types are `@MainActor` and blocking I/O runs in detached tasks. Unit tests use Swift Testing; performance tests use XCTest `measure`.

**Windows.** A SwiftUI `WindowGroup` creates a `BrowserModel` per window and exposes it to commands through a focused scene value. Startup checks the remembered folder off the main actor with cloud-file materialization disabled. A missing, unreadable, nonlocal or package path falls back to Locations. Navigation updates the shared preference when it enters a folder, including through Back and Forward.

**Signing and sandbox.** Development builds are ad-hoc signed with the hardened runtime and are not sandboxed, because a file browser must read folders the user did not pick in an open panel. macOS privacy prompts (Desktop, Documents, Downloads, removable and network volumes) still apply, and Rastro never asks for Full Disk Access. The sandbox decision stays with distribution (M3).

**Navigation.** The tree is an AppKit `NSOutlineView` hosted in SwiftUI (`FileTreeController`), for type-select, large folders and exact keyboard behavior. Children load off the main actor only when a folder expands, with a loading row after 250 ms. Updates are diffed so expansion, selection and scroll survive refreshes. Child URLs keep the path as browsed: Foundation reports children under the resolved folder (`/tmp` becomes `/private/tmp`, a symlinked folder becomes its target), so `DirectoryReader` lists the resolved folder and re-roots each name. Paths are normalized lexically; `URL.standardizedFileURL` is avoided because it drops `/private` only when the shortened path exists. Symlinked folders expand; a link that resolves to one of its ancestors is shown as a loop instead of recursing. Packages are leaves. Hidden items use `isHiddenKey` (dot files and the hidden flag).

**Observation.** Each expanded folder and the selected file get a `DispatchSource` vnode watcher opened with `O_EVTONLY`, so it never blocks unmounting. Events are debounced by 150 ms, and watchers are capped at 512 folders. Locations refresh on volume mount, unmount and rename notifications.

Each folder node owns its listing task. Collapsing a subtree, removing a node, changing scope, or starting a replacement load cancels the previous listing. An in-flight Foundation directory read returns before cancellation can stop the per-entry work.

**Reading files.** `SafeFileReader` opens with `O_RDONLY | O_NONBLOCK`, accepts regular files only (a FIFO or device is never read), reads in cancellable 256 KB chunks, and refuses dataless cloud placeholders. Reads run with the thread-scoped `IOPOL_MATERIALIZE_DATALESS_FILES_OFF` policy, so a preview never downloads an iCloud file. Listing an iCloud folder is a metadata read that the file provider may serve from the network, but file contents are not fetched. Reading can update a file's access time where the volume records it; the non-invasive tests therefore compare everything except atime: entries, contents (SHA-256), mode, flags, inode, mtime, ctime, link targets and extended attributes.

**Previews.** `PreviewRouter` picks a renderer from the UTType plus a 64 KB content sniff. A generation token drops results for anything but the current selection. Limits are starting points, to be tuned with measurements.

| Preview | Approach | Limit |
| --- | --- | --- |
| Text and source | TextKit 1 `NSTextView` with a line-number ruler; BOM, UTF-8, then Windows-1252/Latin-1 detection; NUL or control-byte sniff for binary | first 2 MiB shown, truncation labeled |
| Markdown | Foundation parser (CommonMark plus GFM tables and strikethrough; task items detected from their text) drawn as SwiftUI blocks; raw HTML shown as literal code | rendered up to 1 MiB, source beyond |
| Images | ImageIO thumbnail decode, never full-size | 100 MB file, 200 MP source, 4096 px display |
| PDF | PDFKit from in-memory data; locked files explained | 200 MB |

Rendered Markdown, Markdown source, plain text and diffs share one text zoom level in the model (50% to 300%), changed from each header's zoom buttons or View ▸ Zoom In/Out/Actual Size. It lives only in memory. Text views keep their top line in place when the level changes; Markdown scales its text styles from the system sizes, so 100% is exactly the unzoomed look. Images and PDFs keep their own zoom, which the same menu items drive.

Markdown links act only on click: http, https and mailto open in the default app, file links navigate inside Rastro, anything else is ignored. Remote images are never loaded; local images go through `SafeFileReader` with their own caps (25 MB, 2048 px). Quick Look is not used.

**Instrumentation.** `os_signpost` intervals named List Directory, Load Preview and Parse Markdown appear under Points of Interest in Instruments. `PerformanceTests` baselines on an Apple M6 (Mac18,2, 16 GB): listing 5,000 entries takes 0.05 s, loading a 1 MB text preview 0.008 s, and parsing 200 KB of Markdown 0.13 s. These are measurements, not targets.

**Testing hook.** `RASTRO_START_PATH` overrides the remembered folder for launches and new windows. An empty override opens Locations. Windows using the override skip updates to the remembered folder preference.

## Implementation notes (M2)
**Finding Git.** `GitLocator` looks once, on first use, at fixed absolute paths: the active developer directory (read from the `/var/db/xcode_select_link` symlink, no tool runs), the Command Line Tools, Xcode, then Homebrew. It never runs `/usr/bin/git` or `xcrun`, which on a Mac without developer tools open an install dialog. It runs only `git --version` and needs 2.31 or later. Without Git, the inspector says so only for items inside a folder that has a `.git` entry; elsewhere nothing changes.

**Running Git.** `ProcessRunner` starts a program directly (no shell) with an environment built from scratch, stdin from `/dev/null`, a stdout cap, a timeout, and SIGTERM (then SIGKILL) on cancellation; it waits on GCD threads, never the Swift concurrency pool. `GitRunner` adds the rules from `GitSafety`:
- Only allowlisted read-only subcommands run, and options that write files, open editors or pagers, run helpers or touch config are refused before any process starts. Paths follow `--`, and `--literal-pathspecs` stops names like `*.md` from acting as patterns.
- Every command passes `--no-optional-locks` and `-c` overrides that outrank any config file: `core.fsmonitor=false`, `core.untrackedCache=false`, `core.hooksPath=/dev/null`, `core.pager=cat`, an empty `credential.helper`, `log.showSignature=false` and `protocol.allow=never`.
- The environment keeps only HOME, USER, LOGNAME, TMPDIR and XDG_CONFIG_HOME, so a stray `GIT_DIR` or `GIT_CONFIG_*` from the launching process can't redirect Git. It adds `GIT_OPTIONAL_LOCKS=0`, `GIT_TERMINAL_PROMPT=0`, `GIT_NO_LAZY_FETCH=1`, `GIT_ALLOW_PROTOCOL=none` (no transport at all, so nothing can reach the network) and `LC_ALL=C` for stable messages.
- The user's and the system's Git config are read, as Git normally would, but never written. safe.directory protection is respected: a repository owned by another user gets a one-line note instead of details.

**Repositories.** `RepositoryResolver` runs one `git rev-parse` from the item's folder (a folder itself, or a file's or link's parent), so `.git` files, linked worktrees, submodules and nested repositories resolve exactly as Git does. Git reports physical paths; the root is mapped back to the path as browsed when it leads to the same folder (`/tmp` stays `/tmp`). The Git-relative path is the reported prefix plus the item's name, slash-separated, unquoted, NFC-composed as Git records it, and `.` for the root. Items inside `.git` or a bare repository get no Git section.

**Branch, status and remotes.** After rev-parse, the inspector runs two commands from the working tree root:
- `git config --null --get-regexp` reads remote URLs, filter drivers and `extensions.partialClone` in one call. `config` may only run with exactly `--null --get-regexp` and one pattern; anything else is refused. Remote URLs are redacted before they reach the UI: web URLs lose their whole user-info part (tokens are often passed as the user name), other URLs their password, and every URL its query string.
- `git status --porcelain=v2 -z --branch --no-renames --ignore-submodules=all -- <path>` gives the branch headers and the item's state. Files use `--untracked-files=all --ignored=traditional` so a file inside an ignored folder reads as ignored; folders use `--untracked-files=normal --ignored=matching` so a large ignored or untracked folder is reported as one line rather than walked. Output is capped at 4 MB (counts then read "N+") and the command times out after 10 seconds.
- Status can run a repository's clean filter on files whose timestamps changed. Every filter driver named in the config is switched off for that command with `-c filter.<name>.clean= ... .smudge= ... .process= ... .required=false`; `GitRunner` accepts only overrides of that exact form. If a driver name can't be written safely as `-c` (it contains `=` or a control character), status is not run and the inspector says why. Status never fetches: `GIT_NO_LAZY_FETCH` and `protocol.allow=never` cover partial clones, which the inspector labels.
- Ahead and behind compare local refs only, so they are as of the last fetch.
- Status and local diffs each read a fresh, complete configuration before comparing the working tree. Git's clean no-match result represents an empty configuration snapshot. A failed or capped read, or a filter that cannot be disabled, blocks the comparison. The comparison runs through macOS `/usr/bin/sandbox-exec`. The profile allows the selected Git executable, denies forks and other executables, and blocks networking and filesystem writes apart from `/dev/null`. This boundary applies even if configuration changes after discovery. `sandbox-exec` is deprecated, so if the launcher fails or is unavailable Rastro skips the comparison without retrying outside the sandbox. If status is unavailable, `rev-parse --verify HEAD` and `cat-file -t` identify committed files whose history can still be displayed without rename following.

**History and revisions.** Allowed history commands are `log`, `show`, `diff` and `cat-file`, and `GitRunner` adds `--no-ext-diff --no-textconv --no-color` to every `log`, `show` and `diff` whatever the caller passes. Short options are refused anywhere in a cluster or with an attached value (`-zO/tmp/x`), and `diff --no-index`, `cat-file --batch`, `--textconv` and `--filters` are refused outright.
- History is `git log -z --name-status --follow -M --max-count=N HEAD -- <path>` from the working tree root, parsed from record and unit separators. Each commit carries the file's path at that commit, so committed versions and diffs before a rename use the old path. Later pages re-run with a larger count instead of `--skip`, which miscounts with `--follow`. Partial clones use `--no-renames` without `--follow`, because finding renames needs file contents that may not be on the Mac; the inspector says so.
- A committed version is `git cat-file blob <full hash>:<path>`: the stored bytes, with no filters, textconv or line-ending conversion, capped at the preview limit for that file type (`cat-file -s` gives the full size when cut). The bytes go through the same preview code as files on disk, so Markdown, text, images and PDFs look the same.
- A commit's changes are `git show --format= -M --diff-merges=first-parent <hash> -- <path> [<old path>]`; local changes are `git diff HEAD -- <path>`, which reads the working copy and so runs with every filter driver switched off, like status. Diffs are capped at 2 MB. `DiffPreview` reads the unified diff for positions only: Git's headers and `@@` lines are dropped, each remaining line keeps its old and new line numbers, a row says how many unchanged lines are skipped between hunks, and renames, mode changes, binary files and a missing final newline become short notes. The text holds only the file's lines, so Copy never includes the gutter; numbers, +/− markers, whole-line tints and skip separators are drawn only for the visible rows.
- The middle panel shows a revision until Esc, Working Copy or a new selection; local changes refresh when the file or the Git directory changes, and close once there's nothing left to compare. The File or Changes choice is kept between commits.
- Diff records split at LF boundaries to preserve other line separators in file content. The VoiceOver Changed lines rotor uses each row's text range and old or new line number. Copy uses the underlying text selection.

**In the window.** Git work starts 60 ms after the selection rests and is cancelled with it, so key-repeat browsing starts no processes; results carry the generation token like previews. The inspector keeps the previous Git section until the new one arrives instead of flickering, but Copy Git-Relative Path (⌥⌘C) is enabled only once Git has described the current item. While a repository's item is selected, its Git directory is watched (writes, deletes and renames only, never attribute changes, so Git's own reads don't trigger it); a commit, stage or checkout made elsewhere refreshes the Git section after 300 ms. Repository roots in the file list are found without Git: `DirectoryReader` checks each listed folder for a `.git` folder with a `HEAD` file or a `.git` file (one or two stats), and the row gets a branch badge in the accent color, which is also in its accessibility label.

**Failure and hostile input.**
- Every Git process belongs to a task that is cancelled when the selection moves on; cancellation sends SIGTERM, then SIGKILL, so a Git that hangs never outlives the selection (`GitHardeningTests` uses a fake Git that sleeps). Timeouts do the same.
- Partial clones are recognized by `remote.<name>.promisor`, `remote.<name>.partialclonefilter` or `extensions.partialClone`. Lazy fetching is off (`GIT_NO_LAZY_FETCH`, no transport allowed), so a missing object makes the command fail; the middle panel then says the version isn't on this Mac.
- A damaged index hides status but keeps history; a malformed config gives a one-line note; a missing object fails only that version; a `HEAD` Git can't read makes the folder an ordinary one.
- Paths are passed as single arguments after `--` and parsed from NUL-separated output, so names with newlines, tabs, quotes, leading dashes or emoji round-trip exactly.

**Instrumentation.** Git adds `Git Lookup` (one inspector update), `Git History`, `Git Revision` and `Git Command` (one process) signpost intervals. `PerformanceTests` baselines on the same Apple M6: parsing 5,000 commits of history takes 0.020 s and reading a 2 MB diff into rows 0.056 s, off the main thread.

## Distribution
Develop and test in Xcode on macOS. Plan signed/notarized universal releases, then Homebrew cask and an optional CLI launcher that opens an existing path. Decide sandboxing/distribution model after testing macOS file access and Git process constraints; respect TCC and user permissions regardless. No automatic installs or privilege escalation. No network access for browsing; future update checks must be explicit and separately considered.
