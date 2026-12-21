import AppKit
import Foundation
import Testing
@testable import Rastro

/// A token as the text it covers, for readable expectations.
private struct Piece: Equatable, CustomStringConvertible {
    let text: String
    let kind: SyntaxKind

    init(_ text: String, _ kind: SyntaxKind) {
        self.text = text
        self.kind = kind
    }

    var description: String { "\(kind): \(text.debugDescription)" }
}

private func highlight(_ code: String, _ language: SyntaxLanguage) -> [Piece] {
    let tokens = SyntaxHighlighter.tokens(in: code, language: language)
    let string = code as NSString
    return tokens.map { Piece(string.substring(with: $0.range), $0.kind) }
}

/// The kind of the token whose text is exactly `text`, if any.
private func kind(of text: String, in pieces: [Piece]) -> SyntaxKind? {
    pieces.first { $0.text == text }?.kind
}

private func isOrdered(_ tokens: [SyntaxToken], length: Int) -> Bool {
    var end = 0
    for token in tokens {
        if token.range.location < end || token.range.length <= 0 || NSMaxRange(token.range) > length { return false }
        end = NSMaxRange(token.range)
    }
    return true
}

struct SyntaxLanguageDetectionTests {
    @Test(arguments: [
        ("main.swift", SyntaxLanguage.swift), ("Package.swift", .swift), ("a.c", .c), ("a.h", .objectiveC),
        ("a.hpp", .cpp), ("a.cc", .cpp), ("a.cxx", .cpp), ("a.m", .objectiveC), ("a.mm", .objectiveC),
        ("a.cs", .csharp), ("A.java", .java), ("a.kt", .kotlin), ("build.gradle.kts", .kotlin), ("a.go", .go),
        ("a.rs", .rust), ("a.js", .javascript), ("a.jsx", .javascript), ("a.mjs", .javascript), ("a.ts", .typescript),
        ("a.tsx", .typescript), ("a.mts", .typescript), ("a.cts", .typescript), ("a.py", .python), ("a.rb", .ruby),
        ("a.php", .php), ("a.sh", .shell), ("a.zsh", .shell), ("a.sql", .sql), ("a.json", .json), ("a.yml", .yaml),
        ("a.yaml", .yaml), ("Cargo.toml", .toml), ("setup.cfg", .ini), ("a.ini", .ini), ("Info.plist", .xml),
        ("icon.svg", .xml), ("Main.xib", .xml), ("a.xml", .xml), ("index.html", .html), ("a.css", .css),
        ("a.scss", .css), ("a.lua", .lua), ("a.pl", .perl), ("a.diff", .diff), ("fix.patch", .diff),
        ("README.MD", nil), ("notes.txt", nil), ("data.csv", nil), ("photo.unknownext", nil),
    ] as [(String, SyntaxLanguage?)])
    func extensions(name: String, expected: SyntaxLanguage?) {
        #expect(SyntaxLanguage.detect(url: URL(filePath: "/tmp/\(name)"), firstLine: nil) == expected)
    }

    @Test(arguments: [
        ("Makefile", SyntaxLanguage.makefile), ("GNUmakefile", .makefile), ("makefile", .makefile),
        ("Makefile.am", .makefile), ("Dockerfile", .dockerfile), ("Dockerfile.dev", .dockerfile),
        ("web.Dockerfile", .dockerfile), ("Containerfile", .dockerfile), (".bashrc", .shell), (".zshrc", .shell),
        (".profile", .shell), ("Gemfile", .ruby), ("Rakefile", .ruby), ("Podfile", .ruby), ("Fastfile", .ruby),
        ("Jenkinsfile", .groovy), ("BUILD.bazel", .python), (".editorconfig", .ini), (".gitconfig", .ini),
        (".env", .ini), (".env.local", .ini), ("Pipfile", .toml), ("Cargo.lock", .toml), ("Package.resolved", .json),
        ("Makefile.PL", .perl), ("CMakeLists.txt", nil), (".gitignore", nil),
    ] as [(String, SyntaxLanguage?)])
    func specialNames(name: String, expected: SyntaxLanguage?) {
        #expect(SyntaxLanguage.detect(url: URL(filePath: "/repo/\(name)"), firstLine: nil) == expected)
    }

    @Test(arguments: [
        ("#!/bin/sh", SyntaxLanguage.shell), ("#!/bin/zsh", .shell), ("#!/usr/bin/env bash", .shell),
        ("#!/usr/bin/env python3", .python), ("#!/usr/bin/python3.12 -u", .python), ("#!/usr/bin/env -S python3 -u", .python),
        ("#! /usr/bin/env node", .javascript), ("#!/usr/bin/env ruby", .ruby), ("#!/usr/bin/perl -w", .perl),
        ("#!/usr/bin/env swift", .swift), ("#!/usr/bin/make -f", .makefile), ("#!/usr/bin/env LANG=C perl", .perl),
        ("#!/usr/bin/env -S deno run", .javascript), ("#!/usr/bin/env ts-node", .typescript),
        ("#!/usr/bin/env unknown-tool", nil), ("# not a shebang", nil), ("#!", nil),
    ] as [(String, SyntaxLanguage?)])
    func shebangs(line: String, expected: SyntaxLanguage?) {
        #expect(SyntaxLanguage.detect(url: URL(filePath: "/repo/bin/tool"), firstLine: Substring(line)) == expected)
    }

