# Contributing to Rastro

Thanks for your interest in Rastro. Bug reports, ideas, documentation fixes and focused code changes are all welcome.

Rastro has a deliberately small scope. Contributions that keep it simple, fast and non-invasive are the ones most likely to be accepted.

## Before you start
- Read the [product specification](SPEC.md), especially **Out of scope for v0.1**, and the [roadmap](ROADMAP.md).
- Read the [contributor guidelines](AGENTS.md). They apply to human contributors as well as coding agents, and they list the principles every change must respect.
- For anything beyond a small fix, open an issue first and describe what you want to change. Agreeing on the approach before you write code saves everyone time.
- Look for issues labelled `good first issue` or `help wanted` if you want a place to start.

Do not report security vulnerabilities in public issues. See [SECURITY.md](SECURITY.md).

## Reporting bugs and requesting features
Use the issue forms on GitHub. For bugs, include your macOS version, your Rastro release version or source commit, the steps to reproduce and what you expected to happen. If a bug involves a specific file, describe its type and size, or attach a minimal sample that contains nothing private.

Feature requests should explain the problem first, then the proposed solution. Requests that would add editing, Git writes, background indexing, accounts, telemetry, cloud sync or other items listed as out of scope will be closed unless the maintainer has agreed to revisit them.

## Development setup
Requirements: macOS 14 or later and a recent Xcode. Nothing to install: the only third-party code, KaTeX and Mermaid for math and diagrams, is in the repository (see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)).

```bash
git clone https://github.com/fpripas/rastro.git
cd rastro
xcodebuild -project Rastro.xcodeproj -scheme Rastro -configuration Debug -derivedDataPath build/DerivedData build
```

Or open `Rastro.xcodeproj` in Xcode and run the Rastro scheme. See the [README](README.md#build-and-run) for more detail.

### Tests
```bash
xcodebuild -project Rastro.xcodeproj -scheme Rastro -derivedDataPath build/DerivedData test -only-testing:RastroTests
xcodebuild -project Rastro.xcodeproj -scheme Rastro -derivedDataPath build/DerivedData test -only-testing:RastroUITests
```

- Unit tests run in CI on every pull request. UI tests take over the keyboard and screen for about a minute, so CI does not run them. Run them locally when you change UI behavior.
- The preview UI test attaches PNGs of its fixture window when the test runner has screen capture permission. If capture is unavailable, the test records why and still runs every assertion.
- Tests must use temporary fixtures that they create and remove. Never point tests at your own files or repositories.
- Add or update tests for any behavior you change.

## Pull requests
1. Fork the repository and create a branch from `main`.
2. Keep the change focused on one issue or topic. Separate refactors from behavior changes.
3. Follow the existing code style: Swift, native frameworks, straightforward code over speculative abstraction.
4. Do not add a dependency without discussing it in an issue first. If one is accepted, check that its license is compatible with MIT.
5. Update the relevant documentation (README, SPEC, ARCHITECTURE or ROADMAP) when observable behavior or architecture changes.
6. Run the unit tests, and the UI tests if your change affects the interface. In the pull request, list the commands you ran and their results, including anything you could not run.
7. Fill in the pull request template and make sure CI passes.

Every change must keep the non-invasive promise: browsing never writes to visited files or repositories, never creates hidden metadata in them, never makes network requests and never runs code from the files being browsed. Reviewers will check this closely.

## AI-assisted contributions
You may use coding agents. [AGENTS.md](AGENTS.md) is written so agents follow the same rules as everyone else. You remain responsible for the change: read it, understand it, test it, and report honestly what was and was not verified.

## Code of conduct
This project follows the [Code of Conduct](CODE_OF_CONDUCT.md). By participating, you agree to uphold it.

## License
By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE), the same license as the project.
