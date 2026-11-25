import Foundation

/// Inline Markdown parser over UTF-8 bytes (all syntax characters are ASCII, so multi-byte
/// sequences never collide with them).
///
/// Supports: backslash escapes, code spans, emphasis / strong (`*`, `_`, CommonMark delimiter
/// algorithm), `~~strikethrough~~` (a single `~` stays literal: LLMs write ranges like `1~2`),
/// inline links / images, `<autolinks>`, GFM bare URLs, `<br>`, HTML entities, `[citation:N]`
/// markers, and math in the micromark-extension-llm-math flavor: `\( … \)`, `\[ … \]`, `$$ … $$` and
/// `$ … $` (single dollars use the Pandoc rule — the opener must be followed by a non-space, the
/// closer preceded by a non-space and not followed by a digit — so prices like `$5 and $10` stay text).
///
/// Leniency for CJK: non-ASCII characters count as letters when classifying delimiter runs, so
/// `**粗体：**后面` is bold (strict CommonMark would leave the asterisks literal).
enum MarkdownInlineParser {
    static func parse(_ text: String) -> [MarkdownInline] {
        var scanner = Scanner(bytes: Array(text.utf8))
        scanner.run()
        var items = scanner.items
        processEmphasis(&items, from: 0)
        return linkify(merge(toNodes(items[...])))
    }

    // MARK: - Items

    fileprivate struct Delimiter {
        var char: UInt8
        var count: Int
        var originalCount: Int
        var canOpen: Bool
        var canClose: Bool
    }

    fileprivate enum Item {
        case text(String)
        case node(MarkdownInline)
        case delimiter(Delimiter)
        case bracket(image: Bool, active: Bool)
    }

