# Rastro — Product specification

Product specification for v0.2: v0.1 plus the reading and navigation work planned as M4 in ROADMAP.md.

## Purpose
Rastro is a fast, native, Git-aware macOS file explorer for reading local files and understanding their history. The filesystem is the workspace. Browsing must never intentionally modify visited files, directories, or Git repositories.

## Experience
Each window has three resizable areas, with most of the width going to the preview. Initial layout target: 240 pt navigation, flexible preview, 280 pt inspector. Allow both side panels to collapse. A status bar under the preview and inspector, which can be hidden, shows the selection's kind, size where meaningful, created and modified times, and its Git branch and status. Support system light/dark appearance, accessibility labels, VoiceOver, keyboard focus, and scalable text. File → New Window opens a browser with its own navigation, selection, and preview. Menu commands act on the focused window.

### Left — navigation
- Start from Locations on first launch: Home, Macintosh HD, Desktop, Documents, Downloads, iCloud Drive if available, and mounted volumes. Discover actual URLs; never assume a username, disk label, or cloud provider path.
- Reopen the last folder navigated to on launch and in new windows when it is a readable local folder. Otherwise start at Locations. Keep the folder path in app preferences.
- One simple hierarchy, not separate project/workspace management. A location expands into filesystem folders. Lazy-load only expanded directories; select any file to preview it. Double-click or Return on a folder enters it; left/right expand/collapse; up/down traverse visible rows. Parent, back, forward and go-to-path actions work independently of the tree.
- View → Collapse All Folders, or the collapse button at the end of the navigation bar, folds the current tree. If the selected item becomes hidden, select its visible top-level ancestor.
- Sort folders first, then names using locale-aware ordering. Preserve expansion, selection and scroll position when possible. Locations, Home and Pinned come back the way they were left whenever the pane returns to them, and Back and Forward restore the folder they return to; changes made on disk meanwhile are picked up. Hidden files are off by default; toggle with Cmd+Shift+. Treat packages as single items by default. Handle symlinks without recursive cycles.
- Visually identify Git roots (including worktrees with a .git file) using a non-color-only indicator, a branch drawn on the folder icon; distinguish ordinary folders. File status indicators are optional secondary detail, not noise.
- Type to select visible items. No mandatory whole-disk scan, index, imported vault, configuration file or setup wizard.
- Handle permission denied, missing files, removable volumes, cloud placeholders and slow network volumes gracefully. No automatic Full Disk Access request or cloud download.
- Folders have a pin button at the end of their row, always shown on pinned folders and otherwise only while the pointer is on the row, always available to VoiceOver, and also offered as Pin Folder in the File menu and the context menu. Pinning a folder switches that window to Pinned with the folder selected; Back returns, and unpinning changes nothing else. Pinned folders are listed by name under Pinned, with their enclosing folder's name where two share one. Folder listings keep their order. Pins are paths in app preferences, shared by all windows; a pinned folder that is missing stays listed so it can be unpinned. Files and packages can't be pinned; there are no groups or manual order.
- A bar at the top of the navigation pane holds Locations, Home and Pinned buttons, so after Go to Folder or any other navigation each is one click away, and a Collapse All Folders icon at its end. The button for where you are is shown selected; at Home the Home button stays visible and selected.

### Middle — preview
- Preview on selection, without a separate Open action. Keep keyboard focus in navigation while browsing.
- Markdown: formatted headings, lists, tables, tasks, code blocks with syntax highlighting, blockquotes, links, local images (Markdown and HTML `<img>` syntax, including SVG), Mermaid diagrams and math. Common formatting HTML (emphasis, links, line breaks, centered blocks) is kept; other tags are dropped and their text kept, and scripts, styles and embedded content are dropped entirely. The rendered document uses the full width of the middle panel; tables fit that width and wrap long cell text between words. Toggle rendered/source. Remote images are never loaded; a placeholder names them. YAML front matter at the top of a file (between `---` lines) is shown as a table of its keys and values, not as Markdown; a block that doesn't read as top-level `key: value` lines stays Markdown.
- Markdown links, and the crumbs of the trail below, show the pointing-hand cursor and act only on click. Web and mail links carry a small arrow after their text and open in the default app. A link to a heading in the same document (`#anchor`) scrolls to it.
- A link to another local file opens it in the middle panel and reveals it in the navigation pane: the folders down to it expand and its row is selected, but the pane's folder never changes (a document outside that folder, or hidden, leaves the pane without a selection). It also starts a breadcrumb trail on a second line of the preview header. The first crumb is the document you started from; each link you follow adds one. Following a link to a document already in the trail goes back to that crumb instead of adding it again, so the trail never repeats. The trail's back button, the toolbar Back button and Go ▸ Back return to the previous crumb, and clicking a crumb returns to it; the navigation pane selects each document as it is shown. The inspector and status bar describe the document being shown. Selecting an item in the file list, or navigating to another folder, ends the trail. A link to a folder opens it in the navigation pane. If a link's target doesn't exist, the header says so and nothing else changes.
- Mermaid and math: ` ```mermaid ` blocks are drawn as diagrams, and `$…$`, `$$…$$` and ` ```math ` blocks as math. They are drawn by bundled copies of mermaid and KaTeX in a hidden, offline web view that runs only Rastro's own scripts; the document's text is passed in as data. A diagram or formula that can't be drawn shows its source and the error.
- Text zoom: rendered Markdown, Markdown source, plain text and diffs share one zoom level (zoom out, actual size, zoom in), kept until the app quits and never stored.
- Source/text: readable monospaced text with syntax highlighting for common languages, chosen by file name, extension or `#!` line (color is a secondary cue, never the only one); preserve original bytes and encoding, show line numbers.
- JSON shows a collapsible outline with keys in file order, and CSV/TSV a table whose first row is the header. Both have a Source toggle; a file that is invalid or too large for the structured view falls back to its source with a note.
- Images and PDFs: fit/zoom with readable dimensions and page controls. Use system preview capabilities where suitable for supported types and safe fallbacks for others.
- Directories show a minimal summary or empty selection state, never recursively calculate size by default. Binary, huge, inaccessible and unsupported files display a useful explanation instead of a frozen editor.
- Refresh selected content when another process changes it. Preserve scroll where possible, cancel stale preview work, cap reads/decoding, and show loading only when necessary.
- Do not edit, autosave, write caches beside files, execute document scripts, or fetch remote resources automatically.

