# Third-party notices

Rastro is written in Swift with Apple's frameworks only. To draw math and diagrams in Markdown
previews it ships two JavaScript libraries, unchanged, inside the app at
`Contents/Resources/Renderer.bundle`. They run in a hidden web view that has no network access
and no access to the files you browse; see [ARCHITECTURE.md](ARCHITECTURE.md).

| Library | Version | License | Files | Source |
| --- | --- | --- | --- | --- |
| [KaTeX](https://katex.org) | 0.19.1 | MIT | `katex/katex.min.js`, `katex/katex.min.css`, `katex/fonts/*.woff2` | npm tarball `katex-0.19.1.tgz` |
| [Mermaid](https://mermaid.js.org) | 13.0.0 | MIT | `mermaid/mermaid.min.js` | npm tarball `mermaid-13.0.0.tgz` |

Each library's license is next to its files: `katex/LICENSE` and `mermaid/LICENSE`. Neither
package depends on other npm packages. Mermaid's own packages include code adapted from d3-sankey,
d3-array, d3-shape, fmin (BSD-3-Clause), d3-hierarchy, d3-format (ISC), venn.js and ZenUML Core
(MIT); `mermaid/THIRD_PARTY_NOTICES` gives their license texts as Mermaid publishes them.

## Checking the files

The tarballs were checked against the `integrity` value the npm registry publishes for them:

- `katex-0.19.1.tgz`: `sha512-jG8uKntjSEcm2EpQOh0XturpPuuC9r3Sq5HLHdsFdWZT27E672SF19QEi+of0/YeOy15lDgRhKvr5614uRrEfA==`
- `mermaid-13.0.0.tgz`: `sha512-0Uk8PJOpT+swi1Pl+tuja0rpeBFNpC8KXNQwFqyBvggxR3ywmM6fA4JJDSJCTjFvPHSjlly7dsuedjHZR4GGIQ==`

To update a library, download the new tarball from the registry, check its `integrity`, copy the
same files over, update this page and run the tests (`WebRendererTests` draws a formula and a
diagram).