    fileprivate struct Scanner {
        let bytes: [UInt8]
        var pos = 0
        var items: [Item] = []
        var pending: [UInt8] = []
        /// Indices into `items` of `[` / `![` openers.
        var brackets: [Int] = []

        init(bytes: [UInt8]) {
            self.bytes = bytes
        }

        mutating func flush() {
            guard !pending.isEmpty else { return }
            items.append(.text(String(decoding: pending, as: UTF8.self)))
            pending.removeAll(keepingCapacity: true)
        }

        mutating func push(_ node: MarkdownInline) {
            flush()
            items.append(.node(node))
        }

        func byte(_ i: Int) -> UInt8? {
            i >= 0 && i < bytes.count ? bytes[i] : nil
        }

        func string(_ range: Range<Int>) -> String {
            String(decoding: bytes[range], as: UTF8.self)
        }

        mutating func run() {
            while pos < bytes.count {
                let b = bytes[pos]
                switch b {
                case UInt8(ascii: "\\"): backslash()
                case UInt8(ascii: "`"): codeSpan()
                case UInt8(ascii: "$"): dollar()
                case UInt8(ascii: "*"), UInt8(ascii: "_"), UInt8(ascii: "~"): delimiterRun()
                case UInt8(ascii: "!") where byte(pos + 1) == UInt8(ascii: "["):
                    flush()
                    brackets.append(items.count)
                    items.append(.bracket(image: true, active: true))
                    pos += 2
                case UInt8(ascii: "["): openBracket()
                case UInt8(ascii: "]"): closeBracket()
                case UInt8(ascii: "<"): angle()
                case UInt8(ascii: "&"): entity()
                case UInt8(ascii: "\n"): newline()
                default:
                    pending.append(b)
                    pos += 1
                }
            }
            flush()
        }

        // MARK: Escapes, breaks

        mutating func backslash() {
            guard let next = byte(pos + 1) else {
                pending.append(UInt8(ascii: "\\"))
                pos += 1
                return
            }
            if next == UInt8(ascii: "(") || next == UInt8(ascii: "[") {
                let closer: [UInt8] = next == UInt8(ascii: "(") ? Array("\\)".utf8) : Array("\\]".utf8)
                if let end = find(closer, from: pos + 2) {
                    let tex = string((pos + 2)..<end).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !tex.isEmpty {
                        push(.math(tex))
                        pos = end + 2
                        return
                    }
                }
            }
            if next == UInt8(ascii: "\n") {
                push(.hardBreak)
                pos += 2
                skipLeadingSpaces()
                return
            }
            if isASCIIPunctuation(next) {
                pending.append(next)
                pos += 2
                return
            }
            pending.append(UInt8(ascii: "\\"))
            pos += 1
        }

        mutating func newline() {
            var spaces = 0
            while let last = pending.last, last == UInt8(ascii: " ") || last == UInt8(ascii: "\t") {
                if last == UInt8(ascii: " ") { spaces += 1 }
                pending.removeLast()
            }
            push(spaces >= 2 ? .hardBreak : .softBreak)
            pos += 1
            skipLeadingSpaces()
        }

        mutating func skipLeadingSpaces() {
            while let b = byte(pos), b == UInt8(ascii: " ") || b == UInt8(ascii: "\t") { pos += 1 }
        }

        // MARK: Code

        mutating func codeSpan() {
            let start = pos
            var length = 0
            while byte(pos + length) == UInt8(ascii: "`") { length += 1 }
            var i = pos + length
            while i < bytes.count {
                if bytes[i] == UInt8(ascii: "`") {
                    var run = 0
                    while byte(i + run) == UInt8(ascii: "`") { run += 1 }
                    if run == length {
                        var content = string((start + length)..<i).replacingOccurrences(of: "\n", with: " ")
                        if content.count >= 2, content.hasPrefix(" "), content.hasSuffix(" "),
                           !content.allSatisfy({ $0 == " " }) {
                            content = String(content.dropFirst().dropLast())
                        }
                        push(.code(content))
                        pos = i + run
                        return
                    }
                    i += run
                } else {
                    i += 1
                }
            }
            pending.append(contentsOf: bytes[start..<(start + length)])
            pos = start + length
        }

        // MARK: Math

        mutating func dollar() {
            if byte(pos + 1) == UInt8(ascii: "$") {
                // `$$ … $$` inside a paragraph.
                if byte(pos + 2) != UInt8(ascii: "$"), let end = find(Array("$$".utf8), from: pos + 2) {
                    let tex = string((pos + 2)..<end).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !tex.isEmpty {
                        push(.math(tex))
                        pos = end + 2
                        return
                    }
                }
                pending.append(contentsOf: [UInt8(ascii: "$"), UInt8(ascii: "$")])
                pos += 2
                return
            }
            // Single dollar: the opener must be followed by a non-space character.
            if let next = byte(pos + 1), !isSpace(next) {
                var i = pos + 1
                while i < bytes.count {
                    let b = bytes[i]
                    if b == UInt8(ascii: "\n") { break }
                    if b == UInt8(ascii: "\\") {
                        i += 2
                        continue
                    }
                    if b == UInt8(ascii: "$") {
                        let prev = bytes[i - 1]
                        let after = byte(i + 1)
                        let closesHere = i > pos + 1 && !isSpace(prev)
                            && !(after.map(isASCIIDigit) ?? false) && after != UInt8(ascii: "$")
                        if closesHere {
                            let tex = string((pos + 1)..<i)
                            push(.math(tex))
                            pos = i + 1
                            return
                        }
                        // An unescaped `$` cannot appear inside inline math (`\$` is handled above);
                        // if this `$` cannot close math (e.g. `$10`), abort so `$5 ... $10` stays text.
                        break
                    }
                    i += 1
                }
            }
            pending.append(UInt8(ascii: "$"))
            pos += 1
        }

        // MARK: Emphasis delimiters

        mutating func delimiterRun() {
            let char = bytes[pos]
            var count = 0
            while byte(pos + count) == char { count += 1 }
            let before = scalarBefore(pos)
            let after = scalarAt(pos + count)
            if char == UInt8(ascii: "~"), count != 2 {
                pending.append(contentsOf: bytes[pos..<(pos + count)])
                pos += count
                return
            }
            let beforeSpace = before.map(isUnicodeSpace) ?? true
            let afterSpace = after.map(isUnicodeSpace) ?? true
            let beforePunct = before.map(isPunctuation) ?? false
            let afterPunct = after.map(isPunctuation) ?? false
            let leftFlanking = !afterSpace && (!afterPunct || beforeSpace || beforePunct)
            let rightFlanking = !beforeSpace && (!beforePunct || afterSpace || afterPunct)
            let canOpen: Bool
            let canClose: Bool
            if char == UInt8(ascii: "_") {
                canOpen = leftFlanking && (!rightFlanking || beforePunct)
                canClose = rightFlanking && (!leftFlanking || afterPunct)
            } else {
                canOpen = leftFlanking
                canClose = rightFlanking
            }
            flush()
            if canOpen || canClose {
                items.append(.delimiter(Delimiter(char: char, count: count, originalCount: count,
                                                  canOpen: canOpen, canClose: canClose)))
            } else {
                items.append(.text(String(repeating: Character(UnicodeScalar(char)), count: count)))
            }
            pos += count
        }

        // MARK: Links

        mutating func openBracket() {
            // `[citation:N]`
            let prefix = Array("[citation:".utf8)
            if pos + prefix.count < bytes.count, Array(bytes[pos..<(pos + prefix.count)]) == prefix {
                var i = pos + prefix.count
                var number = 0
                var digits = 0
                while let b = byte(i), isASCIIDigit(b), digits < 6 {
                    number = number * 10 + Int(b - UInt8(ascii: "0"))
                    digits += 1
                    i += 1
                }
                if digits > 0, byte(i) == UInt8(ascii: "]") {
                    push(.citation(number))
                    pos = i + 1
                    return
                }
            }
            flush()
            brackets.append(items.count)
            items.append(.bracket(image: false, active: true))
            pos += 1
        }

        mutating func closeBracket() {
            guard let openerIndex = brackets.popLast(), case let .bracket(isImage, active) = items[openerIndex] else {
                pending.append(UInt8(ascii: "]"))
                pos += 1
                return
            }
            guard active, byte(pos + 1) == UInt8(ascii: "("), let target = linkTarget(from: pos + 1) else {
                items[openerIndex] = .text(isImage ? "![" : "[")
                pending.append(UInt8(ascii: "]"))
                pos += 1
                return
            }
            flush()
            var tail = Array(items[(openerIndex + 1)...])
            MarkdownInlineParser.processEmphasis(&tail, from: 0)
            let children = MarkdownInlineParser.merge(MarkdownInlineParser.toNodes(tail[...]))
            items.removeSubrange(openerIndex...)
            if isImage {
                items.append(.node(.image(url: target.url, alt: children.map(\.plainText).joined())))
            } else {
                items.append(.node(.link(url: target.url, title: target.title, children: children)))
                // Links may not contain links: deactivate earlier `[` openers.
                for index in brackets {
                    if case .bracket(false, _) = items[index] { items[index] = .bracket(image: false, active: false) }
                }
            }
            pos = target.end
        }

        /// Parses `(destination "title")` starting at the `(`.
        func linkTarget(from start: Int) -> (url: String, title: String?, end: Int)? {
            var i = start + 1
            func skipSpaces() {
                while let b = byte(i), b == UInt8(ascii: " ") || b == UInt8(ascii: "\t") || b == UInt8(ascii: "\n") { i += 1 }
            }
            skipSpaces()
            var url = ""
            if byte(i) == UInt8(ascii: "<") {
                let begin = i + 1
                i += 1
                while let b = byte(i), b != UInt8(ascii: ">") {
                    if b == UInt8(ascii: "\n") { return nil }
                    i += 1
                }
                guard byte(i) == UInt8(ascii: ">") else { return nil }
                url = string(begin..<i)
                i += 1
            } else {
                let begin = i
                var depth = 0
                while let b = byte(i) {
                    if b == UInt8(ascii: "\\"), let next = byte(i + 1), isASCIIPunctuation(next) {
                        i += 2
                        continue
                    }
                    if b == UInt8(ascii: "(") {
                        depth += 1
                    } else if b == UInt8(ascii: ")") {
                        if depth == 0 { break }
                        depth -= 1
                    } else if b <= 0x20 {
                        break
                    }
                    i += 1
                }
                url = string(begin..<i)
            }
            skipSpaces()
            var title: String?
            if let b = byte(i), b == UInt8(ascii: "\"") || b == UInt8(ascii: "'") || b == UInt8(ascii: "(") {
                let closer = b == UInt8(ascii: "(") ? UInt8(ascii: ")") : b
                let begin = i + 1
                i += 1
                while let c = byte(i), c != closer {
                    if c == UInt8(ascii: "\\") { i += 1 }
                    i += 1
                }
                guard byte(i) == closer else { return nil }
                title = MarkdownInlineParser.unescape(string(begin..<i))
                i += 1
                skipSpaces()
            }
            guard byte(i) == UInt8(ascii: ")") else { return nil }
            return (MarkdownInlineParser.unescape(url), title, i + 1)
        }

        // MARK: Angle brackets

        mutating func angle() {
            var i = pos + 1
            while let b = byte(i), b != UInt8(ascii: ">"), b != UInt8(ascii: "<"), b > 0x20 { i += 1 }
            if byte(i) == UInt8(ascii: ">") {
                let inner = string((pos + 1)..<i)
                let lower = inner.lowercased()
                if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                    push(.link(url: inner, title: nil, children: [.text(inner)]))
                    pos = i + 1
                    return
                }
                if lower == "br" || lower == "br/" {
                    push(.hardBreak)
                    pos = i + 1
                    return
                }
            }
            // `<br />`
            if let end = find(Array(">".utf8), from: pos + 1), end - pos <= 8 {
                let tag = string((pos + 1)..<end).replacingOccurrences(of: " ", with: "").lowercased()
                if tag == "br/" || tag == "br" {
                    push(.hardBreak)
                    pos = end + 1
                    return
                }
            }
            pending.append(UInt8(ascii: "<"))
            pos += 1
        }