### Right — context inspector
- For any selection: absolute path with Copy Absolute Path. A folder uses its own path. The name is in the preview header; type, size and times are in the status bar.
- In a Git working tree: the status bar shows the current branch or detached HEAD and available local status; clicking the branch shows repository root/name, upstream, locally configured remotes (redact credentials) and other repository details. Do not fetch remote information.
- For tracked files: show paginated file-specific commits (subject, date, author; the hash in a tooltip and in the commit's header when opened), newest first, with best-effort rename following. Select a commit to view its diff or the historical file in the middle panel, with a clear return to working copy. The historical file is shown whole with the commit's added and removed lines marked in place, keeps its syntax colors and opens at the first change; Markdown, JSON and CSV can also be shown rendered or structured, without marks. A deleted file shows the lines it lost. A file whose changes can't be matched to its text (not UTF-8, or over the text limit) is shown unmarked. Diffs show only the file's changed lines with old and new line numbers and mark skipped unchanged lines; Git's own headers and hunk lines are not shown. Never checkout or modify the working tree.
- For folders in a working tree that aren't ignored or untracked: show paginated commits that changed something in the folder, newest first; the root shows every commit, merges included. Choosing a commit shows or hides the files it changed inside the folder (against the first parent for merges, at most 500), each with a letter for its change. Choosing a file opens its changes in that commit in the middle panel, and reveals and selects it in the navigation pane without changing that pane's folder. The inspector keeps the folder's commits, its scroll position and keyboard focus meanwhile, while its paths and the status bar describe the file. Any click or selection in the navigation pane, including on the file already selected, returns to the normal behavior. A file that no longer exists, or that the pane can't show, leaves the pane without a selection.
- Copy Git-relative Path, shown with the absolute path, when the selected item is inside a repository (relative to the nearest working tree root, slash-separated, not shell-quoted). Show a clear untracked/ignored/deleted state where determinable; history is unavailable for untracked files. Outside repositories, display ordinary metadata rather than a Git error.
- Copy plain paths to the system pasteboard. Reveal in Finder and Open With (the default app first, then other apps that can open the item) are explicit user actions in the inspector (icons after the absolute path's copy button), the File menu and the file list's context menu; never launch other apps automatically.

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
| Cmd+Option+R | Reveal in Finder |
| Cmd+Option+C | Copy Git-relative path |
| Cmd+Plus / Minus / 0 | Zoom in / out / actual size |
| Cmd+/ | Show or hide the status bar |

Verify conflicts with standard macOS controls; contextual arrow shortcuts apply only while navigation is focused.

## Privacy and non-invasive promise
No account, telemetry, workspace import, in-folder metadata, hidden app files, proprietary formats, remote fetches, auto-downloads, or writes to repositories during browsing. Rastro never changes configuration on the computer: no writes to Git configuration (global, system or repository, including safe.directory), system settings, other applications' preferences or shell profiles, and no installing or prompting to install tools such as Apple's developer tools. Store optional window preferences only in standard app-owned macOS storage; use memory-bounded transient caches. Respect macOS access controls. Never silently request elevated privileges. Explicit copy actions write only to the clipboard. The only scripts Rastro runs are its own bundled diagram and math renderers, in a hidden web view with network access blocked; documents' own HTML and scripts never run. System services and external applications may have their own behavior; Rastro must not request their file mutations during preview.

## MVP acceptance
- Browse normal and Git folders with mouse and keyboard, including hidden toggle, up/back/forward, volumes and permissions.
- Selecting a supported file renders it immediately or shows bounded loading/fallback; rapid selections never display stale results.
- Git root and tracked status correctly distinguish regular repositories, nested repositories, linked worktrees, detached HEAD, untracked and ignored files.
- History and local diffs are viewable without Git mutations or remote traffic. Copy both path forms correctly for spaces, Unicode and deeply nested files.
- Run read-only regression tests against temporary filesystem and Git fixtures: compare file contents, paths and Git index/config before and after browsing. No new project metadata, including .DS_Store or .rastro, created by Rastro.
- All preview and Git work is cancellable/off the main thread, with errors surfaced unobtrusively. No hard performance promises until measured.

## Out of scope
File editing, create/move/delete, Git staging/commit/push/pull/merge, terminal, cloud sync, AI chat, background indexing, plugins and cross-platform support.
