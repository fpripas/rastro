import Foundation

/// ASCII code units the scanners compare against.
enum ASCII {
    static let tab: UInt16 = 0x09
    static let lf: UInt16 = 0x0A
    static let vt: UInt16 = 0x0B
    static let ff: UInt16 = 0x0C
    static let cr: UInt16 = 0x0D
    static let space: UInt16 = 0x20
    static let bang: UInt16 = 0x21
    static let quote: UInt16 = 0x22
    static let hash: UInt16 = 0x23
    static let dollar: UInt16 = 0x24
    static let percent: UInt16 = 0x25
    static let amp: UInt16 = 0x26
    static let apostrophe: UInt16 = 0x27
    static let lparen: UInt16 = 0x28
    static let rparen: UInt16 = 0x29
    static let star: UInt16 = 0x2A
    static let plus: UInt16 = 0x2B
    static let comma: UInt16 = 0x2C
    static let minus: UInt16 = 0x2D
    static let dot: UInt16 = 0x2E
    static let slash: UInt16 = 0x2F
    static let zero: UInt16 = 0x30
    static let eight: UInt16 = 0x38
    static let nine: UInt16 = 0x39
    static let colon: UInt16 = 0x3A
    static let semicolon: UInt16 = 0x3B
    static let lt: UInt16 = 0x3C
    static let equal: UInt16 = 0x3D
    static let gt: UInt16 = 0x3E
    static let question: UInt16 = 0x3F
    static let at: UInt16 = 0x40
    static let upperL: UInt16 = 0x4C
    static let upperR: UInt16 = 0x52
    static let upperU: UInt16 = 0x55
    static let lbracket: UInt16 = 0x5B
    static let backslash: UInt16 = 0x5C
    static let rbracket: UInt16 = 0x5D
    static let underscore: UInt16 = 0x5F
    static let backtick: UInt16 = 0x60
    static let lowerB: UInt16 = 0x62
    static let lowerC: UInt16 = 0x63
    static let lowerR: UInt16 = 0x72
    static let lowerU: UInt16 = 0x75
    static let lbrace: UInt16 = 0x7B
    static let pipe: UInt16 = 0x7C
    static let rbrace: UInt16 = 0x7D
    static let tilde: UInt16 = 0x7E

    static func units(_ text: String) -> [UInt16] { Array(text.utf16) }
    static func unit(_ character: Character) -> UInt16 { character.utf16.first ?? 0 }
}

/// Keywords packed 7 bits per ASCII unit into two words, so lookups never build a String.
/// Identifiers longer than 18 units or containing non-ASCII are never keywords.
struct KeywordTable: Sendable {
    private struct Key: Hashable, Sendable {
        let low: UInt64
        let high: UInt64
    }

    private var table: [Key: SyntaxKind] = [:]
    private(set) var foldsCase = false

    init(foldsCase: Bool = false) {
        self.foldsCase = foldsCase
    }

    var isEmpty: Bool { table.isEmpty }

    mutating func add(_ words: String, as kind: SyntaxKind) {
        for word in words.split(whereSeparator: \.isWhitespace) {
            let units = Array(word.utf16)
            if let key = units.withUnsafeBufferPointer({ Self.key($0, 0, $0.count, foldsCase) }) {
                table[key] = kind
            }
        }
    }

    func lookup(_ buffer: UnsafeBufferPointer<UInt16>, _ start: Int, _ end: Int) -> SyntaxKind? {
        guard !table.isEmpty, let key = Self.key(buffer, start, end, foldsCase) else { return nil }
        return table[key]
    }

    private static func key(_ buffer: UnsafeBufferPointer<UInt16>, _ start: Int, _ end: Int, _ foldsCase: Bool) -> Key? {
        let count = end - start
        guard count > 0, count <= 18 else { return nil }
        var low: UInt64 = 0, high: UInt64 = 0
        for index in start..<end {
            var unit = buffer[index]
            guard unit < 0x80 else { return nil }
            if foldsCase, unit >= 0x41, unit <= 0x5A { unit |= 0x20 }
            if index - start < 9 {
                low = low << 7 | UInt64(unit)
            } else {
                high = high << 7 | UInt64(unit)
            }
        }
        return Key(low: low, high: high)
    }
}

