import SwiftUI

/// Lightweight zero-dependency syntax highlighter for code blocks with LRU caching.
enum MarkdownHighlighter {
    enum TokenKind {
        case plain, comment, keyword, string, number, type, function, property, directive
    }

    struct Palette {
        let plain: Color
        let comment: Color
        let keyword: Color
        let string: Color
        let number: Color
        let type: Color
        let function: Color
        let property: Color
        let directive: Color

        static let light = Palette(
            plain: Color(red: 0x1D / 255, green: 0x1D / 255, blue: 0x1F / 255),
            comment: Color(red: 0x5D / 255, green: 0x6C / 255, blue: 0x79 / 255),
            keyword: Color(red: 0x9B / 255, green: 0x23 / 255, blue: 0x93 / 255),
            string: Color(red: 0xC4 / 255, green: 0x1A / 255, blue: 0x16 / 255),
            number: Color(red: 0x1C / 255, green: 0x00 / 255, blue: 0xCF / 255),
            type: Color(red: 0x39 / 255, green: 0x00 / 255, blue: 0xA0 / 255),
            function: Color(red: 0x32 / 255, green: 0x6D / 255, blue: 0x74 / 255),
            property: Color(red: 0x32 / 255, green: 0x6D / 255, blue: 0x74 / 255),
            directive: Color(red: 0x9B / 255, green: 0x23 / 255, blue: 0x93 / 255)
        )

        static let dark = Palette(
            plain: Color(red: 0xE5 / 255, green: 0xE7 / 255, blue: 0xEB / 255),
            comment: Color(red: 0x6C / 255, green: 0x79 / 255, blue: 0x86 / 255),
            keyword: Color(red: 0xFC / 255, green: 0x5F / 255, blue: 0xA3 / 255),
            string: Color(red: 0xFC / 255, green: 0x6A / 255, blue: 0x5D / 255),
            number: Color(red: 0xD0 / 255, green: 0xBF / 255, blue: 0x69 / 255),
            type: Color(red: 0xD0 / 255, green: 0xA8 / 255, blue: 0xFF / 255),
            function: Color(red: 0x67 / 255, green: 0xB7 / 255, blue: 0xA4 / 255),
            property: Color(red: 0x67 / 255, green: 0xB7 / 255, blue: 0xA4 / 255),
            directive: Color(red: 0xFC / 255, green: 0x5F / 255, blue: 0xA3 / 255)
        )

        func color(for kind: TokenKind) -> Color {
            switch kind {
            case .plain: plain
            case .comment: comment
            case .keyword: keyword
            case .string: string
            case .number: number
            case .type: type
            case .function: function
            case .property: property
            case .directive: directive
            }
        }
    }

    enum Language {
        case swift, python, js, json, cLike, javaKotlin, go, rust, shell, html, css, sql, yaml, markdown, plain

        init(_ raw: String) {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: { $0 == " " || $0 == "\t" })
                .first?.lowercased() ?? ""
            switch name {
            case "swift": self = .swift
            case "py", "python", "python3", "py3": self = .python
            case "js", "javascript", "jsx", "ts", "typescript", "tsx", "mjs", "cjs": self = .js
            case "json", "jsonc", "json5": self = .json
            case "c", "h", "cpp", "cxx", "cc", "c++", "hpp", "objc", "objective-c", "mm", "m": self = .cLike
            case "java", "kt", "kotlin", "kts": self = .javaKotlin
            case "go", "golang": self = .go
            case "rs", "rust": self = .rust
            case "sh", "bash", "zsh", "shell", "fish": self = .shell
            case "html", "htm", "xml", "svg", "xhtml", "vue": self = .html
            case "css", "scss", "sass", "less": self = .css
            case "sql", "mysql", "postgres", "postgresql", "sqlite": self = .sql
            case "yaml", "yml": self = .yaml
            case "md", "markdown", "mermaid": self = .markdown
            default: self = .plain
            }
        }

        var supportsSlashComment: Bool {
            switch self {
            case .swift, .js, .cLike, .javaKotlin, .go, .rust, .css, .json: true
            default: false
            }
        }

        var supportsHashComment: Bool {
            switch self {
            case .python, .shell, .yaml: true
            default: false
            }
        }