        // MARK: Entities

        mutating func entity() {
            var i = pos + 1
            while let b = byte(i), i - pos <= 32,
                  isASCIIAlnum(b) || b == UInt8(ascii: "#") { i += 1 }
            if byte(i) == UInt8(ascii: ";"), i > pos + 1, let decoded = MarkdownEntities.decode(string((pos + 1)..<i)) {
                pending.append(contentsOf: Array(decoded.utf8))
                pos = i + 1
                return
            }
            pending.append(UInt8(ascii: "&"))
            pos += 1
        }

        // MARK: Helpers

        func find(_ needle: [UInt8], from start: Int) -> Int? {
            guard !needle.isEmpty, start + needle.count <= bytes.count else { return nil }
            var i = start
            let last = bytes.count - needle.count
            while i <= last {
                if bytes[i] == needle[0] {
                    var match = true
                    for k in 1..<needle.count where bytes[i + k] != needle[k] {
                        match = false
                        break
                    }
                    if match { return i }
                }
                i += 1
            }
            return nil
        }

        func scalarBefore(_ index: Int) -> Unicode.Scalar? {
            guard index > 0 else { return nil }
            var start = index - 1
            while start > 0, bytes[start] & 0xC0 == 0x80 { start -= 1 }
            return String(decoding: bytes[start..<index], as: UTF8.self).unicodeScalars.first
        }