/// How one language is scanned. Grammars are plain data shared by every scan.
struct SyntaxGrammar: Sendable {
    enum Family: Sendable { case code, markup, css, json, yaml, ini, toml, diff }
    enum HashStyle: Sendable { case none, preprocessor, swift, bracketAttribute }
    enum TypeStyle: Sendable {
        case none
        /// Any identifier starting with an uppercase letter (Swift: `URL`, `T`).
        case capitalized
        /// Uppercase first and some lowercase, or a single letter, so `MAX_SIZE` stays a constant.
        case capitalizedWords
    }
    enum HeredocStyle: Sendable { case none, shell, script }
    enum AssignmentStyle: Sendable {
        case none
        /// `NAME=value` with no space (shell).
        case immediate
        /// `NAME = value`, `NAME := value` at the start of a line (make).
        case lineStart
        /// `name = value` anywhere (HCL).
        case spaced
    }
    enum LineBlockStyle: Sendable { case none, perlPod, rubyBegin }

    enum Escape: Sendable, Equatable {
        case none
        case backslash
        /// The closing delimiter written twice (SQL `''`, C# verbatim `""`).
        case doubled
        case unit(UInt16)
    }

    struct StringRule: Sendable {
        let close: [UInt16]
        let escape: Escape
        let multiline: Bool
        /// Opens embedded code, e.g. `\(` in Swift or `${` in JavaScript templates.
        let codeOpen: [UInt16]
        let codeClose: UInt16
        /// `{{` and `}}` are literal braces (Python f-strings, C# `$""`).
        let bracesDoubled: Bool
        /// `$name` and `${name}` are variables (shell, PHP, Kotlin).
        let variables: Bool
    }

    struct Rule: Sendable {
        enum Kind: Sendable {
            case lineComment
            case blockComment(close: [UInt16], nests: Bool)
            case string(StringRule)
        }

        let open: [UInt16]
        let kind: Kind
        let needsWordBoundary: Bool
    }

    static let identifierStart: UInt8 = 1
    static let identifierContinue: UInt8 = 2
    static let digit: UInt8 = 4
    static let hasRules: UInt8 = 8

    var family: Family
    var keywords = KeywordTable()
    /// Keywords that still count after a `.` (`.self`, `.init`).
    var memberKeywords = KeywordTable()
    /// Words that are keywords only as a line's first word (Dockerfile instructions).
    var lineStartKeywords = KeywordTable()
    var typeStyle: TypeStyle = .none
    /// `Println(` and `WriteLine(` are calls, not types (Go, C#).
    var callsAreNotTypes = false
    /// The kind of `@name` (attributes, decorators, Objective-C directives).
    var atSign: SyntaxKind?
    var hashStyle: HashStyle = .none
    /// Units that start a variable in code (`$name`, `@array`).
    var sigils: [UInt16] = []
    /// Units that start a variable inside strings that interpolate variables.
    var stringSigils: [UInt16] = []
    /// Units that form a special variable after a `$` sigil (`$?`, `$@`, `$1`).
    var sigilSpecials: [UInt16] = []
    /// `$(NAME)` is a variable (make), not command substitution (shell).
    var makeVariables = false
    var regexLiterals = false
    var backtickIdentifiers = false
    var heredocs: HeredocStyle = .none
    /// Char literals versus lifetimes, `r#"raw"#` strings and `macro!` calls.
    var rustLiterals = false
    var cppRawStrings = false
    var luaLongBrackets = false
    var lineBlocks: LineBlockStyle = .none
    var rubySymbols = false
    /// Ruby method names may end in `?` or `!`.
    var trailingPunctuation = false
    var assignments: AssignmentStyle = .none
    var makeTargets = false
    /// Escapes the next unit outside strings (`\"` in shell, a backtick in PowerShell); 0 for none.
    var codeEscape: UInt16 = 0
    /// Perl `q(…)`, `qq{…}`, `qw[…]`, `m/…/`, `s/…/…/`, `tr/…/…/`.
    var perlQuoteLike = false

