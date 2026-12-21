# Rastro — Product specification

Status: proposed v0.1, documentation only.

## Purpose
Rastro is a fast, native, Git-aware macOS file explorer for reading local files and understanding their history. The filesystem is the workspace. Browsing must never intentionally modify visited files, directories, or Git repositories.

## Experience
Each window has three resizable areas, with most of the width going to the preview. Initial layout target: 240 pt navigation, flexible preview, 280 pt inspector. Allow both side panels to collapse. A status bar under the preview and inspector, which can be hidden, shows the selection's kind, size where meaningful, created and modified times, and its Git branch and status. Support system light/dark appearance, accessibility labels, VoiceOver, keyboard focus, and scalable text. File → New Window opens a browser with its own navigation, selection, and preview. Menu commands act on the focused window.

### Left — navigation
- Start from Locations on first launch: Home, Macintosh HD, Desktop, Documents, Downloads, iCloud Drive if available, and mounted volumes. Discover actual URLs; never assume a username, disk label, or cloud provider path.
- Reopen the last folder navigated to on launch and in new windows when it is a readable local folder. Otherwise start at Locations. Keep the folder path in app preferences.
- One simple hierarchy, not separate project/workspace management. A location expands into filesystem folders. Lazy-load only expanded directories; select any file to preview it. Double-click or Return on a folder enters it; left/right expand/collapse; up/down traverse visible rows. Parent, back, forward and go-to-path actions work independently of the tree.
- View → Collapse All Folders folds the current tree. If the selected item becomes hidden, select its visible top-level ancestor.
- Sort folders first, then names using locale-aware ordering. Preserve expansion, selection and scroll position when possible. Hidden files are off by default; toggle with Cmd+Shift+. Treat packages as single items by default. Handle symlinks without recursive cycles.
- Visually identify Git roots (including worktrees with a .git file) using an accent and a non-color-only indicator; distinguish ordinary folders. File status indicators are optional secondary detail, not noise.
- Type to select visible items. No mandatory whole-disk scan, index, imported vault, favorites manager, configuration file or setup wizard.
- Handle permission denied, missing files, removable volumes, cloud placeholders and slow network volumes gracefully. No automatic Full Disk Access request or cloud download.

### Middle — preview
- Preview on selection, without a separate Open action. Keep keyboard focus in navigation while browsing.
- Markdown: formatted headings, lists, tables, tasks, code blocks, blockquotes, links and local relative images. Toggle rendered/source; external content is blocked by default. Mermaid/math can follow after core rendering is reliable.
- Text zoom: rendered Markdown, Markdown source, plain text and diffs share one zoom level (zoom out, actual size, zoom in), kept until the app quits and never stored.
- Source/text: readable monospaced text, syntax highlighting where supported; preserve original bytes and encoding, show line numbers as appropriate. JSON and CSV get readable text initially, structured views later.
- Images and PDFs: fit/zoom with readable dimensions and page controls. Use system preview capabilities where suitable for supported types and safe fallbacks for others.
- Directories show a minimal summary or empty selection state, never recursively calculate size by default. Binary, huge, inaccessible and unsupported files display a useful explanation instead of a frozen editor.
- Refresh selected content when another process changes it. Preserve scroll where possible, cancel stale preview work, cap reads/decoding, and show loading only when necessary.
- Do not edit, autosave, write caches beside files, execute document scripts, or fetch remote resources automatically.

### Right — context inspector
- For any selection: absolute path with Copy Absolute Path. A folder uses its own path. The name is in the preview header; type, size and times are in the status bar.
- In a Git working tree: the status bar shows the current branch or detached HEAD and available local status; clicking the branch shows repository root/name, upstream, locally configured remotes (redact credentials) and other repository details. Do not fetch remote information.
- For tracked files: show paginated file-specific commits (subject, date, author; the hash in a tooltip and in the commit's header when opened), newest first, with best-effort rename following. Select a commit to view the historical file or diff in the middle panel, with a clear return to working copy. Diffs show only the file's changed lines with old and new line numbers and mark skipped unchanged lines; Git's own headers and hunk lines are not shown. Never checkout or modify the working tree.
- Copy Git-relative Path, shown with the absolute path, when the selected item is inside a repository (relative to the nearest working tree root, slash-separated, not shell-quoted). Show a clear untracked/ignored/deleted state where determinable; history is unavailable for untracked files. Outside repositories, display ordinary metadata rather than a Git error.
- Copy plain paths to the system pasteboard. Reveal in Finder and Open With are explicit user actions only; do not launch other apps automatically.

## Keyboard contract
| Shortcut | Action |
| --- | --- |
| Cmd+N | New window |
| Up / Down | Previous / next visible row |
| Right / Left | Expand / collapse or select parent |
| Return | Enter folder / focus file preview |
| Cmd+Up | Parent directory |
| Cmd+Left / Right | Back / forward |
| Cmd+Shift+G | Go to path |
| Cmd+Shift+H | Home |
| Cmd+Shift+. | Toggle hidden files |
| Cmd+P | Quick navigation within current scope (not mandatory global indexing) |
| Cmd+1 / 2 / 3 | Focus navigation / preview / inspector |
| Cmd+Shift+C | Copy absolute path |
| Cmd+Option+C | Copy Git-relative path |
| Cmd+Plus / Minus / 0 | Zoom in / out / actual size |
| Cmd+/ | Show or hide the status bar |

Verify conflicts with standard macOS controls; contextual arrow shortcuts apply only while navigation is focused.

## Privacy and non-invasive promise
No account, telemetry, workspace import, in-folder metadata, hidden app files, proprietary formats, remote fetches, auto-downloads, or writes to repositories during browsing. Rastro never changes configuration on the computer: no writes to Git configuration (global, system or repository, including safe.directory), system settings, other applications' preferences or shell profiles, and no installing or prompting to install tools such as Apple's developer tools. Store optional window preferences only in standard app-owned macOS storage; use memory-bounded transient caches. Respect macOS access controls. Never silently request elevated privileges. Explicit copy actions write only to the clipboard. System services and external applications may have their own behavior; Rastro must not request their file mutations during preview.

## MVP acceptance
- Browse normal and Git folders with mouse and keyboard, including hidden toggle, up/back/forward, volumes and permissions.
- Selecting a supported file renders it immediately or shows bounded loading/fallback; rapid selections never display stale results.
- Git root and tracked status correctly distinguish regular repositories, nested repositories, linked worktrees, detached HEAD, untracked and ignored files.
- History and local diffs are viewable without Git mutations or remote traffic. Copy both path forms correctly for spaces, Unicode and deeply nested files.
- Run read-only regression tests against temporary filesystem and Git fixtures: compare file contents, paths and Git index/config before and after browsing. No new project metadata, including .DS_Store or .rastro, created by Rastro.
- All preview and Git work is cancellable/off the main thread, with errors surfaced unobtrusively. No hard performance promises until measured.

## Out of scope for v0.1
File editing, create/move/delete, Git staging/commit/push/pull/merge, terminal, cloud sync, AI chat, background indexing, plugins and cross-platform support. Distribution and CLI are subsequent milestones unless required for testing.