    @Test func extensionWinsOverShebangAndPlainTextIgnoresIt() {
        #expect(SyntaxLanguage.detect(url: URL(filePath: "/a/run.rb"), firstLine: "#!/bin/sh") == .ruby)
        #expect(SyntaxLanguage.detect(url: URL(filePath: "/a/notes.txt"), firstLine: "#!/bin/sh") == nil)
        #expect(SyntaxLanguage.detect(url: URL(filePath: "/a/script"), firstLine: "#!/bin/bash") == .shell)
    }

    @Test(arguments: [
        ("swift", SyntaxLanguage.swift), ("Swift", .swift), ("js", .javascript), ("javascript", .javascript),
        ("ts", .typescript), ("tsx", .typescript), ("sh", .shell), ("bash", .shell), ("zsh", .shell),
        ("shell", .shell), ("py", .python), ("python", .python), ("rb", .ruby), ("c++", .cpp), ("C++", .cpp),
        ("cpp", .cpp), ("objc", .objectiveC), ("objective-c", .objectiveC), ("yml", .yaml), ("yaml", .yaml),
        ("json", .json), ("jsonc", .json), ("html", .html), ("xml", .xml), ("diff", .diff), ("patch", .diff),
        ("dockerfile", .dockerfile), ("make", .makefile), ("makefile", .makefile), ("cs", .csharp), ("c#", .csharp),
        ("go", .go), ("golang", .go), ("rust", .rust), ("rs", .rust), ("sql", .sql), ("toml", .toml), ("ini", .ini),
        ("css", .css), ("lua", .lua), ("perl", .perl), ("php", .php), ("kotlin", .kotlin), ("java", .java),
        ("js {.line-numbers}", .javascript), ("python{cmd=true}", .python), ("  swift  ", .swift),
        ("console", nil), ("text", nil), ("", nil), ("{.python}", nil), ("mermaid", nil), ("math", nil),
    ] as [(String, SyntaxLanguage?)])
    func fences(info: String, expected: SyntaxLanguage?) {
        #expect(SyntaxLanguage(fence: info) == expected)
    }
}

struct SyntaxHighlighterTests {
    // MARK: Swift and C family

    @Test func swiftKeywordsTypesAndIdentifiers() {
        let pieces = highlight("func classify(letter: String) -> Int { let format = 0x1F; return 1_000 }", .swift)
        #expect(kind(of: "func", in: pieces) == .keyword)
        #expect(kind(of: "let", in: pieces) == .keyword)
        #expect(kind(of: "return", in: pieces) == .keyword)
        #expect(kind(of: "String", in: pieces) == .type)
        #expect(kind(of: "Int", in: pieces) == .type)
        #expect(kind(of: "0x1F", in: pieces) == .number)
        #expect(kind(of: "1_000", in: pieces) == .number)
        // Identifiers that contain keywords are plain.
        #expect(kind(of: "classify", in: pieces) == nil)
        #expect(kind(of: "letter", in: pieces) == nil)
        #expect(kind(of: "format", in: pieces) == nil)
        #expect(!pieces.contains { $0.text.contains("class") && $0.kind == .keyword })
    }