    private(set) var dispatch: [[Rule]] = Array(repeating: [], count: 128)
    private(set) var classes: [UInt8] = SyntaxGrammar.baseClasses

    init(_ family: Family) {
        self.family = family
    }

    private static let baseClasses: [UInt8] = (0..<128).map { value in
        switch value {
        case 0x41...0x5A, 0x61...0x7A, 0x5F: identifierStart | identifierContinue
        case 0x30...0x39: identifierContinue | digit
        default: 0
        }
    }

    // MARK: Building

    mutating func keywords(_ words: String) { keywords.add(words, as: .keyword) }
    mutating func types(_ words: String) { keywords.add(words, as: .type) }

    mutating func caseInsensitiveKeywords(_ words: String, types: String = "") {
        keywords = KeywordTable(foldsCase: true)
        keywords.add(words, as: .keyword)
        keywords.add(types, as: .type)
    }

    mutating func identifierCharacters(start: String = "", continuing: String = "") {
        for unit in start.utf16 where unit < 128 { classes[Int(unit)] |= Self.identifierStart | Self.identifierContinue }
        for unit in continuing.utf16 where unit < 128 { classes[Int(unit)] |= Self.identifierContinue }
    }

    mutating func lineComment(_ open: String, wordBoundary: Bool = false) {
        add(Rule(open: ASCII.units(open), kind: .lineComment, needsWordBoundary: wordBoundary))
    }

    mutating func blockComment(_ open: String, _ close: String, nests: Bool = false) {
        add(Rule(open: ASCII.units(open), kind: .blockComment(close: ASCII.units(close), nests: nests), needsWordBoundary: false))
    }

    mutating func string(_ open: String, _ close: String? = nil, escape: Escape = .backslash, multiline: Bool = false,
                         code: String = "", codeClose: Character = ")", bracesDoubled: Bool = false, variables: Bool = false) {
        let quote = close ?? String(open.drop { !"\"'`".contains($0) })
        let rule = StringRule(close: ASCII.units(quote), escape: escape, multiline: multiline, codeOpen: ASCII.units(code),
                              codeClose: ASCII.unit(codeClose), bracesDoubled: bracesDoubled, variables: variables)
        add(Rule(open: ASCII.units(open), kind: .string(rule), needsWordBoundary: false))
    }

    private mutating func add(_ rule: Rule) {
        guard let first = rule.open.first, first < 128 else { return }
        dispatch[Int(first)].append(rule)
        // Longest opening first, so `"""` wins over `"` and `--[[` over `--`.
        dispatch[Int(first)].sort { $0.open.count > $1.open.count }
        classes[Int(first)] |= Self.hasRules
    }
}

extension SyntaxGrammar {
    static func grammar(for language: SyntaxLanguage) -> SyntaxGrammar {
        switch language {
        case .swift: swift
        case .c: c
        case .cpp: cpp
        case .objectiveC: objectiveC
        case .csharp: csharp
        case .java: java
        case .kotlin: kotlin
        case .scala: scala
        case .groovy: groovy
        case .dart: dart
        case .go: go
        case .rust: rust
        case .javascript: javascript
        case .typescript: typescript
        case .python: python
        case .ruby: ruby
        case .php: php
        case .perl: perl
        case .lua: lua
        case .shell: shell
        case .powershell: powershell
        case .sql: sql
        case .json: json
        case .yaml: yaml
        case .toml: toml
        case .ini: ini
        case .xml, .html: markup
        case .css: css
        case .protobuf: protobuf
        case .hcl: hcl
        case .dockerfile: dockerfile
        case .makefile: makefile
        case .diff: diff
        }
    }

    // MARK: Formats with their own scanners

