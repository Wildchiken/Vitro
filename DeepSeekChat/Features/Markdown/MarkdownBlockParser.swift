import Foundation

/// Block-level Markdown parser (CommonMark / GFM subset tuned for LLM output, like the web
/// reference `services/markdown/parse.ts`):
/// - indented code blocks are disabled (the web disables `codeIndented` because LLMs indent lists),
///   so block structures are recognized at any indentation;
/// - display math `$$ … $$` / `\[ … \]` (micromark-extension-llm-math);
/// - a nested list marker indented less than the parent's content column still nests (lenient).
///
/// Leaf text is kept raw; see `MarkdownInlineParser`.
enum MarkdownBlockParser {
    static func parse(_ markdown: String) -> [MarkdownBlock] {
        var text = markdown
        if text.contains("\r") {
            text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return parseBlocks(lines)
    }

    // MARK: - Blocks

    /// Quotes and lists stop nesting here; deeper markers read as text. Parsing, searching and drawing all
    /// recurse once per level, and a few hundred levels overflow the main thread's stack.
    static let maxNesting = 12

    static func parseBlocks(_ lines: [String], depth: Int = 0) -> [MarkdownBlock] {
        let nests = depth < maxNesting
        var blocks: [MarkdownBlock] = []
        var lines = lines
        let n = lines.count
        var i = 0
        while i < n {
            let line = lines[i]
            if isBlank(line) {
                i += 1
                continue
            }
            let ind = indentWidth(line)
            let t = trimLeading(line)

            // Fenced code
            if let fence = fenceStart(t) {
                var content: [String] = []
                var closed = false
                var j = i + 1
                while j < n {
                    let l = lines[j]
                    if isFenceClose(trimLeading(l), fence: fence) {
                        closed = true
                        j += 1
                        break
                    }
                    content.append(dropIndent(l, ind))
                    j += 1
                }
                blocks.append(.code(language: fence.info, code: content.joined(separator: "\n"), closed: closed))
                i = j
                continue
            }

            // Display math
            if let math = mathBlock(lines, at: i) {
                blocks.append(math.block)
                if let trailing = math.trailing {
                    i = math.next - 1
                    lines[i] = trailing
                } else {
                    i = math.next
                }
                continue
            }

            if let heading = atxHeading(t) {
                blocks.append(.heading(level: heading.level, text: heading.text))
                i += 1
                continue
            }

            if isThematicBreak(t) {
                blocks.append(.thematicBreak)
                i += 1
                continue
            }

            if nests, t.hasPrefix(">") {
                var quoted: [String] = []
                var j = i
                while j < n {
                    let l = lines[j]
                    let lt = trimLeading(l)
                    if lt.hasPrefix(">") {
                        var rest = lt.dropFirst()
                        if rest.hasPrefix(" ") || rest.hasPrefix("\t") { rest = rest.dropFirst() }
                        quoted.append(String(rest))
                        j += 1
                        continue
                    }
                    if isBlank(l) { break }
                    // Lazy paragraph continuation.
                    if let last = quoted.last, !isBlank(last), !startsBlock(l) {
                        quoted.append(String(lt))
                        j += 1
                        continue
                    }
                    break
                }
                blocks.append(.quote(parseBlocks(quoted, depth: depth + 1)))
                i = j
                continue
            }

            if nests, let marker = listMarker(line) {
                let result = parseList(lines, at: i, first: marker, depth: depth)
                blocks.append(result.block)
                i = result.next
                continue
            }

            if let table = parseTable(lines, at: i) {
                blocks.append(.table(table.table))
                i = table.next
                continue
            }

            // Paragraph (or setext heading)
            var para: [String] = [String(t)]
            var j = i + 1
            var setextLevel: Int?
            while j < n {
                let l = lines[j]
                if isBlank(l) { break }
                if let level = setextUnderline(l) {
                    setextLevel = level
                    j += 1
                    break
                }
                if startsBlock(l, interruptingParagraph: true) { break }
                if tableStarts(lines, at: j) { break }
                para.append(String(trimLeading(l)))
                j += 1
            }
            if let level = setextLevel {
                let text = para.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
                blocks.append(.heading(level: level, text: text))
            } else {
                var text = para.joined(separator: "\n")
                while let last = text.last, last == " " || last == "\t" { text.removeLast() }
                blocks.append(.paragraph(text))
            }
            i = j
        }
        return blocks
    }

    // MARK: - Lists

    struct ListMarker {
        var ordered: Bool
        /// Bullet character or ordered delimiter (`.` / `)`).
        var symbol: Character
        var number: Int
        var markerIndent: Int
        var contentIndent: Int
        var content: String
    }

    static func listMarker(_ line: String) -> ListMarker? {
        let ind = indentWidth(line)
        let t = trimLeading(line)
        guard let first = t.first else { return nil }
        var ordered = false
        var symbol: Character = first
        var number = 1
        var markerLength = 1
        if first == "-" || first == "+" || first == "*" {
            // bullet
        } else if first.isASCII, first.isNumber {
            var digits = ""
            var idx = t.startIndex
            while idx < t.endIndex, t[idx].isASCII, t[idx].isNumber, digits.count < 10 {
                digits.append(t[idx])
                idx = t.index(after: idx)
            }
            guard digits.count <= 9, idx < t.endIndex, t[idx] == "." || t[idx] == ")" else { return nil }
            ordered = true
            symbol = t[idx]
            number = Int(digits) ?? 1
            markerLength = digits.count + 1
        } else {
            return nil
        }
        let afterMarker = t.dropFirst(markerLength)
        if afterMarker.isEmpty {
            return ListMarker(ordered: ordered, symbol: symbol, number: number, markerIndent: ind,
                              contentIndent: ind + markerLength + 1, content: "")
        }
        guard afterMarker.first == " " || afterMarker.first == "\t" else { return nil }
        let spaces = indentWidth(String(afterMarker))
        let rest = trimLeading(String(afterMarker))
        if rest.isEmpty {
            return ListMarker(ordered: ordered, symbol: symbol, number: number, markerIndent: ind,
                              contentIndent: ind + markerLength + 1, content: "")
        }
        let padding = spaces >= 5 ? 1 : spaces
        let content = spaces >= 5 ? String(repeating: " ", count: spaces - 1) + rest : String(rest)
        return ListMarker(ordered: ordered, symbol: symbol, number: number, markerIndent: ind,
                          contentIndent: ind + markerLength + padding, content: content)
    }

    private static func parseList(_ lines: [String], at start: Int, first: ListMarker,
                                  depth: Int) -> (block: MarkdownBlock, next: Int) {
        let n = lines.count
        var items: [MarkdownListItem] = []
        var itemLines: [String] = [first.content]
        var markerIndent = first.markerIndent
        var contentIndent = first.contentIndent
        var j = start + 1

        func finishItem() {
            while let last = itemLines.last, isBlank(last) { itemLines.removeLast() }
            var checked: Bool?
            if let head = itemLines.first {
                for (prefix, value) in [("[ ]", false), ("[x]", true), ("[X]", true)] where head.hasPrefix(prefix) {
                    let rest = head.dropFirst(3)
                    if rest.isEmpty || rest.first == " " || rest.first == "\t" {
                        checked = value
                        itemLines[0] = String(trimLeading(String(rest)))
                        break
                    }
                }
            }
            items.append(MarkdownListItem(checked: checked, blocks: parseBlocks(itemLines, depth: depth + 1)))
            itemLines = []
        }

        while j < n {
            let l = lines[j]
            if isBlank(l) {
                itemLines.append("")
                j += 1
                continue
            }
            let li = indentWidth(l)
            if li >= contentIndent {
                itemLines.append(dropIndent(l, contentIndent))
                j += 1
                continue
            }
            if let marker = listMarker(l), !isThematicBreak(trimLeading(l)) {
                if li >= markerIndent + 2 {
                    // Under-indented nested list: still a child of the current item.
                    itemLines.append(String(trimLeading(l)))
                    j += 1
                    continue
                }
                if marker.ordered == first.ordered, marker.symbol == first.symbol {
                    finishItem()
                    itemLines = [marker.content]
                    markerIndent = marker.markerIndent
                    contentIndent = marker.contentIndent
                    j += 1
                    continue
                }
                break
            }
            // A non-indented line after a blank line ends the list.
            if let last = itemLines.last, isBlank(last) { break }
            // Lazy continuation of the item's last paragraph.
            if !startsBlock(l) {
                itemLines.append(String(trimLeading(l)))
                j += 1
                continue
            }
            break
        }
        finishItem()
        // Blank lines consumed after the last item belong to nobody.
        return (.list(ordered: first.ordered, start: first.number, items: items), j)
    }

    // MARK: - Tables

    static func tableStarts(_ lines: [String], at i: Int) -> Bool {
        guard i + 1 < lines.count, lines[i].contains("|") else { return false }
        guard let aligns = delimiterRow(lines[i + 1]) else { return false }
        let header = splitRow(lines[i])
        return header.count == aligns.count || (i + 2 == lines.count && aligns.count <= header.count)
    }

    private static func parseTable(_ lines: [String], at i: Int) -> (table: MarkdownTable, next: Int)? {
        guard tableStarts(lines, at: i), let delimiter = delimiterRow(lines[i + 1]) else { return nil }
        let header = splitRow(lines[i])
        var aligns = delimiter
        while aligns.count < header.count { aligns.append(.none) }
        var rows: [[String]] = []
        var j = i + 2
        while j < lines.count {
            let l = lines[j]
            if isBlank(l) || !l.contains("|") { break }
            if startsBlock(l) { break }
            var cells = splitRow(l)
            if cells.count > header.count { cells = Array(cells.prefix(header.count)) }
            while cells.count < header.count { cells.append("") }
            rows.append(cells)
            j += 1
        }
        return (MarkdownTable(alignments: aligns, header: header, rows: rows), j)
    }

    static func delimiterRow(_ line: String) -> [MarkdownTableAlignment]? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("|") || t.contains("-"), t.contains("-") else { return nil }
        guard t.contains("|") else { return nil }
        var cells = t.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if t.hasPrefix("|") { cells.removeFirst() }
        if t.hasSuffix("|"), !cells.isEmpty { cells.removeLast() }
        guard !cells.isEmpty else { return nil }
        var result: [MarkdownTableAlignment] = []
        for cell in cells {
            guard !cell.isEmpty else { return nil }
            let left = cell.hasPrefix(":")
            let right = cell.hasSuffix(":") && cell.count > 1
            var core = Substring(cell)
            if left { core = core.dropFirst() }
            if right { core = core.dropLast() }
            guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return nil }
            result.append(left && right ? .center : left ? .left : right ? .right : .none)
        }
        return result
    }

    /// Splits a table row on unescaped pipes; leading / trailing pipes are optional.
    static func splitRow(_ line: String) -> [String] {
        var t = Substring(line.trimmingCharacters(in: .whitespaces))
        if t.hasPrefix("|") { t = t.dropFirst() }
        if t.hasSuffix("|"), !t.hasSuffix("\\|") { t = t.dropLast() }
        var cells: [String] = []
        var current = ""
        var escaped = false
        for ch in t {
            if escaped {
                if ch != "|" { current.append("\\") }
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    // MARK: - Math

    /// Whether `line` opens display math, with the marker that closes it; `closed` when it closes on the
    /// same line. Shared with the streaming parser, which must agree on where a math block is open.
    static func mathOpening(_ line: String) -> (close: String, closed: Bool, rest: Substring)? {
        let t = Substring(line.trimmingCharacters(in: .whitespaces))
        let close: String
        if t.hasPrefix("$$") && !t.hasPrefix("$$$") {
            close = "$$"
        } else if t.hasPrefix("\\[") {
            close = "\\]"
        } else {
            return nil
        }
        let rest = t.dropFirst(2)
        guard let range = rest.range(of: close) else { return (close, false, rest) }
        let after = rest[range.upperBound...].trimmingCharacters(in: .whitespaces)
        let body = rest[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        // Text after the closing marker, or nothing between the markers: not display math.
        guard after.isEmpty, !body.isEmpty else { return nil }
        return (close, true, rest[..<range.lowerBound])
    }

    /// The closing marker on a line. A run of three or more dollar signs is not one.
    static func closingRange(of close: String, in line: String) -> Range<String.Index>? {
        var from = line.startIndex
        while let range = line.range(of: close, range: from..<line.endIndex) {
            guard close == "$$", range.upperBound < line.endIndex, line[range.upperBound] == "$" else { return range }
            from = line[range.upperBound...].firstIndex { $0 != "$" } ?? line.endIndex
        }
        return nil
    }

    /// `trailing` is text that followed the closing marker on its line; it is read again as an ordinary line.
    private static func mathBlock(_ lines: [String], at i: Int) -> (block: MarkdownBlock, next: Int, trailing: String?)? {
        guard let opening = mathOpening(lines[i]) else { return nil }
        let (close, rest) = (opening.close, opening.rest)
        if opening.closed {
            return (.math(rest.trimmingCharacters(in: .whitespaces), closed: true), i + 1, nil)
        }
        var content: [String] = []
        let head = rest.trimmingCharacters(in: .whitespaces)
        if !head.isEmpty { content.append(head) }
        // "$$ moderate" with nothing mathematical about it is words (a price band) unless it closes right below.
        let wordy = !head.isEmpty && !head.contains(where: { "\\^_={".contains($0) })
        var j = i + 1
        while j < lines.count {
            let lt = lines[j].trimmingCharacters(in: .whitespaces)
            if wordy && lt.isEmpty { return nil }
            if let range = closingRange(of: close, in: lt) {
                let before = lt[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                if !before.isEmpty { content.append(before) }
                let after = lt[range.upperBound...].trimmingCharacters(in: .whitespaces)
                return (.math(content.joined(separator: "\n"), closed: true), j + 1, after.isEmpty ? nil : after)
            }
            content.append(lines[j])
            j += 1
        }
        if wordy { return nil }
        return (.math(content.joined(separator: "\n"), closed: false), lines.count, nil)
    }

    // MARK: - Line classification

    struct Fence {
        var char: Character
        var count: Int
        var info: String
    }

    static func fenceStart(_ t: Substring) -> Fence? {
        guard let first = t.first, first == "`" || first == "~" else { return nil }
        let count = t.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        let info = t.dropFirst(count).trimmingCharacters(in: .whitespaces)
        if first == "`", info.contains("`") { return nil }
        let lang = info.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "{" }).first.map(String.init) ?? ""
        return Fence(char: first, count: count, info: lang)
    }

    static func isFenceClose(_ t: Substring, fence: Fence) -> Bool {
        let count = t.prefix(while: { $0 == fence.char }).count
        guard count >= fence.count else { return false }
        return t.dropFirst(count).allSatisfy { $0 == " " || $0 == "\t" }
    }

    static func atxHeading(_ t: Substring) -> (level: Int, text: String)? {
        let level = t.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(level) else { return nil }
        let rest = t.dropFirst(level)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // Optional closing sequence.
        if let lastNonHash = text.lastIndex(where: { $0 != "#" }) {
            let closing = text[text.index(after: lastNonHash)...]
            if !closing.isEmpty, text[lastNonHash] == " " || text[lastNonHash] == "\t" {
                text = String(text[...lastNonHash]).trimmingCharacters(in: .whitespaces)
            }
        } else {
            text = ""
        }
        return (level, text)
    }

    static func isThematicBreak(_ t: Substring) -> Bool {
        guard let first = t.first, first == "-" || first == "*" || first == "_" else { return false }
        var count = 0
        for ch in t {
            if ch == first {
                count += 1
            } else if ch != " " && ch != "\t" {
                return false
            }
        }
        return count >= 3
    }

    static func setextUnderline(_ line: String) -> Int? {
        guard indentWidth(line) <= 3 else { return nil }
        let t = line.trimmingCharacters(in: .whitespaces)
        guard let first = t.first, first == "=" || first == "-", t.allSatisfy({ $0 == first }) else { return nil }
        if first == "-", t.count < 2 { return nil } // a lone "-" is most likely a list item being streamed
        return first == "=" ? 1 : 2
    }

    /// Whether `line` starts a non-paragraph block. With `interruptingParagraph`, applies the CommonMark
    /// rules for which list items may interrupt a paragraph.
    static func startsBlock(_ line: String, interruptingParagraph: Bool = true) -> Bool {
        let t = trimLeading(line)
        guard let first = t.first else { return false }
        if fenceStart(t) != nil { return true }
        if first == "#", atxHeading(t) != nil { return true }
        if isThematicBreak(t) { return true }
        if first == ">" { return true }
        if t.hasPrefix("$$") || t.hasPrefix("\\[") { return true }
        if let marker = listMarker(line) {
            if !interruptingParagraph { return true }
            if marker.content.isEmpty { return false }
            return !marker.ordered || marker.number == 1
        }
        return false
    }

    // MARK: - Whitespace helpers (tab-aware, tab stop = 4)

    static func isBlank(_ s: String) -> Bool {
        s.allSatisfy { $0 == " " || $0 == "\t" }
    }

    static func indentWidth(_ s: String) -> Int {
        var width = 0
        for ch in s {
            if ch == " " {
                width += 1
            } else if ch == "\t" {
                width += 4 - width % 4
            } else {
                break
            }
        }
        return width
    }

    static func trimLeading(_ s: String) -> Substring {
        Substring(s).drop { $0 == " " || $0 == "\t" }
    }

    /// Removes up to `columns` columns of leading whitespace.
    static func dropIndent(_ s: String, _ columns: Int) -> String {
        guard columns > 0 else { return s }
        var width = 0
        var idx = s.startIndex
        while idx < s.endIndex, width < columns {
            let ch = s[idx]
            if ch == " " {
                width += 1
            } else if ch == "\t" {
                let next = width + 4 - width % 4
                if next > columns {
                    // Split the tab: keep the remaining columns as spaces.
                    return String(repeating: " ", count: next - columns) + s[s.index(after: idx)...]
                }
                width = next
            } else {
                break
            }
            idx = s.index(after: idx)
        }
        return String(s[idx...])
    }
}