        func scalarAt(_ index: Int) -> Unicode.Scalar? {
            guard index < bytes.count else { return nil }
            var end = index + 1
            while end < bytes.count, bytes[end] & 0xC0 == 0x80 { end += 1 }
            return String(decoding: bytes[index..<end], as: UTF8.self).unicodeScalars.first
        }
    }

    // MARK: - Emphasis processing (CommonMark "process emphasis")

    fileprivate static func processEmphasis(_ items: inout [Item], from lo: Int) {
        var closer = lo
        while closer < items.count {
            guard case let .delimiter(close) = items[closer], close.canClose else {
                closer += 1
                continue
            }
            // Look back for a matching opener.
            var openerIndex: Int?
            var k = closer - 1
            while k >= lo {
                if case let .delimiter(open) = items[k], open.char == close.char, open.canOpen {
                    let oddMatch = (open.canClose || close.canOpen)
                        && (open.originalCount + close.originalCount) % 3 == 0
                        && !(open.originalCount % 3 == 0 && close.originalCount % 3 == 0)
                    let tildeMismatch = close.char == UInt8(ascii: "~") && open.count != close.count
                    if !oddMatch && !tildeMismatch {
                        openerIndex = k
                        break
                    }
                }
                k -= 1
            }
            guard let o = openerIndex, case var open = items[o], case .delimiter(var opener) = open else {
                if !close.canOpen { items[closer] = .text(delimiterText(close)) }
                closer += 1
                continue
            }
            _ = open
            var closing = close
            let use = close.char == UInt8(ascii: "~") ? 2 : (opener.count >= 2 && closing.count >= 2 ? 2 : 1)
            let children = merge(toNodes(items[(o + 1)..<closer]))
            let node: MarkdownInline = close.char == UInt8(ascii: "~")
                ? .strikethrough(children)
                : (use == 2 ? .strong(children) : .emphasis(children))
            opener.count -= use
            closing.count -= use
            items.replaceSubrange((o + 1)..<closer, with: [.node(node)])
            closer = o + 2
            if opener.count == 0 {
                items.remove(at: o)
                closer -= 1
            } else {
                items[o] = .delimiter(opener)
                open = items[o]
            }
            if closing.count == 0 {
                items.remove(at: closer)
            } else {
                items[closer] = .delimiter(closing)
            }
        }
    }

    fileprivate static func delimiterText(_ d: Delimiter) -> String {
        String(repeating: Character(UnicodeScalar(d.char)), count: d.count)
    }

    fileprivate static func toNodes(_ items: ArraySlice<Item>) -> [MarkdownInline] {
        items.compactMap { item in
            switch item {
            case let .text(text): .text(text)
            case let .node(node): node
            case let .delimiter(d): d.count > 0 ? .text(delimiterText(d)) : nil
            case let .bracket(image, _): .text(image ? "![" : "[")
            }
        }
    }

    /// Merges adjacent text nodes.
    static func merge(_ nodes: [MarkdownInline]) -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        result.reserveCapacity(nodes.count)
        for node in nodes {
            if case let .text(text) = node {
                if text.isEmpty { continue }
                if case let .text(previous)? = result.last {
                    result[result.count - 1] = .text(previous + text)
                    continue
                }
            }
            result.append(node)
        }
        return result
    }

    static func unescape(_ s: String) -> String {
        guard s.contains("\\") || s.contains("&") else { return s }
        var result = ""
        var chars = Array(s)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count, chars[i + 1].isASCII, chars[i + 1].isPunctuation || chars[i + 1].isSymbol {
                result.append(chars[i + 1])
                i += 2
                continue
            }
            if c == "&", let semi = chars[(i + 1)...].prefix(33).firstIndex(of: ";"),
               let decoded = MarkdownEntities.decode(String(chars[(i + 1)..<semi])) {
                result += decoded
                i = semi + 1
                continue
            }
            result.append(c)
            i += 1
        }
        chars.removeAll()
        return result
    }

    // MARK: - GFM bare URL autolinks

    static func linkify(_ nodes: [MarkdownInline]) -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        for node in nodes {
            switch node {
            case let .text(text):
                result.append(contentsOf: linkifyText(text))
            case let .emphasis(children): result.append(.emphasis(linkify(children)))
            case let .strong(children): result.append(.strong(linkify(children)))
            case let .strikethrough(children): result.append(.strikethrough(linkify(children)))
            default: result.append(node)
            }
        }
        return result
    }

    private static func linkifyText(_ text: String) -> [MarkdownInline] {
        guard text.contains("http") || text.contains("www.") else { return [.text(text)] }
        let bytes = Array(text.utf8)
        var result: [MarkdownInline] = []
        var segmentStart = 0
        var i = 0
        let http = Array("http://".utf8), https = Array("https://".utf8), www = Array("www.".utf8)
        func matches(_ p: [UInt8], at index: Int) -> Bool {
            guard index + p.count <= bytes.count else { return false }
            for k in 0..<p.count where bytes[index + k] | 0x20 != p[k] | 0x20 { return false }
            return true
        }
        while i < bytes.count {
            let b = bytes[i]
            guard b == UInt8(ascii: "h") || b == UInt8(ascii: "H") || b == UInt8(ascii: "w") || b == UInt8(ascii: "W") else {
                i += 1
                continue
            }
            let prev: UInt8? = i > 0 ? bytes[i - 1] : nil
            let boundary = prev.map { isSpace($0) || $0 == UInt8(ascii: "(") || $0 == UInt8(ascii: "*")
                || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "~") || $0 >= 0x80 } ?? true
            let isWWW = matches(www, at: i)
            guard boundary, matches(https, at: i) || matches(http, at: i) || isWWW else {
                i += 1
                continue
            }
            var end = i
            while end < bytes.count, bytes[end] > 0x20, bytes[end] < 0x80, bytes[end] != UInt8(ascii: "<") { end += 1 }
            // Trim trailing punctuation and unbalanced closing parentheses.
            while end > i {
                let last = bytes[end - 1]
                if "?!.,:*_~'\";".utf8.contains(last) {
                    end -= 1
                } else if last == UInt8(ascii: ")") {
                    let slice = bytes[i..<end]
                    let opens = slice.filter { $0 == UInt8(ascii: "(") }.count
                    let closes = slice.filter { $0 == UInt8(ascii: ")") }.count
                    if closes > opens { end -= 1 } else { break }
                } else {
                    break
                }
            }
            let schemeLength = isWWW ? 4 : (matches(https, at: i) ? 8 : 7)
            guard end - i > schemeLength, bytes[(i + schemeLength)..<end].contains(where: { isASCIIAlnum($0) }) else {
                i += 1
                continue
            }
            if segmentStart < i {
                result.append(.text(String(decoding: bytes[segmentStart..<i], as: UTF8.self)))
            }
            let display = String(decoding: bytes[i..<end], as: UTF8.self)
            result.append(.link(url: isWWW ? "http://" + display : display, title: nil, children: [.text(display)]))
            segmentStart = end
            i = end
        }
        if segmentStart < bytes.count {
            result.append(.text(String(decoding: bytes[segmentStart...], as: UTF8.self)))
        }
        return result
    }
}

