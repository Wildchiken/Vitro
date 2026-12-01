import Foundation

// "Find in Conversation": searches the text the chat shows, split the way it is drawn, so that a hit can be
// scrolled into view.

/// One place a search term shows up in a conversation.
struct FindHit: Hashable, Identifiable, Sendable {
    var messageId: String
    var isUser: Bool
    /// Top-level Markdown block of the reply's answer; nil for a user message or a template answer.
    var block: Int?
    /// Plain text around the first match, on one line.
    var snippet: String
    /// How far into the block the match is, from 0 to 1. A long block is scrolled to this point.
    var position: Double

    var id: String { "\(messageId)#\(block.map(String.init) ?? "-")" }
}

enum ConversationFind {
    /// The searchable text of one message block.
    struct Entry: Hashable, Sendable {
        var messageId: String
        var isUser: Bool
        var block: Int?
        var text: String
        /// Source lines of a code block, where a match's place is counted by line.
        var lines: [String] = []
    }

    static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    /// Scroll identifier of one block of a reply.
    static func blockID(_ messageId: String, _ block: Int) -> String {
        "\(messageId)/block-\(block)"
    }

    /// What is on screen: user text, and each reply's answer without Markdown marks or thinking steps.
    static func index(_ messages: [Message], locale: AppLocale) -> [Entry] {
        messages.flatMap { message -> [Entry] in
            switch message {
            case let .user(user):
                let text = oneLine(user.content)
                return text.isEmpty ? [] : [Entry(messageId: user.id, isUser: true, text: text)]
            case let .assistant(reply):
                return entries(for: reply, locale: locale)
            }
        }
    }

    /// One hit per block that contains the term, in conversation order.
    static func hits(for query: String, in entries: [Entry]) -> [FindHit] {
        let term = oneLine(query)
        guard !term.isEmpty else { return [] }
        return entries.compactMap { entry in
            guard let range = entry.text.range(of: term, options: options) else { return nil }
            return FindHit(
                messageId: entry.messageId,
                isUser: entry.isUser,
                block: entry.block,
                snippet: snippet(entry.text, around: range),
                position: position(of: term, in: entry, at: range)
            )
        }
    }

    /// Every non-overlapping match, for highlighting.
    static func ranges(of term: String, in text: String) -> [Range<String.Index>] {
        guard !term.isEmpty else { return [] }
        var found: [Range<String.Index>] = []
        var rest = text.startIndex..<text.endIndex
        while let range = text.range(of: term, options: options, range: rest), !range.isEmpty {
            found.append(range)
            rest = range.upperBound..<text.endIndex
        }
        return found
    }

    private static func entries(for reply: AssistantMessage, locale: AppLocale) -> [Entry] {
        var entries: [Entry] = []
        // Block numbers match `MarkdownView`, which draws this same answer string.
        if reply.stopReason != .refusal, let answer = ReplyLayoutBuilder.build(reply, streaming: false).answer {
            for (number, block) in MarkdownBlockParser.parse(answer.markdown).enumerated() {
                let text = oneLine(plainText(block))
                guard !text.isEmpty else { continue }
                var entry = Entry(messageId: reply.id, isUser: false, block: number, text: text)
                if case let .code(_, code, _) = block {
                    entry.lines = code.components(separatedBy: "\n")
                }
                entries.append(entry)
            }
        }
        if let notice = ReplyNotice.describe(reply, locale: locale), notice.presentation == .response {
            let text = oneLine(notice.text)
            if !text.isEmpty {
                entries.append(Entry(messageId: reply.id, isUser: false, text: text))
            }
        }
        return entries
    }

    private static func plainText(_ block: MarkdownBlock) -> String {
        switch block {
        case let .paragraph(raw), let .heading(_, raw): plainText(inline: raw)
        case let .code(_, code, _): code
        case let .math(tex, _): readableMath(tex)
        case let .quote(children): children.map(plainText).joined(separator: " ")
        case let .list(_, _, items):
            items.map { $0.blocks.map(plainText).joined(separator: " ") }.joined(separator: " ")
        case let .table(table):
            ([table.header] + table.rows)
                .map { $0.map { plainText(inline: $0) }.joined(separator: " ") }
                .joined(separator: " ")
        case .thematicBreak: ""
        }
    }

    private static func plainText(inline raw: String) -> String {
        func flatten(_ nodes: [MarkdownInline]) -> String {
            nodes.map { node -> String in
                switch node {
                case .softBreak, .hardBreak: " "
                case let .math(tex): readableMath(tex)
                case let .emphasis(children), let .strong(children), let .strikethrough(children),
                     let .link(_, _, children):
                    flatten(children)
                default: node.plainText
                }
            }.joined()
        }
        return flatten(MarkdownInlineParser.parse(raw))
    }

    /// A formula like `E = mc^2` reads fine as text; one built from commands would only show its source.
    private static func readableMath(_ tex: String) -> String {
        tex.contains("\\") ? "…" : tex
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// A little text before the match, so it lands on the first line of the result, and more after it.
    private static func snippet(_ text: String, around range: Range<String.Index>) -> String {
        let start = text.index(range.lowerBound, offsetBy: -20, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 80, limitedBy: text.endIndex) ?? text.endIndex
        var result = String(text[start..<end])
        if start > text.startIndex { result = "…" + result }
        if end < text.endIndex { result += "…" }
        return result
    }

    private static func position(of term: String, in entry: Entry, at range: Range<String.Index>) -> Double {
        if !entry.lines.isEmpty {
            let line = entry.lines.firstIndex { oneLine($0).range(of: term, options: options) != nil } ?? 0
            return (Double(line) + 0.5) / Double(entry.lines.count)
        }
        let before = entry.text.distance(from: entry.text.startIndex, to: range.lowerBound)
        return Double(before) / Double(max(1, entry.text.count))
    }
}
