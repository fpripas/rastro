import Foundation

/// Languages the syntax highlighter knows. Detection never reads more than the first line.
enum SyntaxLanguage: String, Sendable, CaseIterable {
    case swift, c, cpp, objectiveC, csharp, java, kotlin, scala, groovy, dart, go, rust
    case javascript, typescript, python, ruby, php, perl, lua, shell, powershell, sql
    case json, yaml, toml, ini, xml, html, css, protobuf, hcl, dockerfile, makefile, diff

    /// From a file's name or extension, falling back to a `#!` first line.
    /// nil means no highlighting (plain text and unknown types).
    static func detect(url: URL, firstLine: Substring?) -> SyntaxLanguage? {
        let name = url.lastPathComponent
        if let language = byName[name] ?? byName[name.lowercased()] { return language }
        let ext = (name as NSString).pathExtension.lowercased()
        if !ext.isEmpty, let language = byExtension[ext] { return language }
        let lower = name.lowercased()
        if lower.hasPrefix("dockerfile.") || lower.hasPrefix("containerfile.") { return .dockerfile }
        if lower.hasPrefix("makefile.") || lower.hasPrefix("gnumakefile.") { return .makefile }
        if lower.hasPrefix(".env.") { return .ini }
        if plainExtensions.contains(ext) { return nil }
        guard let firstLine else { return nil }
        return shebang(firstLine)
    }

    /// From a Markdown code fence info string such as `swift`, `js {.line-numbers}` or `C++`.
    init?(fence: String) {
        let info = fence.trimmingCharacters(in: .whitespaces)
        let word = info.prefix { !$0.isWhitespace && $0 != "{" && $0 != "," }.lowercased()
        guard !word.isEmpty, let language = Self.byFence[word] ?? Self.byExtension[word] else { return nil }
        self = language
    }

    /// The interpreter named by a `#!` line, e.g. `#!/usr/bin/env -S python3 -u` or `#!/bin/zsh`.
    static func shebang(_ line: Substring) -> SyntaxLanguage? {
        guard line.hasPrefix("#!") else { return nil }
        var words = line.dropFirst(2).split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\n" })
        guard !words.isEmpty else { return nil }
        var program = words.removeFirst().split(separator: "/").last.map(String.init) ?? ""
        if program == "env" {
            // Skip env's options and VAR=value assignments.
            guard let next = words.first(where: { !$0.hasPrefix("-") && !$0.contains("=") }) else { return nil }
            program = String(next.split(separator: "/").last ?? next)
        }
        program = program.lowercased()
        if let language = byInterpreter[program] { return language }
        // python3.12, perl5.34, ruby3.3, lua5.4
        let base = String(program.prefix { !$0.isNumber && $0 != "." && $0 != "-" })
        return byInterpreter[base]
    }

    // MARK: - Tables

    private static let plainExtensions: Set<String> = ["txt", "text", "md", "markdown", "log", "csv", "tsv", "rtf"]

    private static let byName: [String: SyntaxLanguage] = [
        "Makefile": .makefile, "makefile": .makefile, "GNUmakefile": .makefile, "BSDmakefile": .makefile,
        "Dockerfile": .dockerfile, "dockerfile": .dockerfile, "Containerfile": .dockerfile,
        ".bashrc": .shell, ".bash_profile": .shell, ".bash_login": .shell, ".bash_logout": .shell,
        ".bash_aliases": .shell, ".profile": .shell, ".zshrc": .shell, ".zshenv": .shell, ".zprofile": .shell,
        ".zlogin": .shell, ".zlogout": .shell, ".kshrc": .shell, ".envrc": .shell, "PKGBUILD": .shell, "APKBUILD": .shell,
        "Gemfile": .ruby, "Rakefile": .ruby, "Podfile": .ruby, "Fastfile": .ruby, "Appfile": .ruby,
        "Matchfile": .ruby, "Pluginfile": .ruby, "Snapfile": .ruby, "Scanfile": .ruby, "Gymfile": .ruby,
        "Brewfile": .ruby, "Guardfile": .ruby, "Vagrantfile": .ruby, "Dangerfile": .ruby, "Berksfile": .ruby,
        "Capfile": .ruby, "Thorfile": .ruby, "Steepfile": .ruby, ".irbrc": .ruby, ".pryrc": .ruby,
        "BUILD": .python, "BUILD.bazel": .python, "WORKSPACE": .python, "WORKSPACE.bazel": .python,
        "MODULE.bazel": .python, "SConstruct": .python, "SConscript": .python, "Snakefile": .python,
        "Tiltfile": .python, "wscript": .python,
        "Jenkinsfile": .groovy,
        "Pipfile": .toml, "Cargo.lock": .toml, "poetry.lock": .toml, "uv.lock": .toml,
        "Pipfile.lock": .json, "Package.resolved": .json, "composer.lock": .json, "flake.lock": .json,
        ".babelrc": .json, ".eslintrc": .json, ".jshintrc": .json, ".swcrc": .json, ".jscsrc": .json,
        ".clang-format": .yaml, ".clang-tidy": .yaml, ".yamllint": .yaml, ".swiftlint.yml": .yaml,
        ".gitconfig": .ini, ".gitmodules": .ini, ".editorconfig": .ini, ".npmrc": .ini, ".pylintrc": .ini,
        ".flake8": .ini, ".coveragerc": .ini, ".env": .ini,
    ]

