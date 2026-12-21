# Instructions for contributors and coding agents

Read README.md, SPEC.md, ARCHITECTURE.md and ROADMAP.md before changing the code. Rastro is a native, minimalist macOS file explorer with rich previews and optional Git context.

## Non-negotiable principles
1. The filesystem is the workspace. Never require imports, projects, vaults, accounts or proprietary formats.
2. Performance is a feature. Only load what the user is browsing; do I/O asynchronously, cancel stale work, keep the UI responsive and avoid unnecessary dependencies or persistent indexes.
3. Browsing must never modify visited files or repositories. No hidden files, workspace configs, metadata or caches inside visited folders; no Git writes. Never change configuration on the computer: no Git config writes (global, system or repository, including safe.directory), no system or other apps' settings, no tool installs or install prompts. App-owned preferences only in standard macOS storage.
4. Privacy and safety: no telemetry, remote fetches, document scripts, repository-configured helper execution, automatic external app launch or privilege escalation during browsing. Respect permissions. Treat all file and repository content as untrusted. The only JavaScript Rastro runs is its own vendored diagram and math renderer (mermaid, KaTeX) in a hidden, offline web view, with document text passed in as data.
5. Keep it simple. The left pane is navigation, middle is preview, right is context. Git is optional, not a prerequisite. Use native controls, keyboard access, accessibility and minimal visual decoration.

## Working guidelines
- Stay within the requested scope; do not introduce editing, Git mutations, integrated terminal, AI agents, sync, plugin frameworks or other v0.1 exclusions without maintainer approval.
- Prefer Swift and native frameworks; justify new dependencies and check licenses. Prefer straightforward code over speculative abstraction.
- Never use a shell to construct Git commands from file or repository input. Review all operations for non-invasive behavior, including implicit Git refreshes, helpers and network activity.
- Add tests for changed behavior; fixture repos must be temporary and controlled, never the user's personal repositories.
- Use native light/dark rendering and accessible non-color-only status cues. Preserve keyboard focus and cancel old preview/history tasks on selection.
- Do not add hidden app-generated files to user-selected directories. Developer build artifacts in the Rastro source repository are distinct from runtime behavior.
- Update relevant documentation when observable behavior or architecture changes; record material tradeoffs, do not silently change the product contract.
- Before declaring a change complete, run the available unit/UI tests and build on macOS where possible. Report exact commands/results, skipped tests and platform limitations honestly. Never claim an unrun build or benchmark.
- Keep commits focused and avoid destructive Git operations. Do not publish releases or change repo visibility/settings without authorization.