        var supportsDashComment: Bool { self == .sql }

        var keywords: Set<String> {
            switch self {
            case .swift:
                ["actor", "as", "async", "await", "break", "case", "catch", "class", "continue", "default",
                 "defer", "do", "else", "enum", "extension", "fallthrough", "false", "fileprivate", "final",
                 "for", "func", "guard", "if", "import", "in", "init", "inout", "internal", "is", "let",
                 "mutating", "nil", "nonisolated", "open", "operator", "override", "private", "protocol",
                 "public", "repeat", "rethrows", "return", "self", "Self", "some", "any", "static", "struct",
                 "subscript", "super", "switch", "throw", "throws", "true", "try", "typealias", "var",
                 "weak", "unowned", "where", "while", "isolated", "sending", "consuming", "borrowing"]
            case .python:
                ["and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del", "elif",
                 "else", "except", "False", "finally", "for", "from", "global", "if", "import", "in", "is",
                 "lambda", "None", "nonlocal", "not", "or", "pass", "raise", "return", "True", "try",
                 "while", "with", "yield", "match", "case", "self"]
            case .js:
                ["as", "async", "await", "break", "case", "catch", "class", "const", "continue", "debugger",
                 "default", "delete", "do", "else", "enum", "export", "extends", "false", "finally", "for",
                 "from", "function", "if", "implements", "import", "in", "instanceof", "interface", "let",
                 "new", "null", "of", "package", "private", "protected", "public", "readonly", "return",
                 "static", "super", "switch", "this", "throw", "true", "try", "type", "typeof", "undefined",
                 "var", "void", "while", "with", "yield"]
            case .json:
                ["true", "false", "null"]
            case .cLike:
                ["auto", "break", "case", "char", "class", "const", "constexpr", "continue", "default", "delete",
                 "do", "double", "else", "enum", "explicit", "extern", "false", "float", "for", "friend",
                 "goto", "if", "inline", "int", "long", "namespace", "new", "noexcept", "nullptr", "NULL",
                 "operator", "override", "private", "protected", "public", "register", "return", "short",
                 "signed", "sizeof", "static", "struct", "switch", "template", "this", "throw", "true",
                 "typedef", "typename", "union", "unsigned", "using", "virtual", "void", "volatile", "while",
                 "BOOL", "YES", "NO", "nil", "self", "super", "id"]
            case .javaKotlin:
                ["abstract", "as", "break", "by", "case", "catch", "class", "companion", "const", "continue",
                 "data", "default", "do", "else", "enum", "extends", "false", "final", "finally", "for",
                 "fun", "if", "implements", "import", "in", "init", "interface", "internal", "is", "lateinit",
                 "new", "null", "object", "open", "override", "package", "private", "protected", "public",
                 "return", "sealed", "static", "super", "suspend", "switch", "this", "throw", "throws",
                 "true", "try", "val", "var", "void", "when", "while"]
            case .go:
                ["break", "case", "chan", "const", "continue", "default", "defer", "else", "fallthrough",
                 "false", "for", "func", "go", "goto", "if", "import", "interface", "iota", "map", "nil",
                 "package", "range", "return", "select", "struct", "switch", "true", "type", "var"]
            case .rust:
                ["as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum",
                 "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move",
                 "mut", "pub", "ref", "return", "self", "Self", "static", "struct", "super", "trait",
                 "true", "type", "unsafe", "use", "where", "while", "Some", "None", "Ok", "Err"]
            case .shell:
                ["if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done", "case", "esac",
                 "in", "function", "select", "return", "exit", "export", "local", "readonly", "unset",
                 "true", "false", "sudo", "echo", "cd", "set"]
            case .css:
                ["important", "from", "to", "and", "or", "not", "only", "none", "auto", "inherit", "initial"]
            case .sql:
                ["SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE", "CREATE",
                 "TABLE", "DROP", "ALTER", "INDEX", "JOIN", "INNER", "LEFT", "RIGHT", "OUTER", "ON", "AS",
                 "AND", "OR", "NOT", "NULL", "IS", "IN", "LIKE", "ORDER", "BY", "GROUP", "HAVING", "LIMIT",
                 "OFFSET", "DISTINCT", "COUNT", "SUM", "AVG", "MIN", "MAX", "UNION", "ALL", "PRIMARY", "KEY",
                 "FOREIGN", "REFERENCES", "DEFAULT", "TRUE", "FALSE", "CASE", "WHEN", "THEN", "ELSE", "END",
                 "select", "from", "where", "insert", "into", "values", "update", "set", "delete", "create",
                 "table", "drop", "alter", "index", "join", "inner", "left", "right", "outer", "on", "as",
                 "and", "or", "not", "null", "is", "in", "like", "order", "by", "group", "having", "limit",
                 "offset", "distinct", "count", "sum", "avg", "min", "max", "union", "all", "primary", "key",
                 "foreign", "references", "default", "true", "false", "case", "when", "then", "else", "end"]
            case .yaml:
                ["true", "false", "null", "yes", "no", "on", "off"]
            case .html, .markdown, .plain:
                []
            }
        }
    }

    private final class Box: @unchecked Sendable {
        let attributed: AttributedString
        init(_ attributed: AttributedString) { self.attributed = attributed }
    }

    /// Thread-safe LRU cache wrapper (`NSCache` is thread-safe per Foundation docs).
    private final class HighlightCache: @unchecked Sendable {
        private let storage: NSCache<NSString, Box> = {
            let c = NSCache<NSString, Box>()
            c.countLimit = 160
            c.totalCostLimit = 4 * 1024 * 1024
            return c
        }()

        func object(forKey key: NSString) -> Box? { storage.object(forKey: key) }
        func setObject(_ box: Box, forKey key: NSString, cost: Int) { storage.setObject(box, forKey: key, cost: cost) }
        func removeAllObjects() { storage.removeAllObjects() }
    }

    private static let cache = HighlightCache()

    static func clearCache() {
        cache.removeAllObjects()
    }

    static func highlight(_ code: String, language rawLanguage: String, isDark: Bool) -> AttributedString {
        guard !code.isEmpty else { return AttributedString() }
        let lang = Language(rawLanguage)
        let key = "\(lang)|\(isDark ? 1 : 0)|\(code.utf8.count)|\(code)" as NSString
        if let hit = cache.object(forKey: key) { return hit.attributed }
        let palette = isDark ? Palette.dark : Palette.light
        let result = render(code, language: lang, palette: palette)
        cache.setObject(Box(result), forKey: key, cost: code.utf8.count)
        return result
    }

    static func render(_ code: String, language: Language, palette: Palette) -> AttributedString {
        var result = AttributedString()
        guard !code.isEmpty else { return result }

        let chars = Array(code)
        let n = chars.count
        var i = 0
        var plainStart = 0

        func flushPlain(upTo end: Int) {
            if plainStart < end {
                var part = AttributedString(String(chars[plainStart..<end]))
                part.foregroundColor = palette.plain
                result.append(part)
            }
            plainStart = end
        }

        func append(_ range: Range<Int>, _ kind: TokenKind) {
            flushPlain(upTo: range.lowerBound)
            var part = AttributedString(String(chars[range]))
            part.foregroundColor = palette.color(for: kind)
            result.append(part)
            plainStart = range.upperBound
        }

        func match(_ literal: [Character], at index: Int) -> Bool {
            guard index + literal.count <= n else { return false }
            for k in 0..<literal.count where chars[index + k] != literal[k] { return false }
            return true
        }

        func scanLineComment(from start: Int) -> Int {
            var j = start
            while j < n && chars[j] != "\n" { j += 1 }
            return j
        }

        func scanBlockComment(from start: Int, endMarker: [Character]) -> Int {
            var j = start
            while j < n {
                if match(endMarker, at: j) { return j + endMarker.count }
                j += 1
            }
            return n
        }

        func scanQuoted(from start: Int, quote: Character, allowNewline: Bool, allowEscape: Bool) -> Int {
            var j = start + 1
            while j < n {
                let c = chars[j]
                if !allowNewline && c == "\n" { return j }
                if allowEscape && c == "\\" {
                    j = min(n, j + 2)
                    continue
                }
                if c == quote { return j + 1 }
                j += 1
            }
            return n
        }

        while i < n {
            let c = chars[i]

            // Comments
            if language.supportsSlashComment && c == "/" && i + 1 < n {
                if chars[i + 1] == "/" {
                    let end = scanLineComment(from: i + 2)
                    append(i..<end, .comment)
                    i = end
                    continue
                }
                if chars[i + 1] == "*" {
                    let end = scanBlockComment(from: i + 2, endMarker: ["*", "/"])
                    append(i..<end, .comment)
                    i = end
                    continue
                }
            }
            if language.supportsHashComment && c == "#" {
                let end = scanLineComment(from: i + 1)
                append(i..<end, .comment)
                i = end
                continue
            }
            if language.supportsDashComment && c == "-" && i + 1 < n && chars[i + 1] == "-" {
                let end = scanLineComment(from: i + 2)
                append(i..<end, .comment)
                i = end
                continue
            }
            if language == .html && match(["<", "!", "-", "-"], at: i) {
                let end = scanBlockComment(from: i + 4, endMarker: ["-", "-", ">"])
                append(i..<end, .comment)
                i = end
                continue
            }

            // Triple-quoted strings (Python / Swift)
            if (language == .python || language == .swift),
               (match(["\"", "\"", "\""], at: i) || (language == .python && match(["'", "'", "'"], at: i))) {
                let q = chars[i]
                let marker = [q, q, q]
                var j = i + 3
                while j < n {
                    if chars[j] == "\\" { j = min(n, j + 2); continue }
                    if match(marker, at: j) { j += 3; break }
                    j += 1
                }
                append(i..<j, .string)
                i = j
                continue
            }

            // Strings
            if c == "\"" || (c == "'" && language != .rust) || (c == "`" && language == .js) {
                let allowNewline = (c == "`")
                let allowEscape = (language != .sql)
                let end = scanQuoted(from: i, quote: c, allowNewline: allowNewline, allowEscape: allowEscape)
                if language == .json && c == "\"" {
                    // Distinguish JSON object keys ("key":) from string values.
                    var k = end
                    while k < n && (chars[k] == " " || chars[k] == "\t") { k += 1 }
                    append(i..<end, k < n && chars[k] == ":" ? .property : .string)
                } else {
                    append(i..<end, .string)
                }
                i = end
                continue
            }

            // Markdown line-level highlighting
            if language == .markdown && (i == 0 || chars[i - 1] == "\n") {
                if c == "#" {
                    let end = scanLineComment(from: i)
                    append(i..<end, .type)
                    i = end
                    continue
                }
                if c == ">" {
                    let end = scanLineComment(from: i)
                    append(i..<end, .directive)
                    i = end
                    continue
                }
            }

            // YAML key: value
            if language == .yaml && (i == 0 || chars[i - 1] == "\n" || chars[i - 1] == " ") && (c.isLetter || c == "_") {
                var j = i + 1
                while j < n && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_" || chars[j] == "-") { j += 1 }
                if j < n && chars[j] == ":" && (j + 1 == n || chars[j + 1] == " " || chars[j + 1] == "\n") {
                    append(i..<j, .property)
                    i = j
                    continue
                }
            }

            // HTML / XML tags
            if language == .html && c == "<" && i + 1 < n && (chars[i + 1].isLetter || chars[i + 1] == "/") {
                var j = i + 1
                if chars[j] == "/" { j += 1 }
                let nameStart = j
                while j < n && (chars[j].isLetter || chars[j].isNumber || chars[j] == "-" || chars[j] == ":") { j += 1 }
                if j > nameStart {
                    append(nameStart..<j, .property)
                    i = j
                    continue
                }
            }

            // Directives / attributes / C preprocessor (#include, @MainActor)
            if (c == "@" && (language == .swift || language == .javaKotlin || language == .python || language == .css))
                || (c == "#" && (language == .cLike || language == .swift)) {
                var j = i + 1
                while j < n && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") { j += 1 }
                if j > i + 1 {
                    append(i..<j, .directive)
                    i = j
                    continue
                }
            }

            // Numbers (start at non-identifier boundary)
            let prevIsIdent = i > 0 && (chars[i - 1].isLetter || chars[i - 1].isNumber || chars[i - 1] == "_")
            if !prevIsIdent && c.isNumber {
                var j = i + 1
                while j < n && (chars[j].isNumber || chars[j] == "_" || chars[j] == "." ||
                                chars[j] == "x" || chars[j] == "X" || chars[j] == "b" || chars[j] == "o" ||
                                ("a"..."f").contains(chars[j]) || ("A"..."F").contains(chars[j])) {
                    j += 1
                }
                append(i..<j, .number)
                i = j
                continue
            }

            // Identifiers, keywords, types, function calls
            if c.isLetter || c == "_" || (c == "$" && language == .js) {
                var j = i + 1
                while j < n && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") { j += 1 }
                let word = String(chars[i..<j])
                if language.keywords.contains(word) {
                    append(i..<j, .keyword)
                } else {
                    var k = j
                    while k < n && chars[k] == " " { k += 1 }
                    if k < n && chars[k] == "(" {
                        append(i..<j, .function)
                    } else if let first = word.first, first.isUppercase, word.count > 1,
                              word.contains(where: \.isLowercase) {
                        append(i..<j, .type)
                    } else if language == .css && k < n && chars[k] == ":" {
                        append(i..<j, .property)
                    }
                }
                i = j
                continue
            }

            i += 1
        }
        flushPlain(upTo: n)
        return result
    }

    /// Breaks lines wider than `columns` (CJK counts two) at a space where it can, indenting the rest four
    /// columns past the line's own indentation, so wrapped code keeps its shape in a still picture.
    static func hangingWrap(_ text: AttributedString, columns: Int) -> AttributedString {
        guard columns >= 20 else { return text }
        let characters = text.characters
        var breaks: [(at: AttributedString.Index, indent: String)] = []
        var column = 0
        var indent = 0
        var inIndent = true
        var space: (index: AttributedString.Index, column: Int)?
        var index = characters.startIndex
        while index < characters.endIndex {
            let character = characters[index]
            if character == "\n" {
                (column, indent, inIndent, space) = (0, 0, true, nil)
                index = characters.index(after: index)
                continue
            }
            if inIndent { if character == " " { indent += 1 } else { inIndent = false } }
            let width = (character.unicodeScalars.first?.value ?? 0) >= 0x2E80 ? 2 : 1
            let continuation = min(indent + 4, columns / 2)
            if column + width > columns, column > continuation {
                if let space, space.column > continuation {
                    breaks.append((space.index, String(repeating: " ", count: continuation)))
                    column = continuation + column - space.column
                } else {
                    breaks.append((index, String(repeating: " ", count: continuation)))
                    column = continuation
                }
                space = nil
            }
            column += width
            index = characters.index(after: index)
            if character == " " && !inIndent { space = (index, column) }
        }
        guard !breaks.isEmpty else { return text }
        var result = AttributedString()
        var start = text.startIndex
        for item in breaks {
            result += AttributedString(text[start..<item.at])
            result += AttributedString("\n" + item.indent)
            start = item.at
        }
        result += AttributedString(text[start..<text.endIndex])
        return result
    }

    /// The lines of highlighted code, without their breaks; a trailing break gives a last empty line.
    static func lines(of text: AttributedString) -> [AttributedString] {
        var lines: [AttributedString] = []
        var start = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.characters.index(after: index)
            if text.characters[index] == "\n" {
                lines.append(AttributedString(text[start..<index]))
                start = next
            }
            index = next
        }
        lines.append(AttributedString(text[start..<text.endIndex]))
        return lines
    }

    /// Cuts long code at line breaks into pieces drawn one under the other. A single `Text` taller than the
    /// largest GPU texture (a few hundred lines on a 3x screen) draws nothing at all.
    static func pieces(of text: AttributedString, maxLines: Int = 80, maxLength: Int = 4_000) -> [AttributedString] {
        var pieces: [AttributedString] = []
        var start = text.startIndex
        var lines = 0
        var length = 0
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.characters.index(after: index)
            length += 1
            if text.characters[index] == "\n" {
                lines += 1
                if lines >= maxLines || length >= maxLength {
                    pieces.append(AttributedString(text[start..<index])) // the break itself is the stack's gap
                    start = next
                    lines = 0
                    length = 0
                }
            }
            index = next
        }
        if start < text.endIndex || pieces.isEmpty {
            pieces.append(AttributedString(text[start..<text.endIndex]))
        }
        return pieces
    }
}