    static let json = SyntaxGrammar(.json)
    static let yaml = SyntaxGrammar(.yaml)
    static let toml = SyntaxGrammar(.toml)
    static let ini = SyntaxGrammar(.ini)
    static let markup = SyntaxGrammar(.markup)
    static let css = SyntaxGrammar(.css)
    static let diff = SyntaxGrammar(.diff)

    // MARK: C family

    private static let cKeywords = """
        auto break case const continue default do else enum extern for goto if inline register restrict return \
        sizeof static struct switch typedef union volatile while _Alignas _Alignof _Atomic _Generic _Noreturn \
        _Static_assert _Thread_local alignas alignof static_assert thread_local typeof constexpr true false nullptr NULL
        """
    private static let cTypes = """
        char double float int long short signed unsigned void bool _Bool _Complex size_t ssize_t ptrdiff_t \
        intptr_t uintptr_t int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t wchar_t char16_t char32_t off_t FILE
        """
    private static let cppKeywords = """
        and and_eq asm bitand bitor catch class compl concept const_cast consteval constinit co_await co_return \
        co_yield decltype delete dynamic_cast explicit export friend mutable namespace new noexcept not not_eq \
        operator or or_eq private protected public reinterpret_cast requires static_cast template this throw try \
        typeid typename using virtual xor xor_eq override final import module
        """

    private static func cFamily() -> SyntaxGrammar {
        var g = SyntaxGrammar(.code)
        g.lineComment("//")
        g.blockComment("/*", "*/")
        for prefix in ["", "L", "u", "U", "u8"] {
            g.string(prefix + "\"")
            g.string(prefix + "'")
        }
        g.keywords(cKeywords)
        g.types(cTypes)
        g.hashStyle = .preprocessor
        g.typeStyle = .capitalizedWords
        g.callsAreNotTypes = true
        return g
    }

    static let c = cFamily()

    static let cpp: SyntaxGrammar = {
        var g = cFamily()
        g.keywords(cppKeywords)
        g.types("char8_t")
        g.cppRawStrings = true
        return g
    }()

    /// Objective-C and Objective-C++; also used for `.h` headers, so it knows C++ keywords too.
    static let objectiveC: SyntaxGrammar = {
        var g = cFamily()
        g.keywords(cppKeywords)
        g.keywords("self super nil Nil YES NO in out inout bycopy byref oneway __weak __strong __block __unsafe_unretained __bridge __bridge_transfer __bridge_retained __kindof _Nonnull _Nullable nonnull nullable")
        g.types("id SEL BOOL IMP Class instancetype char8_t")
        g.string("@\"")
        g.atSign = .keyword
        g.cppRawStrings = true
        return g
    }()