    @Test func swiftStringsEscapesAndInterpolation() {
        let pieces = highlight(#"let s = "say \"hi\" \(name["k"]) done" // it's "quoted""#, .swift)
        #expect(pieces.contains(Piece(#""say \"hi\" \("#, .string)))
        #expect(pieces.contains(Piece(#""k""#, .string)))
        #expect(pieces.contains(Piece(#") done""#, .string)))
        #expect(pieces.contains(Piece(#"// it's "quoted""#, .comment)))
    }

    @Test func swiftRawMultilineAttributesAndDirectives() {
        let code = """
            @MainActor final class A {
                #if DEBUG
                let raw = #"a "quoted" \\n"#
                let text = \"""
                    line "one"
                    \"""
                #endif
                var me: Self { .self }
            }
            """
        let pieces = highlight(code, .swift)
        #expect(kind(of: "@MainActor", in: pieces) == .attribute)
        #expect(kind(of: "#if", in: pieces) == .preprocessor)
        #expect(kind(of: "#endif", in: pieces) == .preprocessor)
        #expect(pieces.contains(Piece(##"#"a "quoted" \n"#"##, .string)))
        #expect(pieces.contains { $0.kind == .string && $0.text.hasPrefix("\"\"\"") && $0.text.contains("line \"one\"") })
        #expect(kind(of: "self", in: pieces) == .keyword)
        #expect(kind(of: "Self", in: pieces) == .keyword)
    }

    @Test func nestedAndUnterminatedComments() {
        let swift = highlight("/* outer /* inner */ still */ let x = 1", .swift)
        #expect(swift.first == Piece("/* outer /* inner */ still */", .comment))
        #expect(kind(of: "let", in: swift) == .keyword)

        let c = highlight("int x; /* never closed\nreturn 0;", .c)
        #expect(c.last == Piece("/* never closed\nreturn 0;", .comment))
    }

    @Test func unterminatedStringsRunToTheEndOfTheLine() {
        let swift = highlight("let s = \"open\nlet t = 2", .swift)
        #expect(swift.contains(Piece("\"open", .string)))
        #expect(kind(of: "let", in: swift) == .keyword)
        #expect(swift.filter { $0.text == "let" }.count == 2)

        let python = highlight("x = '''never closed\nimport os", .python)
        #expect(python.last == Piece("'''never closed\nimport os", .string))
    }

    @Test func cPreprocessorCharsAndNumbers() {
        let code = """
            #include <stdio.h>
            #define MAX 0xFFu
            int main(void) { char c = '\\''; double d = 1.5e-3f; return MAX; } // "x"
            """
        let pieces = highlight(code, .c)
        #expect(kind(of: "#include", in: pieces) == .preprocessor)
        #expect(kind(of: "<stdio.h>", in: pieces) == .string)
        #expect(kind(of: "#define", in: pieces) == .preprocessor)
        #expect(kind(of: "0xFFu", in: pieces) == .number)
        #expect(kind(of: "int", in: pieces) == .type)
        #expect(kind(of: "void", in: pieces) == .type)
        #expect(kind(of: "'\\''", in: pieces) == .string)
        #expect(kind(of: "1.5e-3f", in: pieces) == .number)
        #expect(kind(of: "return", in: pieces) == .keyword)
        #expect(kind(of: "MAX", in: pieces) == nil)
        #expect(kind(of: "// \"x\"", in: pieces) == .comment)
    }

    @Test func objectiveCDirectivesAndStrings() {
        let pieces = highlight("@interface Foo : NSObject\n@property NSString *name; // @\"no\"\n@end\nNSLog(@\"hi %@\", self);", .objectiveC)
        #expect(kind(of: "@interface", in: pieces) == .keyword)
        #expect(kind(of: "@end", in: pieces) == .keyword)
        #expect(kind(of: "NSObject", in: pieces) == .type)
        #expect(kind(of: "@\"hi %@\"", in: pieces) == .string)
        #expect(kind(of: "NSLog", in: pieces) == nil)
        #expect(kind(of: "self", in: pieces) == .keyword)
    }

    @Test func csharpVerbatimAndInterpolatedStrings() {
        let pieces = highlight(#"var p = @"C:\dir\""x"; var s = $"{{literal}} {count + 1} items"; Console.WriteLine(s);"#, .csharp)
        #expect(kind(of: #"@"C:\dir\""x""#, in: pieces) == .string)
        #expect(kind(of: "var", in: pieces) == .keyword)
        #expect(pieces.contains(Piece(#"$"{{literal}} {"#, .string)))
        #expect(kind(of: "1", in: pieces) == .number)
        #expect(kind(of: "Console", in: pieces) == .type)
        #expect(kind(of: "WriteLine", in: pieces) == nil)
    }

    @Test func goRawStringsAndCalls() {
        let pieces = highlight("package main\nfunc main() { s := `raw \"q\"`; fmt.Println(s); var e error }", .go)
        #expect(kind(of: "`raw \"q\"`", in: pieces) == .string)
        #expect(kind(of: "func", in: pieces) == .keyword)
        #expect(kind(of: "Println", in: pieces) == nil)
        #expect(kind(of: "error", in: pieces) == .type)
    }

    @Test func rustLifetimesCharsRawStringsMacrosAndAttributes() {
        let code = """
            #[derive(Debug, Clone)]
            struct S<'a> { name: &'a str, c: char }
            fn f() { let c = 'x'; let e = '\\n'; let r = r#"raw "quoted""#; println!("{}", c); }
            """
        let pieces = highlight(code, .rust)
        #expect(kind(of: "#[derive(Debug, Clone)]", in: pieces) == .attribute)
        #expect(kind(of: "'a", in: pieces) == .attribute)
        #expect(kind(of: "'x'", in: pieces) == .string)
        #expect(kind(of: "'\\n'", in: pieces) == .string)
        #expect(kind(of: ##"r#"raw "quoted""#"##, in: pieces) == .string)
        #expect(kind(of: "println!", in: pieces) == .preprocessor)
        #expect(kind(of: "str", in: pieces) == .type)
        #expect(kind(of: "fn", in: pieces) == .keyword)
    }

    // MARK: Scripting languages

    @Test func pythonStringsDecoratorsAndComments() {
        let code = """
            @app.route("/x")
            def handler(self, value: int) -> str:
                # don't "stop" here
                doc = \"\"\"Multi
                line\"\"\"
                return f"{value!r} {{braces}}" + rb'\\x00' + r"C:\\path"
            """
        let pieces = highlight(code, .python)
        #expect(kind(of: "@app.route", in: pieces) == .attribute)
        #expect(kind(of: "def", in: pieces) == .keyword)
        #expect(kind(of: "self", in: pieces) == .keyword)
        #expect(kind(of: "int", in: pieces) == .type)
        #expect(kind(of: "# don't \"stop\" here", in: pieces) == .comment)
        #expect(kind(of: "\"\"\"Multi\n    line\"\"\"", in: pieces) == .string)
        #expect(pieces.contains(Piece("f\"{", .string)))
        #expect(pieces.contains(Piece("} {{braces}}\"", .string)))
        #expect(kind(of: "rb'\\x00'", in: pieces) == .string)
        #expect(kind(of: "r\"C:\\path\"", in: pieces) == .string)
        #expect(kind(of: "return", in: pieces) == .keyword)
    }

    @Test func javascriptTemplatesRegexAndDivision() {
        let pieces = highlight("const re = /[\"/]+/g; const half = total / 2 / count; const t = `sum ${a + \"}\"} end`;", .javascript)
        #expect(kind(of: "/[\"/]+/g", in: pieces) == .string)
        #expect(kind(of: "const", in: pieces) == .keyword)
        #expect(kind(of: "2", in: pieces) == .number)
        #expect(!pieces.contains { $0.text.hasPrefix("/ 2") })
        #expect(pieces.contains(Piece("`sum ${", .string)))
        // The nested string and the rest of the template touch, so they merge into one run.
        #expect(pieces.contains(Piece("\"}\"} end`", .string)))
    }

    @Test func typescriptTypes() {
        let pieces = highlight("interface User { id: number; name: string }\nexport type Id = User[\"id\"]", .typescript)
        #expect(kind(of: "interface", in: pieces) == .keyword)
        #expect(kind(of: "number", in: pieces) == .type)
        #expect(kind(of: "string", in: pieces) == .type)
        #expect(kind(of: "User", in: pieces) == .type)
        #expect(kind(of: "type", in: pieces) == .keyword)
    }

    @Test func shellVariablesCommentsAndHeredocs() {
        let code = """
            #!/bin/bash
            NAME="world $USER ${HOME}/x"  # don't parse "this"
            echo "$#" '$NOT' $(date +%s) arg#1
            cat <<EOF
            It's a heredoc with 'quotes'
            EOF
            if [ -n "$NAME" ]; then exit 0; fi
            """
        let pieces = highlight(code, .shell)
        #expect(kind(of: "#!/bin/bash", in: pieces) == .comment)
        #expect(kind(of: "NAME", in: pieces) == .attribute)
        #expect(kind(of: "$USER", in: pieces) == .attribute)
        #expect(kind(of: "${HOME}", in: pieces) == .attribute)
        #expect(kind(of: "# don't parse \"this\"", in: pieces) == .comment)
        #expect(kind(of: "$#", in: pieces) == .attribute)
        #expect(kind(of: "'$NOT'", in: pieces) == .string)
        #expect(!pieces.contains { $0.text.hasPrefix("#1") })
        #expect(kind(of: "<<EOF", in: pieces) == .string)
        #expect(kind(of: "It's a heredoc with 'quotes'\nEOF", in: pieces) == .string)
        #expect(kind(of: "if", in: pieces) == .keyword)
        #expect(kind(of: "fi", in: pieces) == .keyword)
    }

    @Test func shellHereStringIsNotAHeredoc() {
        let pieces = highlight("tr a-z A-Z <<<EOF\necho it's\nEOF", .shell)
        #expect(!pieces.contains { $0.text.contains("echo") })
        #expect(kind(of: "'s\nEOF", in: pieces) == .string)
    }

    @Test func shellBackslashEscapesOutsideQuotes() {
        let pieces = highlight("grep \\\" file | cut -d\\\" -f2 # it's\necho \\# not a comment\nexit", .shell)
        #expect(!pieces.contains { $0.kind == .string })
        #expect(kind(of: "# it's", in: pieces) == .comment)
        #expect(!pieces.contains { $0.text.hasPrefix("# not") })
        #expect(kind(of: "exit", in: pieces) == .keyword)
    }

    @Test func perlQuoteLikeOperators() {
        let code = """
            die qq(Can't open "$file": $!) unless -e $file;
            my @w = qw[it's a list];
            (my $t = $s) =~ s/don't/do not/g;
            $x =~ tr{a-z}{A-Z};
            my %h = (s => 1, y => 2);
            my @parts = split /\\s*,\\s*/, $list;
            print 'done';
            """
        let pieces = highlight(code, .perl)
        #expect(kind(of: "qq(Can't open \"$file\": $!)", in: pieces) == .string)
        #expect(kind(of: "unless", in: pieces) == .keyword)
        #expect(kind(of: "qw[it's a list]", in: pieces) == .string)
        #expect(kind(of: "s/don't/do not/g", in: pieces) == .string)
        #expect(kind(of: "tr{a-z}{A-Z}", in: pieces) == .string)
        #expect(!pieces.contains { $0.text.hasPrefix("s =>") || $0.text.hasPrefix("y =>") })
        #expect(kind(of: "/\\s*,\\s*/", in: pieces) == .string)
        #expect(kind(of: "'done'", in: pieces) == .string)
    }

    @Test func rubySymbolsInterpolationAndHeredocs() {
        let code = """
            def empty?(items) = items.nil? || items.empty?
            puts "Hi #{user[:name]}", :sym, @count, $stdout
            sql = <<~SQL
              SELECT 'x'
            SQL
            """
        let pieces = highlight(code, .ruby)
        #expect(kind(of: "def", in: pieces) == .keyword)
        #expect(kind(of: "empty?", in: pieces) == nil)
        #expect(pieces.contains(Piece("\"Hi #{", .string)))
        #expect(kind(of: ":name", in: pieces) == .attribute)
        #expect(kind(of: ":sym", in: pieces) == .attribute)
        #expect(kind(of: "@count", in: pieces) == .attribute)
        #expect(kind(of: "$stdout", in: pieces) == .attribute)
        #expect(kind(of: "  SELECT 'x'\nSQL", in: pieces) == .string)
    }

    @Test func phpTemplatesAndSnippets() {
        let template = highlight("<p class=\"a\"><?php echo $name; // hi ?></p>", .php)
        #expect(kind(of: "p", in: template) == .tag)
        #expect(kind(of: "<?php", in: template) == .preprocessor)
        #expect(kind(of: "echo", in: template) == .keyword)
        #expect(kind(of: "$name", in: template) == .attribute)
        #expect(kind(of: "?>", in: template) == .preprocessor)

        let snippet = highlight("function greet($who) { return \"Hello $who\"; }", .php)
        #expect(kind(of: "function", in: snippet) == .keyword)
        #expect(kind(of: "$who", in: snippet) == .attribute)
        #expect(snippet.contains(Piece("\"Hello ", .string)))
    }

    @Test func sqlIsCaseInsensitiveWithDoubledQuotes() {
        let pieces = highlight("SELECT name FROM users WHERE note = 'it''s' -- don't\nselect Count(*) from t; CREATE TABLE x (id INTEGER)", .sql)
        #expect(kind(of: "SELECT", in: pieces) == .keyword)
        #expect(kind(of: "select", in: pieces) == .keyword)
        #expect(kind(of: "FROM", in: pieces) == .keyword)
        #expect(kind(of: "'it''s'", in: pieces) == .string)
        #expect(kind(of: "-- don't", in: pieces) == .comment)
        #expect(kind(of: "INTEGER", in: pieces) == .type)
        #expect(kind(of: "name", in: pieces) == nil)
    }

    @Test func luaLongBracketsAndPerlPod() {
        let lua = highlight("--[==[ block\ncomment ]==]\nlocal s = [[long \"string\"]] -- tail", .lua)
        #expect(kind(of: "--[==[ block\ncomment ]==]", in: lua) == .comment)
        #expect(kind(of: "[[long \"string\"]]", in: lua) == .string)
        #expect(kind(of: "local", in: lua) == .keyword)
        #expect(kind(of: "-- tail", in: lua) == .comment)

        let perl = highlight("my $x = 1;\n=pod\nIt's docs\n=cut\nprint \"$x @list\\n\";", .perl)
        #expect(kind(of: "my", in: perl) == .keyword)
        #expect(kind(of: "=pod\nIt's docs\n=cut", in: perl) == .comment)
        #expect(kind(of: "$x", in: perl) == .attribute)
        #expect(kind(of: "@list", in: perl) == .attribute)
    }

    @Test func dockerfileAndMakefile() {
        let docker = highlight("FROM swift:6 AS build\n# comment\nRUN apt-get update && \\\n    echo from $HOME\nENV MODE=release", .dockerfile)
        #expect(kind(of: "FROM", in: docker) == .keyword)
        #expect(kind(of: "AS", in: docker) == .keyword)
        #expect(kind(of: "RUN", in: docker) == .keyword)
        #expect(kind(of: "# comment", in: docker) == .comment)
        #expect(kind(of: "from", in: docker) == nil)
        #expect(kind(of: "$HOME", in: docker) == .attribute)
        #expect(kind(of: "MODE", in: docker) == .attribute)

        let make = highlight("CC := clang\n.PHONY: all\nall: $(OBJ)\n\t$(CC) -o $@ $^ # link\nifeq ($(OS),Darwin)\nendif", .makefile)
        #expect(kind(of: "CC", in: make) == .attribute)
        #expect(kind(of: ".PHONY", in: make) == .tag)
        #expect(kind(of: "all", in: make) == .tag)
        #expect(kind(of: "$(OBJ)", in: make) == .attribute)
        #expect(kind(of: "$@", in: make) == .attribute)
        #expect(kind(of: "# link", in: make) == .comment)
        #expect(kind(of: "ifeq", in: make) == .keyword)
    }

    // MARK: Data, markup and diffs

    @Test func jsonKeysAndValues() {
        let pieces = highlight(#"{"name": "Rastro", "tags": ["a", "b:c"], "n": -1.5e3, "ok": true, "none": null, "nested" : {"k": 0}}"#, .json)
        #expect(kind(of: #""name""#, in: pieces) == .attribute)
        #expect(kind(of: #""Rastro""#, in: pieces) == .string)
        #expect(kind(of: #""b:c""#, in: pieces) == .string)
        #expect(kind(of: "-1.5e3", in: pieces) == .number)
        #expect(kind(of: "true", in: pieces) == .keyword)
        #expect(kind(of: "null", in: pieces) == .keyword)
        #expect(kind(of: #""nested""#, in: pieces) == .attribute)
        #expect(kind(of: "0", in: pieces) == .number)
    }

    @Test func jsonWithCommentsAndEscapedQuotes() {
        let pieces = highlight("{\n  // comment\n  \"a\\\"b\": \"x\\\\\", /* block */ \"c\": 1\n}", .json)
        #expect(kind(of: "// comment", in: pieces) == .comment)
        #expect(kind(of: "\"a\\\"b\"", in: pieces) == .attribute)
        #expect(kind(of: "\"x\\\\\"", in: pieces) == .string)
        #expect(kind(of: "/* block */", in: pieces) == .comment)
    }

    @Test func yamlKeysScalarsAndBlockScalars() {
        let code = """
            ---
            name: CI # pipeline
            on: [push, pull_request]
            url: https://example.com/a#b
            jobs:
              build:
                runs-on: macos-15
                retries: 3
                enabled: yes
                steps:
                  - name: "Test: all"
                    run: |
                      echo "key: value" # not a comment
                      it's fine
                    shell: bash
            anchor: &base {a: 1}
            """
        let pieces = highlight(code, .yaml)
        #expect(kind(of: "---", in: pieces) == .preprocessor)
        #expect(kind(of: "name", in: pieces) == .attribute)
        #expect(kind(of: "# pipeline", in: pieces) == .comment)
        #expect(kind(of: "on", in: pieces) == .attribute)
        #expect(kind(of: "url", in: pieces) == .attribute)
        #expect(!pieces.contains { $0.kind == .comment && $0.text.hasPrefix("#b") })
        #expect(kind(of: "runs-on", in: pieces) == .attribute)
        #expect(kind(of: "3", in: pieces) == .number)
        #expect(kind(of: "yes", in: pieces) == .keyword)
        #expect(kind(of: "\"Test: all\"", in: pieces) == .string)
        #expect(kind(of: "echo \"key: value\" # not a comment", in: pieces) == .string)
        #expect(kind(of: "it's fine", in: pieces) == .string)
        #expect(kind(of: "shell", in: pieces) == .attribute)
        #expect(kind(of: "&base", in: pieces) == .type)
        #expect(kind(of: "a", in: pieces) == .attribute)
    }

    @Test func tomlAndIni() {
        let toml = highlight("""
            # comment
            [package]
            name = "rastro" # trailing
            version = 1.2
            date = 1979-05-27T07:32:00Z
            [[bin]]
            deps = [
              "a",
              2,
            ]
            point = { x = 1, y = true }
            """, .toml)
        #expect(kind(of: "# comment", in: toml) == .comment)
        #expect(kind(of: "[package]", in: toml) == .tag)
        #expect(kind(of: "[[bin]]", in: toml) == .tag)
        #expect(kind(of: "name", in: toml) == .attribute)
        #expect(kind(of: "\"rastro\"", in: toml) == .string)
        #expect(kind(of: "# trailing", in: toml) == .comment)
        #expect(kind(of: "1.2", in: toml) == .number)
        #expect(kind(of: "1979-05-27T07:32:00Z", in: toml) == .number)
        #expect(kind(of: "\"a\"", in: toml) == .string)
        #expect(kind(of: "2", in: toml) == .number)
        #expect(kind(of: "x", in: toml) == .attribute)
        #expect(kind(of: "true", in: toml) == .keyword)

        let ini = highlight("; comment\n[remote \"origin\"]\n\turl = git@example.com:a/b.git\n\tfetch: 42 ; note", .ini)
        #expect(kind(of: "; comment", in: ini) == .comment)
        #expect(kind(of: "[remote \"origin\"]", in: ini) == .tag)
        #expect(kind(of: "url", in: ini) == .attribute)
        #expect(kind(of: "fetch", in: ini) == .attribute)
        #expect(kind(of: "42", in: ini) == .number)
        #expect(kind(of: "; note", in: ini) == .comment)
    }

    @Test func htmlTagsAttributesCommentsAndEmbeddedCode() {
        let code = """
            <!DOCTYPE html>
            <!-- a "comment" -->
            <div class="box" data-x='1' hidden>Don't <b>panic</b></div>
            <script>if (a < b) { alert("</div>"); }</script>
            <style>.box { color: #fff; margin: 0 4px; }</style>
            """
        let pieces = highlight(code, .html)
        #expect(kind(of: "<!DOCTYPE html>", in: pieces) == .preprocessor)
        #expect(kind(of: "<!-- a \"comment\" -->", in: pieces) == .comment)
        #expect(kind(of: "div", in: pieces) == .tag)
        #expect(kind(of: "class", in: pieces) == .attribute)
        #expect(kind(of: "\"box\"", in: pieces) == .string)
        #expect(kind(of: "'1'", in: pieces) == .string)
        #expect(kind(of: "hidden", in: pieces) == .attribute)
        #expect(!pieces.contains { $0.text.contains("Don't") })
        #expect(kind(of: "if", in: pieces) == .keyword)
        #expect(kind(of: "\"</div>\"", in: pieces) == .string)
        #expect(kind(of: ".box", in: pieces) == .type)
        #expect(kind(of: "color", in: pieces) == .attribute)
        #expect(kind(of: "#fff", in: pieces) == .number)
        #expect(kind(of: "4px", in: pieces) == .number)
        #expect(pieces.filter { $0.text == "script" && $0.kind == .tag }.count == 2)
    }

    @Test func xmlProcessingInstructionsAndCDATA() {
        let pieces = highlight("<?xml version=\"1.0\"?>\n<plist><key>A</key><![CDATA[<raw>]]><x:y a:b=\"c\"/></plist>", .xml)
        #expect(kind(of: "<?xml version=\"1.0\"?>", in: pieces) == .preprocessor)
        #expect(kind(of: "plist", in: pieces) == .tag)
        #expect(kind(of: "<![CDATA[<raw>]]>", in: pieces) == .string)
        #expect(kind(of: "x:y", in: pieces) == .tag)
        #expect(kind(of: "a:b", in: pieces) == .attribute)
    }

    @Test func cssSelectorsPropertiesAndNesting() {
        let code = """
            @media (min-width: 600px) {
              nav > a.active:hover, #main::before { background: url(img/a.png) no-repeat; width: calc(100% - 2rem) !important; }
            }
            .card { color: red; &:focus { outline: none; } }
            /* note */
            """
        let pieces = highlight(code, .css)
        #expect(kind(of: "@media", in: pieces) == .keyword)
        #expect(kind(of: "600px", in: pieces) == .number)
        #expect(kind(of: "nav", in: pieces) == .tag)
        #expect(kind(of: ".active", in: pieces) == .type)
        #expect(kind(of: ":hover", in: pieces) == .keyword)
        #expect(kind(of: "#main", in: pieces) == .type)
        #expect(kind(of: "background", in: pieces) == .attribute)
        #expect(kind(of: "img/a.png", in: pieces) == .string)
        #expect(kind(of: "100%", in: pieces) == .number)
        #expect(kind(of: "!important", in: pieces) == .keyword)
        #expect(kind(of: "color", in: pieces) == .attribute)
        #expect(kind(of: ":focus", in: pieces) == .keyword)
        #expect(kind(of: "outline", in: pieces) == .attribute)
        #expect(kind(of: "/* note */", in: pieces) == .comment)
    }

    @Test func diffLinesAndHeaders() {
        let code = """
            diff --git a/f.sql b/f.sql
            index 83db48f..bf269f4 100644
            --- a/f.sql
            +++ b/f.sql
            @@ -1,3 +1,3 @@
             SELECT 1;
            --- old comment
            +++ new comment
             END;
            """
        let pieces = highlight(code, .diff)
        #expect(kind(of: "diff --git a/f.sql b/f.sql", in: pieces) == .comment)
        #expect(kind(of: "--- a/f.sql", in: pieces) == .comment)
        #expect(kind(of: "+++ b/f.sql", in: pieces) == .comment)
        #expect(kind(of: "@@ -1,3 +1,3 @@", in: pieces) == .preprocessor)
        #expect(kind(of: "--- old comment", in: pieces) == .deleted)
        #expect(kind(of: "+++ new comment", in: pieces) == .inserted)
        #expect(kind(of: " SELECT 1;", in: pieces) == nil)

        let snippet = highlight("- removed\n+ added\n  same", .diff)
        #expect(snippet == [Piece("- removed", .deleted), Piece("+ added", .inserted)])
    }

    // MARK: Ranges and limits

    @Test func rangesAreUTF16WithEmojiAndCJKBeforeTokens() {
        let code = "// 👋🏽 日本語\nlet 名前 = \"😀\" + \"x\"; let n = 42"
        let tokens = SyntaxHighlighter.tokens(in: code, language: .swift)
        let string = code as NSString
        let pieces = tokens.map { Piece(string.substring(with: $0.range), $0.kind) }
        #expect(pieces.contains(Piece("// 👋🏽 日本語", .comment)))
        #expect(pieces.contains(Piece("\"😀\"", .string)))
        #expect(pieces.contains(Piece("\"x\"", .string)))
        #expect(pieces.contains(Piece("42", .number)))
        #expect(kind(of: "名前", in: pieces) == nil)
        #expect(tokens.last?.range == NSRange(location: string.length - 2, length: 2))
    }

    @Test func tokensAreSortedAndNonOverlappingForEveryLanguage() {
        let samples = [
            "let x = \"a\\(b(\"c\")\") /* c */ // d\n#if X\n@attr func f() {}",
            "<a href=\"x\">'</a><!-- <b> --><script>var s = '<'</script>",
            "{\"k\": [1, 2, {\"n\": null}], 'x': \"\\u00e9\"}",
            "key: value\n- item: |\n    text\n# c\n[a, {b: c}]",
            "[s]\nk = \"v\"\n#c\n;d\na = [1,\n2]",
            "+added\n-removed\n@@ -1 +1 @@\n context",
            "\"unterminated\n'also\n`and\n/* never\n<!-- never\n<<EOF\nbody",
            "$a ${b} $(c) @d %e #{f} \\(g) {h} {{i}} `j` 'k' \"l\" r#\"m\"# R\"(n)\" [[o]] =begin\n=end",
            "0x1p-3 1e+ 0b 0o7 .5 5. 1..2 1_000_000u64 1e10 0xAG",
            String(repeating: "\"\\", count: 50) + String(repeating: "\\(", count: 100) + String(repeating: "${", count: 100),
            "👋🏽\"日本\"'語'#\u{0}\u{1}\r\n\r\t\u{FEFF}\u{2028}",
        ]
        for language in SyntaxLanguage.allCases {
            for sample in samples {
                let tokens = SyntaxHighlighter.tokens(in: sample, language: language)
                #expect(isOrdered(tokens, length: (sample as NSString).length), "\(language) \(sample.debugDescription)")
            }
        }
    }

    @Test func randomInputNeverBreaksTheInvariants() {
        var generator = SystemRandomNumberGenerator()
        let alphabet = Array("abcXYZ019_ \t\n\r\"'`\\/*#$@%{}()[]<>=:;,.!?-+|&~^😀日")
        for language in SyntaxLanguage.allCases {
            for _ in 0..<20 {
                let length = Int.random(in: 0..<400, using: &generator)
                let sample = String((0..<length).map { _ in alphabet.randomElement(using: &generator)! })
                let tokens = SyntaxHighlighter.tokens(in: sample, language: language)
                #expect(isOrdered(tokens, length: (sample as NSString).length), "\(language) \(sample.debugDescription)")
            }
        }
    }

    /// Inputs that would be quadratic if a failed lookahead were retried at every position.
    @Test(arguments: [
        ("${", SyntaxLanguage.shell), ("\"${", .shell), ("$(", .makefile), ("=/", .javascript), ("(/[", .ruby),
        ("#[", .rust), ("\\(\"", .swift), ("<a b='", .html), ("a:", .css), ("{a", .css), ("<<A ", .shell),
        ("'", .rust), ("r#", .rust), ("@", .python), ("- [", .yaml), ("k = [", .toml), ("@@ -1 +1 @@\n", .diff),
    ] as [(String, SyntaxLanguage)])
    func pathologicalLinesStayFast(piece: String, language: SyntaxLanguage) {
        let line = String(repeating: piece, count: 256 * 1024 / piece.utf16.count)
        let clock = ContinuousClock()
        var tokens: [SyntaxToken] = []
        let elapsed = clock.measure { tokens = SyntaxHighlighter.tokens(in: line, language: language) }
        #expect(isOrdered(tokens, length: (line as NSString).length))
        #expect(elapsed < .seconds(2), "\(language) \(piece.debugDescription) took \(elapsed)")
    }

    @Test func overLimitTextIsNotHighlighted() {
        let line = "let x = \"value\" // comment\n"
        let big = String(repeating: line, count: SyntaxHighlighter.maximumLength / line.utf16.count + 1)
        #expect(big.utf16.count > SyntaxHighlighter.maximumLength)
        #expect(SyntaxHighlighter.tokens(in: big, language: .swift).isEmpty)
        #expect(!SyntaxHighlighter.tokens(in: line, language: .swift).isEmpty)
        #expect(SyntaxHighlighter.tokens(in: "", language: .swift).isEmpty)
    }

    @Test func cancelledTaskReturnsNoTokens() async {
        let code = String(repeating: "let x = 1 // c\n", count: 10_000)
        let tokens = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return SyntaxHighlighter.tokens(in: code, language: .swift)
        }.value
        #expect(tokens.isEmpty)
    }
}

@MainActor
struct SyntaxThemeTests {
    @Test func attributedStringKeepsTheCodeAndColorsTokens() throws {
        let code = "let 名前 = \"😀\" // done\n"
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let attributed = SyntaxTheme.attributedString(code, language: .swift, font: font)
        #expect(attributed.string == code)
        let keywordColor = attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(keywordColor == SyntaxTheme.color(for: .keyword))
        let plain = attributed.attribute(.foregroundColor, at: 4, effectiveRange: nil) as? NSColor
        #expect(plain == NSColor.textColor)
        let commentStart = (code as NSString).range(of: "//").location
        #expect(attributed.attribute(.foregroundColor, at: commentStart, effectiveRange: nil) as? NSColor == SyntaxTheme.color(for: .comment))
        #expect(attributed.attribute(.font, at: commentStart, effectiveRange: nil) as? NSFont == font)

        let unhighlighted = SyntaxTheme.attributedString(code, language: nil, font: font)
        #expect(unhighlighted.string == code)
        var range = NSRange()
        let color = unhighlighted.attribute(.foregroundColor, at: 0, effectiveRange: &range) as? NSColor
        #expect(color == NSColor.textColor)
        #expect(range.length == (code as NSString).length)
    }

    @Test(arguments: [false, true])
    func colorsKeepReadableContrast(dark: Bool) throws {
        let appearanceName: NSAppearance.Name = dark ? .darkAqua : .aqua
        let appearance = try #require(NSAppearance(named: appearanceName))
        let kinds: [SyntaxKind] = [.keyword, .type, .string, .number, .comment, .attribute, .tag, .preprocessor, .inserted, .deleted]
        appearance.performAsCurrentDrawingAppearance {
            guard let background = NSColor.textBackgroundColor.usingColorSpace(.sRGB) else {
                Issue.record("background has no sRGB form")
                return
            }
            var seen = Set<String>()
            for kind in kinds {
                guard let color = SyntaxTheme.color(for: kind).usingColorSpace(.sRGB) else {
                    Issue.record("\(kind) has no sRGB form")
                    continue
                }
                let ratio = contrast(color, background)
                #expect(ratio >= 4.5, "\(kind) is \(ratio):1 in \(appearanceName.rawValue)")
                seen.insert(String(format: "%.3f %.3f %.3f", color.redComponent, color.greenComponent, color.blueComponent))
            }
            #expect(seen.count == kinds.count, "every kind has its own color")
        }
    }

    private func contrast(_ a: NSColor, _ b: NSColor) -> Double {
        func luminance(_ color: NSColor) -> Double {
            func channel(_ value: CGFloat) -> Double {
                let v = Double(value)
                return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(color.redComponent) + 0.7152 * channel(color.greenComponent) + 0.0722 * channel(color.blueComponent)
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