// MARK: - Character classes

@inline(__always) private func isSpace(_ b: UInt8) -> Bool {
    b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C
}

@inline(__always) private func isASCIIDigit(_ b: UInt8) -> Bool {
    b >= 0x30 && b <= 0x39
}

@inline(__always) private func isASCIIAlnum(_ b: UInt8) -> Bool {
    isASCIIDigit(b) || (b | 0x20 >= 0x61 && b | 0x20 <= 0x7A)
}

@inline(__always) private func isASCIIPunctuation(_ b: UInt8) -> Bool {
    (b >= 0x21 && b <= 0x2F) || (b >= 0x3A && b <= 0x40) || (b >= 0x5B && b <= 0x60) || (b >= 0x7B && b <= 0x7E)
}

private func isUnicodeSpace(_ s: Unicode.Scalar) -> Bool {
    s.properties.isWhitespace
}

/// ASCII punctuation only — see the CJK note on `MarkdownInlineParser`.
private func isPunctuation(_ s: Unicode.Scalar) -> Bool {
    s.isASCII && isASCIIPunctuation(UInt8(s.value))
}

// MARK: - Entities

enum MarkdownEntities {
    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "copy": "©", "reg": "®", "trade": "™", "hellip": "…", "mdash": "—", "ndash": "–",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»",
        "times": "×", "divide": "÷", "plusmn": "±", "deg": "°", "middot": "·", "bull": "•",
        "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓", "harr": "↔", "lArr": "⇐", "rArr": "⇒",
        "le": "≤", "ge": "≥", "ne": "≠", "asymp": "≈", "infin": "∞", "sum": "∑", "prod": "∏",
        "radic": "√", "minus": "−", "micro": "µ", "para": "¶", "sect": "§", "cent": "¢",
        "pound": "£", "yen": "¥", "euro": "€", "alpha": "α", "beta": "β", "gamma": "γ",
        "delta": "δ", "pi": "π", "sigma": "σ", "omega": "ω", "lambda": "λ", "mu": "μ", "theta": "θ",
        "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}", "zwj": "\u{200D}", "zwnj": "\u{200C}",
        "check": "✓", "star": "☆", "hearts": "♥",
    ]

    static func decode(_ name: String) -> String? {
        if name.hasPrefix("#") {
            let body = name.dropFirst()
            let value: UInt32?
            if body.first == "x" || body.first == "X" {
                value = UInt32(body.dropFirst(), radix: 16)
            } else {
                value = UInt32(body, radix: 10)
            }
            guard let value, value != 0, let scalar = Unicode.Scalar(value) else { return value == 0 ? "\u{FFFD}" : nil }
            return String(Character(scalar))
        }
        return named[name]
    }
}