    private static let byExtension: [String: SyntaxLanguage] = [
        "swift": .swift,
        "c": .c,
        "h": .objectiveC, "m": .objectiveC, "mm": .objectiveC, "pch": .objectiveC,
        "cpp": .cpp, "cc": .cpp, "cxx": .cpp, "c++": .cpp, "cp": .cpp, "hpp": .cpp, "hh": .cpp, "hxx": .cpp,
        "h++": .cpp, "ipp": .cpp, "tpp": .cpp, "inl": .cpp, "ino": .cpp, "cu": .cpp, "cuh": .cpp, "metal": .cpp,
        "cs": .csharp, "csx": .csharp,
        "java": .java,
        "kt": .kotlin, "kts": .kotlin,
        "scala": .scala, "sc": .scala, "sbt": .scala,
        "groovy": .groovy, "gradle": .groovy, "gvy": .groovy,
        "dart": .dart,
        "go": .go,
        "rs": .rust,
        "js": .javascript, "mjs": .javascript, "cjs": .javascript, "jsx": .javascript,
        "ts": .typescript, "tsx": .typescript, "mts": .typescript, "cts": .typescript,
        "py": .python, "pyw": .python, "pyi": .python, "pyx": .python, "bzl": .python, "star": .python,
        "rb": .ruby, "rake": .ruby, "gemspec": .ruby, "podspec": .ruby, "ru": .ruby, "rbi": .ruby,
        "php": .php, "phtml": .php,
        "pl": .perl, "pm": .perl, "pod": .perl, "psgi": .perl,
        "lua": .lua,
        "sh": .shell, "bash": .shell, "zsh": .shell, "ksh": .shell, "fish": .shell, "command": .shell,
        "bats": .shell,
        "ps1": .powershell, "psm1": .powershell, "psd1": .powershell,
        "sql": .sql,
        "json": .json, "jsonc": .json, "json5": .json, "jsonl": .json, "ndjson": .json, "geojson": .json,
        "webmanifest": .json, "har": .json, "ipynb": .json, "xcstrings": .json,
        "yaml": .yaml, "yml": .yaml, "cff": .yaml,
        "toml": .toml,
        "ini": .ini, "cfg": .ini, "properties": .ini, "editorconfig": .ini, "gitconfig": .ini,
        "xml": .xml, "plist": .xml, "xib": .xml, "storyboard": .xml, "svg": .xml, "xsd": .xml, "xsl": .xml,
        "xslt": .xml, "rss": .xml, "atom": .xml, "csproj": .xml, "vbproj": .xml, "fsproj": .xml,
        "vcxproj": .xml, "props": .xml, "targets": .xml, "xcscheme": .xml, "xcworkspacedata": .xml,
        "entitlements": .xml, "xaml": .xml, "resx": .xml, "nuspec": .xml, "wsdl": .xml, "gpx": .xml,
        "kml": .xml, "pom": .xml, "xliff": .xml, "xlf": .xml, "iml": .xml, "fxml": .xml, "mobileconfig": .xml,
        "html": .html, "htm": .html, "xhtml": .html, "vue": .html, "svelte": .html,
        "css": .css, "scss": .css, "sass": .css, "less": .css, "pcss": .css, "postcss": .css,
        "proto": .protobuf,
        "tf": .hcl, "tfvars": .hcl, "hcl": .hcl, "nomad": .hcl,
        "dockerfile": .dockerfile, "containerfile": .dockerfile,
        "mk": .makefile, "mak": .makefile, "make": .makefile,
        "diff": .diff, "patch": .diff, "rej": .diff,
    ]

    /// Fence words that are not also file extensions.
    private static let byFence: [String: SyntaxLanguage] = [
        "objc": .objectiveC, "objective-c": .objectiveC, "objectivec": .objectiveC, "obj-c": .objectiveC,
        "objc++": .objectiveC, "objective-c++": .objectiveC,
        "csharp": .csharp, "c#": .csharp, "cs": .csharp,
        "kotlin": .kotlin, "golang": .go, "rust": .rust,
        "javascript": .javascript, "node": .javascript, "ecmascript": .javascript,
        "typescript": .typescript,
        "python": .python, "python3": .python, "py3": .python, "gyp": .python, "starlark": .python, "bazel": .python,
        "ruby": .ruby, "jruby": .ruby,
        "perl": .perl, "perl5": .perl,
        "shell": .shell, "shellscript": .shell, "sh": .shell, "bash": .shell, "zsh": .shell,
        "powershell": .powershell, "pwsh": .powershell, "ps": .powershell, "posh": .powershell,
        "mysql": .sql, "postgresql": .sql, "postgres": .sql, "psql": .sql, "pgsql": .sql, "plsql": .sql,
        "plpgsql": .sql, "sqlite": .sql, "tsql": .sql, "mssql": .sql,
        "yml": .yaml, "dosini": .ini, "conf": .ini, "env": .ini, "dotenv": .ini,
        "terraform": .hcl, "protobuf": .protobuf, "proto3": .protobuf,
        "docker": .dockerfile,
        "makefile": .makefile, "gnumake": .makefile, "bsdmake": .makefile,
        "udiff": .diff,
        "html5": .html,
    ]

    private static let byInterpreter: [String: SyntaxLanguage] = [
        "sh": .shell, "bash": .shell, "zsh": .shell, "ksh": .shell, "mksh": .shell, "dash": .shell, "ash": .shell,
        "fish": .shell,
        "python": .python, "pypy": .python,
        "ruby": .ruby, "jruby": .ruby, "macruby": .ruby,
        "perl": .perl,
        "php": .php,
        "lua": .lua, "luajit": .lua,
        "node": .javascript, "nodejs": .javascript, "deno": .javascript, "bun": .javascript, "zx": .javascript,
        "ts-node": .typescript, "tsx": .typescript,
        "swift": .swift,
        "make": .makefile, "gmake": .makefile,
        "pwsh": .powershell,
        "groovy": .groovy, "kotlin": .kotlin, "kscript": .kotlin, "scala": .scala, "dart": .dart,
    ]
}