    static let csharp: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("//")
        g.blockComment("/*", "*/")
        g.string("\"")
        g.string("'")
        g.string("\"\"\"", multiline: true)
        g.string("@\"", escape: .doubled, multiline: true)
        g.string("$\"", code: "{", codeClose: "}", bracesDoubled: true)
        g.string("$@\"", escape: .doubled, multiline: true, code: "{", codeClose: "}", bracesDoubled: true)
        g.string("@$\"", escape: .doubled, multiline: true, code: "{", codeClose: "}", bracesDoubled: true)
        g.keywords("""
            abstract as base break case catch checked class const continue default delegate do else enum event \
            explicit extern false finally fixed for foreach goto if implicit in interface internal is lock namespace \
            new null operator out override params private protected public readonly ref return sealed sizeof \
            stackalloc static struct switch this throw true try typeof unchecked unsafe using virtual volatile while \
            async await get set init value var when where with yield record required partial nameof global \
            from select group into orderby join let on equals by ascending descending scoped file
            """)
        g.types("bool byte char decimal double float int long object sbyte short string uint ulong ushort void nint nuint dynamic")
        g.hashStyle = .preprocessor
        g.typeStyle = .capitalizedWords
        g.callsAreNotTypes = true
        return g
    }()

    private static func jvm() -> SyntaxGrammar {
        var g = SyntaxGrammar(.code)
        g.lineComment("//")
        g.blockComment("/*", "*/")
        g.string("'")
        g.atSign = .attribute
        g.typeStyle = .capitalizedWords
        g.identifierCharacters(start: "$")
        return g
    }

    static let java: SyntaxGrammar = {
        var g = jvm()
        g.string("\"")
        g.string("\"\"\"", multiline: true)
        g.keywords("""
            abstract assert break case catch class const continue default do else enum extends final finally for \
            goto if implements import instanceof interface native new package private protected public return static \
            strictfp super switch synchronized this throw throws transient try volatile while true false null var \
            record sealed permits yield
            """)
        g.types("boolean byte char double float int long short void")
        g.memberKeywords.add("class this", as: .keyword)
        return g
    }()

    static let kotlin: SyntaxGrammar = {
        var g = jvm()
        g.string("\"", code: "${", codeClose: "}", variables: true)
        g.string("\"\"\"", escape: .none, multiline: true, code: "${", codeClose: "}", variables: true)
        g.stringSigils = [ASCII.dollar]
        g.keywords("""
            as break class continue do else false for fun if in interface is null object package return super this \
            throw true try typealias typeof val var when while by catch constructor finally import init where actual \
            abstract annotation companion const crossinline data enum expect external final infix inline inner \
            internal lateinit noinline open operator out override private protected public reified sealed suspend \
            tailrec vararg
            """)
        g.backtickIdentifiers = true
        return g
    }()

    static let scala: SyntaxGrammar = {
        var g = jvm()
        g.string("\"", code: "${", codeClose: "}", variables: true)
        g.string("\"\"\"", escape: .none, multiline: true, code: "${", codeClose: "}", variables: true)
        g.stringSigils = [ASCII.dollar]
        g.keywords("""
            abstract case catch class def do else extends false final finally for forSome if implicit import lazy \
            match new null object override package private protected return sealed super this throw trait try true \
            type val var while with yield given using enum export then end derives extension inline opaque transparent
            """)
        g.backtickIdentifiers = true
        return g
    }()

    static let groovy: SyntaxGrammar = {
        var g = jvm()
        g.string("\"", code: "${", codeClose: "}", variables: true)
        g.string("\"\"\"", multiline: true, code: "${", codeClose: "}", variables: true)
        g.string("'''", multiline: true)
        g.stringSigils = [ASCII.dollar]
        g.keywords("""
            abstract as assert break case catch class const continue def default do else enum extends final finally \
            for goto if implements import in instanceof interface native new package private protected public return \
            static super switch synchronized this throw throws trait transient try volatile while true false null var
            """)
        g.types("boolean byte char double float int long short void")
        return g
    }()

    static let dart: SyntaxGrammar = {
        var g = jvm()
        for quote in ["\"", "'"] {
            g.string(quote, code: "${", codeClose: "}", variables: true)
            g.string(String(repeating: quote, count: 3), multiline: true, code: "${", codeClose: "}", variables: true)
            g.string("r" + quote, escape: .none)
            g.string("r" + String(repeating: quote, count: 3), escape: .none, multiline: true)
        }
        g.stringSigils = [ASCII.dollar]
        g.keywords("""
            abstract as assert async await base break case catch class const continue covariant default deferred do \
            else enum export extends extension external factory false final finally for get hide if implements import \
            in interface is late library mixin new null of on operator part required rethrow return sealed set show \
            static super switch sync this throw true try typedef var when while with yield
            """)
        g.types("int double num bool void dynamic")
        return g
    }()

    static let go: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("//")
        g.blockComment("/*", "*/")
        g.string("\"")
        g.string("'")
        g.string("`", escape: .none, multiline: true)
        g.keywords("""
            break case chan const continue default defer else fallthrough for func go goto if import interface map \
            package range return select struct switch type var true false nil iota
            """)
        g.types("""
            bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 \
            uint16 uint32 uint64 uintptr any comparable
            """)
        g.typeStyle = .capitalizedWords
        g.callsAreNotTypes = true
        return g
    }()

    static let rust: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("//")
        g.blockComment("/*", "*/", nests: true)
        g.string("\"", multiline: true)
        g.string("b\"", multiline: true)
        g.string("c\"", multiline: true)
        g.string("b'")
        g.keywords("""
            as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod \
            move mut pub ref return self Self static struct super trait true type unsafe use where while union \
            macro_rules yield
            """)
        g.types("bool char f32 f64 i8 i16 i32 i64 i128 isize str u8 u16 u32 u64 u128 usize")
        g.hashStyle = .bracketAttribute
        g.typeStyle = .capitalizedWords
        g.rustLiterals = true
        return g
    }()

    static let swift: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("//")
        g.blockComment("/*", "*/", nests: true)
        g.string("\"", code: "\\(")
        g.string("\"\"\"", multiline: true, code: "\\(")
        g.keywords("""
            associatedtype class deinit enum extension fileprivate func import init inout internal let open operator \
            private precedencegroup protocol public rethrows static struct subscript typealias var break case catch \
            continue default defer do else fallthrough for guard if in repeat return throw switch where while as Any \
            false is nil self Self super throws true try async await actor nonisolated isolated some any consuming \
            borrowing mutating nonmutating override required convenience dynamic final lazy optional weak unowned \
            indirect get set willSet didSet macro package
            """)
        g.memberKeywords.add("self init Type Protocol", as: .keyword)
        g.atSign = .attribute
        g.hashStyle = .swift
        g.typeStyle = .capitalized
        g.backtickIdentifiers = true
        return g
    }()

    // MARK: Scripting

    private static let javascriptKeywords = """
        break case catch class const continue debugger default delete do else export extends false finally for \
        function if import in instanceof let new null return super switch this throw true try typeof var void while \
        with yield async await of static undefined NaN Infinity
        """

    static let javascript: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("//")
        g.blockComment("/*", "*/")
        g.string("\"")
        g.string("'")
        g.string("`", multiline: true, code: "${", codeClose: "}")
        g.keywords(javascriptKeywords)
        g.identifierCharacters(start: "$")
        g.atSign = .attribute
        g.typeStyle = .capitalizedWords
        g.regexLiterals = true
        return g
    }()

    static let typescript: SyntaxGrammar = {
        var g = javascript
        g.keywords("""
            abstract as asserts declare enum implements infer interface is keyof module namespace private protected \
            public readonly type unique satisfies override accessor
            """)
        g.types("any boolean never number object string symbol unknown bigint void")
        return g
    }()

    static let python: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("#")
        for prefix in ["", "r", "u", "b", "f", "rb", "br", "fr", "rf"] {
            for variant in caseVariants(prefix) {
                let formatted = variant.lowercased().contains("f")
                for quote in ["\"", "'"] {
                    let code = formatted ? "{" : ""
                    g.string(variant + quote, code: code, codeClose: "}", bracesDoubled: formatted)
                    g.string(variant + String(repeating: quote, count: 3), multiline: true, code: code, codeClose: "}", bracesDoubled: formatted)
                }
            }
        }
        g.keywords("""
            False None True and as assert async await break class continue def del elif else except finally for from \
            global if import in is lambda nonlocal not or pass raise return try while with yield match case self cls
            """)
        g.types("int float str bool bytes list dict set tuple object complex frozenset bytearray type")
        g.atSign = .attribute
        g.typeStyle = .capitalizedWords
        return g
    }()

    static let ruby: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("#")
        g.string("\"", multiline: true, code: "#{", codeClose: "}")
        g.string("'", multiline: true)
        g.string("`", multiline: true, code: "#{", codeClose: "}")
        g.keywords("""
            BEGIN END __ENCODING__ __END__ __FILE__ __LINE__ alias and begin break case class def defined? do else \
            elsif end ensure false for if in module next nil not or redo rescue retry return self super then true \
            undef unless until when while yield require require_relative include extend prepend attr_reader \
            attr_writer attr_accessor private protected public raise loop lambda proc
            """)
        g.sigils = [ASCII.at, ASCII.dollar]
        g.sigilSpecials = ASCII.units("`'\"&~!@/\\;,.<>_0123456789*$?:")
        g.typeStyle = .capitalizedWords
        g.regexLiterals = true
        g.heredocs = .script
        g.lineBlocks = .rubyBegin
        g.rubySymbols = true
        g.trailingPunctuation = true
        return g
    }()

    static let php: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("//")
        g.lineComment("#")
        g.blockComment("/*", "*/")
        g.string("\"", multiline: true, variables: true)
        g.string("'", multiline: true)
        g.string("`", multiline: true, variables: true)
        g.stringSigils = [ASCII.dollar]
        g.caseInsensitiveKeywords("""
            abstract and as break callable case catch class clone const continue declare default do echo else elseif \
            empty enddeclare endfor endforeach endif endswitch endwhile enum eval exit extends final finally fn for \
            foreach function global goto if implements include include_once instanceof insteadof interface isset list \
            match namespace new or print private protected public readonly require require_once return static switch \
            throw trait try unset use var while xor yield true false null self parent
            """, types: "int float bool string array object mixed void never iterable")
        g.sigils = [ASCII.dollar]
        g.hashStyle = .bracketAttribute
        g.typeStyle = .capitalizedWords
        return g
    }()

    static let perl: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("#")
        g.string("\"", multiline: true, variables: true)
        g.string("'", multiline: true)
        g.string("`", multiline: true, variables: true)
        g.keywords("""
            my our local sub if elsif else unless while until for foreach do last next redo return use no require \
            package BEGIN END and or not xor eq ne lt gt le ge cmp defined undef ref bless die warn print say shift \
            push pop unshift keys values each exists delete scalar wantarray split grep map join sort __END__ __DATA__ \
            __FILE__ __LINE__ __PACKAGE__
            """)
        g.sigils = [ASCII.dollar, ASCII.at, ASCII.percent]
        g.stringSigils = [ASCII.dollar, ASCII.at]
        g.sigilSpecials = ASCII.units("_0123456789@!/\\&;,.")
        g.regexLiterals = true
        g.heredocs = .script
        g.lineBlocks = .perlPod
        g.perlQuoteLike = true
        return g
    }()

    static let lua: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("--")
        g.string("\"")
        g.string("'")
        g.keywords("""
            and break do else elseif end false for function goto if in local nil not or repeat return then true until while self
            """)
        g.luaLongBrackets = true
        return g
    }()

    private static let shellKeywords = """
        if then else elif fi case esac for while until do done in function select time return break continue exit \
        local export readonly declare typeset unset shift source alias eval exec trap set
        """

    static let shell: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("#", wordBoundary: true)
        g.string("'", escape: .none, multiline: true)
        g.string("\"", multiline: true, code: "$(", codeClose: ")", variables: true)
        g.string("$'", multiline: true)
        g.keywords(shellKeywords)
        g.identifierCharacters(continuing: "-")
        g.sigils = [ASCII.dollar]
        g.stringSigils = [ASCII.dollar]
        g.sigilSpecials = ASCII.units("0123456789@*#?$!-")
        g.heredocs = .shell
        g.assignments = .immediate
        g.codeEscape = ASCII.backslash
        return g
    }()

    static let powershell: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("#")
        g.blockComment("<#", "#>")
        g.string("\"", escape: .unit(ASCII.backtick), multiline: true, code: "$(", codeClose: ")", variables: true)
        g.string("'", escape: .doubled, multiline: true)
        g.string("@\"", "\"@", escape: .none, multiline: true, code: "$(", codeClose: ")", variables: true)
        g.string("@'", "'@", escape: .none, multiline: true)
        g.caseInsensitiveKeywords("""
            begin break catch class continue data define do dynamicparam else elseif end enum exit filter finally for \
            foreach from function hidden if in param process return static switch throw trap try until using var \
            while workflow parallel sequence
            """)
        g.identifierCharacters(continuing: "-")
        g.sigils = [ASCII.dollar]
        g.stringSigils = [ASCII.dollar]
        g.sigilSpecials = ASCII.units("_?^$")
        g.codeEscape = ASCII.backtick
        return g
    }()

    static let sql: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("--")
        g.blockComment("/*", "*/")
        g.string("'", escape: .doubled, multiline: true)
        g.string("\"", escape: .doubled, multiline: true)
        g.caseInsensitiveKeywords("""
            select from where and or not insert into values update set delete create table drop alter add column \
            primary key foreign references index view as join inner left right outer full cross on group by order \
            having limit offset union all distinct case when then else end null is in exists between like ilike asc \
            desc default constraint unique check if begin commit rollback transaction with recursive returning grant \
            revoke database schema trigger function procedure declare return returns language replace temporary temp \
            cascade restrict truncate explain analyze using natural over partition window lateral true false do \
            nothing conflict
            """, types: """
            int integer smallint bigint tinyint decimal numeric real float double precision char varchar nvarchar \
            text blob boolean bool date time timestamp timestamptz interval uuid json jsonb serial bigserial bytea money
            """)
        g.atSign = .attribute
        g.sigils = [ASCII.dollar]
        g.sigilSpecials = ASCII.units("0123456789")
        return g
    }()

    // MARK: Configuration and build files

    static let protobuf: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("//")
        g.blockComment("/*", "*/")
        g.string("\"")
        g.string("'")
        g.keywords("""
            syntax edition package import option message enum service rpc returns repeated optional required oneof \
            map reserved to max extend extensions stream public weak true false
            """)
        g.types("double float int32 int64 uint32 uint64 sint32 sint64 fixed32 fixed64 sfixed32 sfixed64 bool string bytes")
        g.typeStyle = .capitalizedWords
        return g
    }()

    static let hcl: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("#")
        g.lineComment("//")
        g.blockComment("/*", "*/")
        g.string("\"", code: "${", codeClose: "}")
        g.keywords("""
            resource data variable output locals module provider terraform backend required_providers moved import \
            check true false null for in if else endif endfor dynamic content
            """)
        g.types("string number bool list map set object tuple any")
        g.identifierCharacters(continuing: "-")
        g.heredocs = .script
        g.assignments = .spaced
        return g
    }()

    static let dockerfile: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("#", wordBoundary: true)
        g.string("\"")
        g.string("'", escape: .none)
        g.keywords(shellKeywords + " AS")
        g.lineStartKeywords = KeywordTable(foldsCase: true)
        g.lineStartKeywords.add("""
            from run cmd label maintainer expose env add copy entrypoint volume user workdir arg onbuild stopsignal \
            healthcheck shell
            """, as: .keyword)
        g.identifierCharacters(continuing: "-")
        g.sigils = [ASCII.dollar]
        g.stringSigils = [ASCII.dollar]
        g.sigilSpecials = ASCII.units("0123456789@*#?$!-")
        g.heredocs = .shell
        g.assignments = .immediate
        g.codeEscape = ASCII.backslash
        return g
    }()

    static let makefile: SyntaxGrammar = {
        var g = SyntaxGrammar(.code)
        g.lineComment("#")
        g.string("\"")
        g.string("'")
        g.keywords("""
            ifeq ifneq ifdef ifndef else endif include -include sinclude define endef export unexport override private vpath
            """)
        g.identifierCharacters(start: ".-", continuing: "./%")
        g.sigils = [ASCII.dollar]
        g.sigilSpecials = ASCII.units("@<^+?*%|$")
        g.makeVariables = true
        g.assignments = .lineStart
        g.makeTargets = true
        g.codeEscape = ASCII.backslash
        return g
    }()

    /// `rb` → `rb`, `rB`, `Rb`, `RB`.
    private static func caseVariants(_ word: String) -> [String] {
        word.reduce([""]) { partial, character in
            let lower = String(character).lowercased(), upper = String(character).uppercased()
            return partial.flatMap { lower == upper ? [$0 + lower] : [$0 + lower, $0 + upper] }
        }
    }
}
